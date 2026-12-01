#!/usr/bin/env python3
"""Generate the synthetic examples under examples/ (FIXTURE class) and, optionally, fake install trees.

Everything here is invented: ContosoPinyin and FabrikamDrive do not exist, CLSIDs and domains are
made up, and every "binary" in a fake tree is a few synthetic bytes (text, or a tiny archive or DLL-shaped
blob built here, whose sha256 the vendor edit examples pin). Never paste a real inventory,
journal or manifest from a real machine into this file; real runs belong in the private companion.

Usage:
  python tools/make_fixtures.py                      # write examples/ (manifests, hooks, built scripts and the
                                                     # one-click launchers next to each script)
  python tools/make_fixtures.py --fake-root DIR      # also build fake installs under DIR and print the
                                                     # environment variables that point the scripts at them
  python tools/make_fixtures.py --no-build           # write manifests only (no PowerShell needed)
"""
import argparse
import hashlib
import json
import os
import struct
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SKILL = REPO / "skills" / "app-debloat"
ENGINE = SKILL / "scripts" / "DebloatEngine.ps1"
TEMPLATE = SKILL / "templates" / "app-debloat.template.ps1"
EXAMPLES = REPO / "examples"


def act(id_, type_, category, rationale, reapply=True, evidence="observed", **fields):
    """One manifest action. Without `when` it is a default: everything outside the core contract is blocked, and a
    Keep* option named in `unless` keeps the feature. evidence is the weakest ledger status behind it; an inferred
    or hypothesis action is a default only with `verifiedBy` (the VER entries of the P6 checks in which the core
    contract held with it applied); without that it names its enabling option in `when` and stays inactive."""
    a = {"id": id_, "type": type_, "category": category, "rationale": rationale, "evidence": evidence,
         "reversible": True, "reapply": reapply}
    a.update(fields)
    return a


def sha(b):
    """The expectSha256 form of synthetic content: the vendor edit types pin the analysed original by it."""
    return hashlib.sha256(b).hexdigest().upper()


def asar(entries):
    """A tiny synthetic asar archive: entries are (path, bytes, integrity) with per-file SHA256 integrity when asked.
    Layout: uint32 4, uint32 header pickle size, then the pickle (payload size, string length, JSON, padding), then data."""
    root, data = {"files": {}}, b""
    for name, b, integ in entries:
        node = root
        for p in name.split("/")[:-1]:
            node = node["files"].setdefault(p, {"files": {}})
        ent = {"size": len(b), "offset": str(len(data))}
        if integ:
            ent["integrity"] = {"algorithm": "SHA256", "hash": hashlib.sha256(b).hexdigest(), "blockSize": 4194304,
                                "blocks": [hashlib.sha256(b).hexdigest()]}
        node["files"][name.split("/")[-1]] = ent
        data += b
    hdr = json.dumps(root, separators=(",", ":")).encode("utf-8")
    pad = (4 - len(hdr) % 4) % 4
    return struct.pack("<IIII", 4, 8 + len(hdr) + pad, 4 + len(hdr) + pad, len(hdr)) + hdr + b"\0" * pad + data


# Synthetic vendor files that the vendor edit examples pin by sha256; fake_tree() writes the same bytes.
CONTOSO_SKIN = (b'<?xml version="1.0" encoding="utf-8"?>\n<Skin Name="Default">\n'
                b'  <Button Name="VipEntry" Visible="true" Width="48" Tip="Upgrade"/>\n'
                b'  <Button Name="Settings" Visible="true" Width="48"/>\n</Skin>\n')
CONTOSO_POPUP_DLL = b"MZ" + b"\0" * 62 + b"synthetic popup module, not a program" + bytes.fromhex("740fe810203040") + b"\0" * 32
CONTOSO_PROMO_PAGE = b"<html><body>synthetic promo page</body></html>\n"
FABRIKAM_ASAR = asar([
    ("index.html", b'<!doctype html>\n<html><head><title>Fabrikam Drive</title></head>'
                   b'<body><div class="promo-slot"></div><div id="files"></div></body></html>\n', True),
    ("dist/app.css", b".files{display:grid}\n.promo-slot{min-height:90px}\n", True),
    ("dist/main.js", b"boot({ promo: true, files: true });\n", False),
])
FABRIKAM_WEB_CSS = b".layout{display:flex}\r\n.vip-banner{height:64px}\r\n"
FABRIKAM_WEB_JS = b'window.cfg={showVipBanner:!0,theme:"light"};\n'
FABRIKAM_BANNER = b"synthetic banner image, not a picture\n"


CONTOSO = {
    "schema": 2,
    "id": "contoso-pinyin",
    "name": "Contoso Pinyin IME",
    "taskPrefix": "ContosoPinyin",
    "profile": "ime",
    "riskTier": "normal",
    "installRoot": {
        "envVar": "CONTOSOPINYIN_ROOT",
        "uninstall": {"displayName": "^Contoso Pinyin", "publisher": "^Contoso"},
        "service": {"name": "ContosoPinyinSvc", "levelsUp": 2},
        "candidates": ["%ProgramFiles(x86)%\\ContosoPinyin", "%ProgramFiles%\\ContosoPinyin"],
        "mustContain": ["Components"],
        # Checked for every candidate, -InstallRoot and the env var included. A real manifest adds
        # "signer": {"files": [...], "subject": "<vendor regex>"}; these synthetic files are unsigned.
        "identity": {"text": [{"file": "Components\\components.json", "regex": "\"id\"\\s*:\\s*\"Core\""}]},
    },
    "versionDir": {
        "pattern": "^\\d+(\\.\\d+){3}$",
        "mustContain": "ContosoTool.exe",
        "registry": {"path": "HKLM\\SOFTWARE\\WOW6432Node\\ContosoPinyin", "name": "Version"},
    },
    "pathVars": {
        "userData": {"envVar": "CONTOSOPINYIN_USERDATA", "default": "%USERPROFILE%\\AppData\\LocalLow\\ContosoPinyin.users"},
        "sharedData": {"envVar": "CONTOSOPINYIN_SHARED", "default": "%ProgramData%\\ContosoPinyin"},
        "pdfDir": {"envVar": "CONTOSOPINYIN_PDFDIR", "default": "%LOCALAPPDATA%\\ContosoPDF"},
    },
    "allowedRoots": ["{userData}", "{sharedData}", "{pdfDir}"],
    "version": {
        "sources": [
            {"source": "registry", "path": "HKLM\\SOFTWARE\\WOW6432Node\\ContosoPinyin", "name": "Version"},
            {"source": "dirname"},
        ],
        # versions: the builds the inventory inspected. families: the lines of builds expected to keep working. A new
        # 12.4 build runs every version-agnostic action and re-pins or skips (PEND) each build-pinned one.
        "supported": {"versions": ["12.4.0.1234", "12.3.9.1000"], "families": ["12.4.*"]},
    },
    "core": {
        "files": ["{ver}\\ContosoTool.exe", "{ver}\\ContosoCloud.exe", "{ver}\\ContosoImeBroker.exe"],
        # Must survive, but set-type actions (ini-set here) may edit its content; core.files may not be touched at all.
        "preserve": ["{sharedData}\\cloud.ini"],
        "processes": ["ContosoTool.exe", "ContosoCloud.exe", "ContosoImeBroker.exe", "ctfmon.exe"],
        "restartable": ["ContosoTool.exe", "ContosoCloud.exe"],
        "services": [],
        "probe": "type pinyin in a test window launched by the skill; read the committed text back",
    },
    "options": [
        {"name": "KeepSync", "default": False, "helpZh": "保留账号和词库的多设备同步（不拦 ContosoUserSync.exe）。同步不属于打字本身，所以默认拦掉。",
         "help": "Keep account and dictionary sync across devices (ContosoUserSync.exe is not blocked). Sync is not typing, so it is blocked by default."},
        {"name": "BlockNet", "default": False, "helpZh": "另外给 ContosoTool.exe 加防火墙规则。默认不开：它是核心进程，打字要用的细胞词库也靠它下载。",
         "help": "Also firewall ContosoTool.exe. Not a default: it is a core process and also fetches the cell dictionaries typing uses."},
        {"name": "RemoveSdkDlls", "default": False, "helpZh": "把埋点和远程配置 SDK 的 DLL 换成占位文件夹。先在替换后做一次打字测试，确认没问题才能设为默认。",
         "help": "Replace the beacon and remote-config SDK DLLs. Verify by: a typing probe with them replaced; list the after-apply and after-reboot VER entries in verifiedBy to make it a default."},
        {"name": "RemoveAiFolders", "default": False, "helpZh": "把 AI 和桌宠组件的文件夹换成占位文件。先在替换后做一次打字测试，确认没问题才能设为默认。",
         "help": "Replace the AI and pet component folders. Verify by: a typing probe with the folders replaced; list the after-apply and after-reboot VER entries in verifiedBy to make it a default."},
        {"name": "PatchPopupDll", "default": False, "helpZh": "改掉 biz_popup.dll 里弹出推广窗口的那条跳转。这是字节补丁，DLL 签名会失效，改的是代码而不只是界面，所以默认不开。",
         "help": "Patch the jump that opens the promotion popup in biz_popup.dll (a byte patch: its signature becomes invalid). Not a default: it changes code, not only what is drawn. Verify by: a typing probe with the patch applied; list the after-apply and after-reboot VER entries in verifiedBy to make it a default."},
    ],
    "actions": [
        act("svc-repair", "service-disable", "repair", ["L-R1"], target=["ContosoPinyinSvc"], stop=True),
        act("task-toolkit", "task-disable", "promo", ["L-P2"], target=["\\ContosoPinyin\\ContosoToolkits*"]),
        # versionAgnostic: the hook sets components by id in a JSON file, so a new 12.4 build keeps running it;
        # an unmarked hook is build-pinned and waits as PEND on a new build.
        act("component-gate", "hook", "ai", ["L-G1"], hook="contoso-components", versionAgnostic=True,
            args={"disable": ["AiChat", "Pet", "GameCenter", "BizCenter"]}),
        act("updater-files", "file-placeholder-dir", "updater", ["L-R2", "L-R3"], createIfMissing=True,
            target=["{ver}\\ContosoUpdate.exe", "{ver}\\ContosoDownload.exe", "{root}\\Components\\ContosoComMgr.exe"]),
        # The tool starts this one through ShellExecute: a folder placeholder there would open in Explorer, so it
        # gets a no-op program instead, and its name stays out of the IFEO list (a missing Debugger fails the
        # ShellExecute call, which may show an error box).
        act("biz-launcher", "file-stub", "promo", ["L-R4"], target=["{ver}\\ContosoBizLauncher.exe"], stub="noop-exe"),
        act("sdk-dlls", "file-placeholder-dir", "telemetry", ["L-T1"], evidence="inferred", when="RemoveSdkDlls",
            evidenceNote="loaded by ContosoTool.exe per import xrefs; core independence not yet probed",
            target=["{ver}\\beacon_sdk.dll", "{ver}\\remote_cfg.dll", "{root}\\Components\\biz_center\\*\\ad_sdk.dll"],
            stopHosts=["{ver}\\ContosoTool.exe", "{ver}\\ContosoCloud.exe"]),
        act("ai-dirs", "dir-placeholder-file", "ai", ["L-A1"], checkLoaded=True, evidence="hypothesis", when="RemoveAiFolders",
            evidenceNote="folder names suggest AI add-ons; no load or launch edge anchored",
            target=["{root}\\Components\\AiChat", "{root}\\Components\\Pet", "{sharedData}\\AiCache"],
            stopHosts=["{ver}\\ContosoTool.exe"]),
        act("pdf-lock", "acl-deny-write", "promo", ["L-P3"], principal="CurrentUser", emptyFirst=True,
            createIfMissing=True, target=["{pdfDir}"]),
        act("shellext", "shellext-block", "promo", ["L-P4"], clsids=["{0C0A0000-1111-4222-8333-444455556666}"],
            handlerMatch="^\\s*ContosoShellExt", label="Contoso Pinyin context menu"),
        act("toast", "toast-off", "ad", ["L-A2"], target=["Contoso.Pinyin.Toast*", "Contoso.Pinyin.Toast.Biz"]),
        act("store-switches", "reg-set", "ad", ["L-A3"], target="HKCU\\Software\\ContosoPinyin\\Settings", kind="DWord",
            values={"AiChatEnable": 0, "PopupEnable": 0, "PetAutorun": 0}),
        act("biz-protocol", "reg-delete-key", "promo", ["L-P5"], target=["HKLM\\SOFTWARE\\Classes\\contosobiz"]),
        # A single Run value, not the whole Run key. Under Run the engine deletes only a value whose program lies
        # under the install root or an allowedRoots entry, so a value of the same name from another app is refused.
        act("toolkit-autorun", "reg-delete-value", "promo", ["L-P6"],
            target="HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run", names=["ContosoToolkits"]),
        act("ifeo", "ifeo-block", "updater", ["L-R2", "L-R4"],
            target=["ContosoComMgr.exe", "ContosoUpdate.exe", "ContosoAiChat.exe"]),
        act("env-ini", "preboot-file-edit", "ad", ["L-G2"], target=["{userData}\\*\\env.ini"], section="Setting",
            set={"AutoUpdate": "2", "EnableAdsDispatch": "0", "AiChatSwitch": "0"}, dropFromSections=["SyncMode"]),
        act("cloud-autocheck", "ini-set", "updater", ["L-R5"], path="{sharedData}\\cloud.ini", section="Update",
            key="AutoCheck", value="0", onlyWhenNotRunning=["{ver}\\ContosoCloud.exe"]),
        act("sync", "ifeo-block", "telemetry", ["L-T2"], unless="KeepSync", target=["ContosoUserSync.exe"]),
        act("net", "firewall-block-program", "telemetry", ["L-T3"], when="BlockNet", target=["{ver}\\ContosoTool.exe"]),
        # Vendor edits pin the analysed original by sha256: a new skin or DLL build is drift and FAILs until the ad
        # sweep is re-run. The skin edit only changes what is drawn; the byte patch changes code, so it waits for a VER.
        act("skin-vip", "xml-attr-set", "promo", ["L-P7"], target="{root}\\Skins\\default\\skin.xml",
            match={"attr": "Name", "value": "VipEntry", "tag": "Button"}, count=1, set={"Visible": "false", "Width": "0"},
            remove=["Tip"], expectSha256=[sha(CONTOSO_SKIN)], onlyWhenNotRunning=["{ver}\\ContosoTool.exe"]),
        act("popup-patch", "byte-patch", "ad", ["L-A4"], evidence="hypothesis", when="PatchPopupDll",
            evidenceNote="the jump is anchored by RVA; core independence of the popup routine is not yet probed",
            target="{ver}\\biz_popup.dll", find="74 0F E8 10 20 30 40", replace="EB 0F E8 10 20 30 40", count=1,
            expectSha256=[sha(CONTOSO_POPUP_DLL)], onlyWhenNotRunning=["{ver}\\ContosoTool.exe"]),
        # A page a Chromium window navigates to: a stub file, not a folder (file:// would list a folder's contents).
        act("promo-page", "file-stub", "ad", ["L-A5"], target=["{root}\\Components\\biz_center\\promo.html"],
            stub="empty-html", expectSha256=[sha(CONTOSO_PROMO_PAGE)]),
    ],
}

FABRIKAM = {
    "schema": 2,
    "id": "fabrikam-drive",
    "name": "Fabrikam Drive",
    "taskPrefix": "FabrikamDrive",
    "profile": "electron-netdisk",
    "riskTier": "normal",
    "installRoot": {
        "envVar": "FABRIKAMDRIVE_ROOT",
        "uninstall": {"displayName": "^Fabrikam Drive"},
        "candidates": ["%LOCALAPPDATA%\\Programs\\FabrikamDrive"],
        "mustContain": ["FabrikamDrive.exe", "resources\\app.asar"],
        "identity": {"text": [{"file": "resources\\build-info.json", "regex": "\"name\"\\s*:\\s*\"fabrikam-drive\""}]},
    },
    "pathVars": {
        "updaterCache": {"envVar": "FABRIKAMDRIVE_UPDATERCACHE", "default": "%LOCALAPPDATA%\\fabrikam-drive-updater"},
        "appData": {"envVar": "FABRIKAMDRIVE_APPDATA", "default": "%APPDATA%\\FabrikamDrive"},
    },
    "allowedRoots": ["{updaterCache}", "{appData}"],
    "version": {
        "sources": [
            {"source": "uninstall"},
            {"source": "file", "path": "{root}\\FabrikamDrive.exe"},
            {"source": "text", "path": "{root}\\resources\\build-info.json", "regex": "\"version\"\\s*:\\s*\"([^\"]+)\""},
        ],
        "supported": {"versions": ["5.3.1"], "families": [{"min": "5.3.0", "max": "5.9.9999"}]},
    },
    "core": {
        "files": ["{root}\\FabrikamDrive.exe", "{root}\\FabrikamDriveHost.exe"],
        # app.asar holds the core UI: it must survive, but the vendor edit types may edit it in place (asar-edit).
        "preserve": ["{appData}\\settings.json", "{root}\\resources\\app.asar"],
        "processes": ["FabrikamDrive.exe", "FabrikamDriveHost.exe"],
        "restartable": [],
        "services": ["FabrikamDriveSyncSvc"],
        "probe": "sign in with a test account, upload and download a small file",
    },
    "options": [
        {"name": "KeepAi", "default": False, "helpZh": "保留 AI 助手：它的插件和打开它的两个设置。", "help": "Keep the AI assistant: its plugin and the two settings that turn it on."},
        {"name": "KeepBrowserExtension", "default": False, "helpZh": "保留随软件附带的 Fabrikam Drive 浏览器扩展。默认用 Chrome 和 Edge 的策略拦掉它，之后浏览器会显示“由你的组织管理”；选这项就不会出现这行提示。",
         "help": "Keep the bundled Fabrikam Drive browser extension. By default it is blocked by Chrome and Edge policy, and the browsers then show 'Managed by your organization'; this switch avoids that banner."},
        {"name": "KeepOverlays", "default": False, "helpZh": "保留同步状态的图标覆盖。默认会删掉，因为它们会把别的软件的覆盖图标挤出资源管理器的数量上限（重启资源管理器后生效）。",
         "help": "Keep the sync-status overlay identifiers. By default they are removed, because they push other apps' overlays past Explorer's limit (takes effect after Explorer restarts)."},
        {"name": "KeepP2PSeeding", "default": False, "helpZh": "保留传输进程的点对点监听。默认拦掉入站连接：下载照常，只是别人不能再从这台电脑拉数据。",
         "help": "Keep inbound connections to the transfer host's peer-to-peer listener. By default they are blocked: downloads keep working, but peers can no longer pull from this PC."},
        {"name": "BlockHosts", "default": False, "helpZh": "另外在 hosts 文件里屏蔽广告和遥测域名。不推荐，安全软件会报警。", "help": "Also sink ad and telemetry hosts in the hosts file (discouraged: flagged by security products)."},
        {"name": "RemoveUpdaterExe", "default": False, "helpZh": "把 FabrikamUpdate.exe 换成占位文件夹。先在替换后启动客户端，确认能登录、上传、下载，才能设为默认。",
         "help": "Replace FabrikamUpdate.exe with a placeholder. Verify by: start the client with the updater replaced and confirm sign-in, upload and download; list the after-apply and after-reboot VER entries in verifiedBy to make it a default."},
    ],
    "actions": [
        act("updater-task", "task-disable", "updater", ["L-R1"], target=["\\FabrikamDrive\\FabrikamDriveUpdateTask*"]),
        # Chromium-style updaters register their tasks in a vendor folder tree; taskPath searches it with subfolders.
        act("updater-system-tasks", "task-disable", "updater", ["L-R6"], taskPath="\\FabrikamUpdaterSystem\\",
            target=["FabrikamUpdater*"]),
        # A failure that is understood and cannot be fixed is recorded, so every run reports it as a WARN with this
        # reason instead of a new failure, and -Install can still register the watch task. `targets` limits it to the
        # one service the security suite protects; a failure of the other service stays a FAIL.
        act("updater-svc", "service-disable", "updater", ["L-R2"],
            target=["FabrikamDriveUpdateSvc", "FabrikamDriveElevationSvc"], stop=True,
            knownFailure={"reason": "a security suite vetoes the start-type change (access denied, protection level NONE)",
                          "ref": "L-R2", "targets": ["FabrikamDriveElevationSvc"]}),
        act("updater-config", "file-placeholder-dir", "updater", ["L-R3"], createIfMissing=True,
            target=["{root}\\resources\\app-update.yml"]),
        act("updater-cache", "acl-deny-write", "updater", ["L-R4"], principal="CurrentUser", emptyFirst=True,
            createIfMissing=True, target=["{updaterCache}"]),
        act("updater-exe", "file-placeholder-dir", "updater", ["L-R5"], evidence="hypothesis", when="RemoveUpdaterExe",
            evidenceNote="client tolerance of a missing updater is untested", target=["{root}\\FabrikamUpdate.exe"]),
        act("ad-helpers", "file-placeholder-dir", "ad", ["L-A1"],
            target=["{root}\\ad_helper.exe", "{root}\\resources\\plugins\\promo_popup.exe"]),
        act("ai-plugin", "dir-placeholder-file", "ai", ["L-A2"], unless="KeepAi",
            target=["{root}\\resources\\plugins\\ai-assistant"]),
        act("shellext", "shellext-block", "promo", ["L-P1"], clsids=["{FAB00000-CCCC-4DDD-8EEE-FFFF00001111}"],
            handlerMatch="^FabrikamDrive", label="Fabrikam Drive context menu"),
        act("toast", "toast-off", "ad", ["L-A3"], target=["com.fabrikam.drive*"]),
        act("settings", "reg-set", "ad", ["L-A4"], target="HKCU\\Software\\Fabrikam\\Drive", kind="DWord",
            values={"ShowPromotions": 0}),
        # The AI switch is its own action so that -KeepAi keeps it, along with the plugin and its settings entry.
        act("ai-switch", "reg-set", "ai", ["L-A4"], unless="KeepAi", target="HKCU\\Software\\Fabrikam\\Drive",
            kind="DWord", values={"AiAssistantEnabled": 0}),
        act("promo-banner", "json-set", "ad", ["L-A5"], path="{appData}\\settings.json", pointer="/promotions/showBanner",
            value=False, onlyWhenNotRunning=["{root}\\FabrikamDrive.exe"]),
        act("ai-entry", "json-set", "ai", ["L-A6"], unless="KeepAi", path="{appData}\\settings.json",
            pointer="/ai/assistant/enabled", value=False, onlyWhenNotRunning=["{root}\\FabrikamDrive.exe"]),
        # Inferred, yet a default: L-VER-012 and L-VER-013 record the P6 check (sign-in, upload, download) that passed
        # with this rule applied, after apply and after the reboot. verifiedBy lets it run without an option; it does
        # not raise its evidence.
        act("report-net", "firewall-block-program", "telemetry", ["L-T1"], evidence="inferred",
            verifiedBy=["L-VER-012", "L-VER-013"],
            evidenceNote="name and strings suggest crash and usage reports only", target=["{root}\\FabrikamReport.exe"]),
        act("ifeo", "ifeo-block", "updater", ["L-R5", "L-A1"], target=["FabrikamUpdate.exe", "FabrikamAdHelper.exe"]),
        act("promo-cache", "reg-delete-key", "promo", ["L-P2"], reapply=False, effect="reset",
            target=["HKCU\\Software\\Fabrikam\\Drive\\PromoCache"]),
        act("hosts", "hosts-block", "telemetry", ["L-T2"], reapply=False, when="BlockHosts", acknowledgeFlagging=True,
            target=["ads.fabrikam.example.com", "telemetry.fabrikam.example.com"]),
        # Vendor edits of the UI, each pinned to the analysed original by sha256. They change only what is drawn: the
        # promo slot is removed from the page, hidden by CSS and switched off in the bundle's own config. asar-edit
        # appends the edited entries, rewrites their offset, size and integrity, and leaves every other entry as is.
        act("asar-ui", "asar-edit", "ad", ["L-A7"], target="{root}\\resources\\app.asar", expectSha256=[sha(FABRIKAM_ASAR)],
            onlyWhenNotRunning=["{root}\\FabrikamDrive.exe"],
            edits=[{"entry": "index.html", "find": '<div class="promo-slot"></div>', "replace": "", "count": 1},
                   {"entry": "dist/app.css", "append": ".promo-slot { display: none !important; }"},
                   {"entry": "dist/main.js", "regex": "promo:\\s*true", "replace": "promo: false", "count": 1}]),
        act("web-css", "file-text-append", "ad", ["L-A8"], target="{root}\\resources\\web\\main.css",
            text=".vip-banner { display: none !important; }", expectSha256=[sha(FABRIKAM_WEB_CSS)],
            onlyWhenNotRunning=["{root}\\FabrikamDrive.exe"]),
        act("web-cfg", "file-text-replace", "ad", ["L-A8"], target="{root}\\resources\\web\\config.js",
            find="showVipBanner:!0", replace="showVipBanner:!1", count=1, expectSha256=[sha(FABRIKAM_WEB_JS)],
            onlyWhenNotRunning=["{root}\\FabrikamDrive.exe"]),
        act("banner-image", "file-stub", "ad", ["L-A9"], target=["{root}\\resources\\web\\vip-banner.png"],
            stub="empty-png", expectSha256=[sha(FABRIKAM_BANNER)]),
        # The widget's Run value, written back at every start: deleted value by value, re-deleted by the watch task.
        act("widget-autorun", "reg-delete-value", "promo", ["L-P3"],
            target=["HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run"], names=["FabrikamDriveWidget"]),
        # The client rewrites its own Run value, so the Windows startup switch is the backstop: 03 = disabled.
        act("autostart-off", "reg-set", "promo", ["L-P4"],
            target="HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\StartupApproved\\Run", kind="Binary",
            values={"FabrikamDrive": "03 00 00 00 00 00 00 00 00 00 00 00"}),
        # OpenWithProgids entries are values shared with other apps' ProgIDs: only the vendor's own are deleted.
        act("open-with", "reg-delete-value", "promo", ["L-P5"],
            target=["HKCU\\Software\\Classes\\.*\\OpenWithProgids"], match="^FabrikamDrive\\."),
        # Overlay identifiers carry generic names with leading spaces; matchDefault picks them by their CLSID.
        # One action per registry view (add a second with "view": 32 when the 32-bit view holds them too).
        act("overlays", "reg-delete-key", "promo", ["L-P6"], unless="KeepOverlays",
            target=["HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Explorer\\ShellIconOverlayIdentifiers"],
            matchDefault="^\\{FAB0000[1-3]-CCCC-4DDD-8EEE-FFFF00001111\\}$"),
        # A default with a side effect on other software (the browsers show "Managed by your organization"): the plan
        # and README state it, and the Keep* switch avoids it.
        act("browser-ext", "browser-ext-block", "promo", ["L-P7"], unless="KeepBrowserExtension",
            ids=["fdpaonmkbhcjgeilfdpaonmkbhcjgeil"], browsers=["chrome", "edge"], removeExternal=True),
        # An inbound block rule wins over the vendor's own allow rules; outbound transfers are not affected.
        act("p2p-inbound", "firewall-block-program", "telemetry", ["L-T3"], unless="KeepP2PSeeding", direction="Inbound",
            target=["{root}\\FabrikamDriveHost.exe"]),
    ],
}

CONTOSO_HOOKS = r"""# Hook for the synthetic ContosoPinyin component gate. The fake loader reads Components\components.json
# and starts only entries with "enabled": true. A real app's gate may be encrypted: then Plan derives the
# key at run time from the user's own install and nothing secret is ever written into the script.
function Set-ContosoComponents([string]$path, [string[]]$ids, [bool]$enabled) {
    Assert-AdPathSafe $path
    $cfg = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    foreach ($c in @($cfg.components)) { if ($ids -contains $c.id) { $c.enabled = $enabled } }
    $tmp = "$path.adtmp"
    [IO.File]::WriteAllText($tmp, ($cfg | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding $false))
    [IO.File]::Replace($tmp, $path, [NullString]::Value)
}
$Hooks['contoso-components'] = @{
    Plan = {
        param($Ctx, $Action)
        $path = Expand-AdPath '{root}\Components\components.json'
        Assert-AdPathSafe $path
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
        $want = @(AdGet (AdGet $Action 'args') 'disable' @())
        $on = @(@(([IO.File]::ReadAllText($path) | ConvertFrom-Json).components) | Where-Object { $want -contains $_.id -and $_.enabled } | ForEach-Object { $_.id })
        if (-not $on) { return }
        @{ Key = 'components.json'; Desc = "Turn off components in ${path}: $($on -join ', ')"; Data = @{ path = $path; ids = $on }
           Original = @{ enabled = $on }; After = [ordered]@{ disabled = $on } }
    }
    Apply = { param($Ctx, $Data, $Item) Set-ContosoComponents $Data.path @($Data.ids) $false }
    # Restore only while every component the hook turned off is still off; anything else is someone else's change.
    Undo  = {
        param($Ctx, $Data, $Original, $Entry)
        if (-not (Test-Path -LiteralPath $Data.path -PathType Leaf)) { return "GONE $($Data.path) no longer exists" }
        $ids = @($Original.enabled)
        $now = @{}; foreach ($c in @(([IO.File]::ReadAllText($Data.path) | ConvertFrom-Json).components)) { $now[$c.id] = [bool]$c.enabled }
        $off = @($ids | Where-Object { $now.ContainsKey($_) -and -not $now[$_] })
        $on = @($ids | Where-Object { $now.ContainsKey($_) -and $now[$_] })
        if ($on.Count -eq $ids.Count) { return "SKIP components $($ids -join ', ') are already on" }
        if ($off.Count -ne $ids.Count) { return "CONFLICT $($Data.path): $(@($ids | Where-Object { $off -notcontains $_ }) -join ', ') changed since the hook turned them off; left as is" }
        Set-ContosoComponents $Data.path $ids $true
    }
}
"""

# (key, manifest, hooks, launchers). Launchers carry fixed file names, so only one example ships them: --out writes
# every fixture flat into one folder, where a second pair would overwrite the first.
FIXTURES = [
    ("contoso-pinyin", CONTOSO, CONTOSO_HOOKS, True),
    ("fabrikam-drive", FABRIKAM, None, False),
]


def write(path: Path, text: str, bom=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    data = text.replace("\r\n", "\n").replace("\n", "\r\n").encode("utf-8")
    path.write_bytes((b"\xef\xbb\xbf" if bom else b"") + data)


def build(manifest: Path, hooks, out: Path, launchers=False):
    q = lambda p: "'" + str(p).replace("'", "''") + "'"
    # -LauncherDir writes the one-click launchers (one-click debloat and undo .cmd files) next to the script.
    cmd = (f". {q(ENGINE)}; New-AppScript -ManifestPath {q(manifest)} -OutFile {q(out)} -TemplatePath {q(TEMPLATE)}"
           + (f" -LauncherDir {q(out.parent)}" if launchers else "")
           + (f" -HooksPath {q(hooks)}" if hooks else "") + " | Out-Null")
    r = subprocess.run(["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", cmd],
                       capture_output=True, text=True)
    if r.returncode or r.stderr.strip():
        sys.exit(f"build failed for {out.name}:\n{r.stdout}\n{r.stderr}")


def fake_tree(root: Path):
    """Synthetic installs for dry-run tests. Files are short text, not executables."""
    def f(p, body="synthetic placeholder, not a program\n"):
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(body, encoding="utf-8")

    c = root / "contoso"
    pf = c / "ProgramFiles" / "ContosoPinyin"
    ver = pf / "12.4.0.1234"
    for n in ["ContosoTool.exe", "ContosoCloud.exe", "ContosoImeBroker.exe", "ContosoUpdate.exe",
              "ContosoBizLauncher.exe", "beacon_sdk.dll", "remote_cfg.dll"]:
        f(ver / n)
    f(pf / "12.3.9.1000" / "ContosoTool.exe")          # older version dir: must not be picked
    f(pf / "Components" / "ContosoComMgr.exe")
    f(pf / "Components" / "AiChat" / "aichat_core_synthetic.dll")
    f(pf / "Components" / "Pet" / "pet_synthetic.dll")
    f(pf / "Components" / "biz_center" / "3.1.0" / "ad_sdk.dll")
    f(pf / "Components" / "components.json", json.dumps({"components": [
        {"id": "Core", "enabled": True}, {"id": "AiChat", "enabled": True}, {"id": "Pet", "enabled": True},
        {"id": "GameCenter", "enabled": False}, {"id": "BizCenter", "enabled": True}]}, indent=2))
    ud = c / "LocalLow" / "ContosoPinyin.users" / "u0001"
    ud.mkdir(parents=True, exist_ok=True)
    ini = "[Setting]\r\nAutoUpdate=1\r\nEnableAdsDispatch=1\r\nFontSize=14\r\n\r\n[SyncMode]\r\nEnableAdsDispatch=1\r\nFontSize=1\r\n"
    (ud / "env.ini").write_bytes(b"\xff\xfe" + ini.encode("utf-16-le"))
    f(c / "ProgramData" / "ContosoPinyin" / "AiCache" / "model_synthetic.bin")
    (c / "ProgramData" / "ContosoPinyin" / "cloud.ini").write_bytes(b"[Update]\r\nAutoCheck=1\r\nChannel=stable\r\n")
    f(c / "LocalAppData" / "ContosoPDF" / "pdf_viewer.exe")
    (pf / "Skins" / "default").mkdir(parents=True, exist_ok=True)
    (pf / "Skins" / "default" / "skin.xml").write_bytes(CONTOSO_SKIN)
    (ver / "biz_popup.dll").write_bytes(CONTOSO_POPUP_DLL)
    (pf / "Components" / "biz_center" / "promo.html").write_bytes(CONTOSO_PROMO_PAGE)

    d = root / "fabrikam"
    app = d / "Programs" / "FabrikamDrive"
    for n in ["FabrikamDrive.exe", "FabrikamDriveHost.exe", "FabrikamUpdate.exe", "ad_helper.exe", "FabrikamReport.exe"]:
        f(app / n)
    (app / "resources" / "web").mkdir(parents=True, exist_ok=True)
    (app / "resources" / "app.asar").write_bytes(FABRIKAM_ASAR)
    (app / "resources" / "web" / "main.css").write_bytes(FABRIKAM_WEB_CSS)
    (app / "resources" / "web" / "config.js").write_bytes(FABRIKAM_WEB_JS)
    (app / "resources" / "web" / "vip-banner.png").write_bytes(FABRIKAM_BANNER)
    f(app / "resources" / "app-update.yml", "provider: generic\nurl: https://updates.fabrikam-drive.example/\n")
    f(app / "resources" / "build-info.json", json.dumps({"name": "fabrikam-drive", "version": "5.3.1"}))
    f(app / "resources" / "plugins" / "promo_popup.exe")
    f(app / "resources" / "plugins" / "ai-assistant" / "index.js", "// synthetic\n")
    f(d / "LocalAppData" / "fabrikam-drive-updater" / "pending" / "FabrikamDrive-Setup-5.4.0.exe")
    f(d / "Roaming" / "FabrikamDrive" / "settings.json",
      '{\n  "promotions": { "showBanner": true, "lastShown": "2030-01-01" },\n  "window": { "width": 1200 }\n}\n')

    return {
        "CONTOSOPINYIN_ROOT": str(pf),
        "CONTOSOPINYIN_USERDATA": str(c / "LocalLow" / "ContosoPinyin.users"),
        "CONTOSOPINYIN_SHARED": str(c / "ProgramData" / "ContosoPinyin"),
        "CONTOSOPINYIN_PDFDIR": str(c / "LocalAppData" / "ContosoPDF"),
        "FABRIKAMDRIVE_ROOT": str(app),
        "FABRIKAMDRIVE_UPDATERCACHE": str(d / "LocalAppData" / "fabrikam-drive-updater"),
        "FABRIKAMDRIVE_APPDATA": str(d / "Roaming" / "FabrikamDrive"),
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--fake-root", type=Path, help="also create synthetic install trees under this folder")
    ap.add_argument("--no-build", action="store_true", help="skip building the single-file scripts")
    ap.add_argument("--out", type=Path, help="write every fixture flat into this folder instead of examples/ "
                                               "(used by the fleet-guards data_boundary reproducibility check)")
    a = ap.parse_args()

    for key, manifest, hooks, launchers in FIXTURES:
        d = a.out if a.out else EXAMPLES / key
        mpath = d / f"{key}.manifest.json"
        write(mpath, json.dumps(manifest, indent=2) + "\n")
        hpath = None
        if hooks:
            hpath = d / f"{key}.hooks.ps1"
            write(hpath, hooks, bom=True)
        if not a.no_build:
            build(mpath, hpath, d / f"{manifest['taskPrefix']}Debloat.ps1", launchers)
        print(f"wrote {d}")

    if a.fake_root:
        env = fake_tree(a.fake_root.resolve())
        print("\nfake installs created; point the scripts at them with:")
        for k, v in env.items():
            print(f"  $env:{k} = '{v}'")
        (a.fake_root / "env.json").write_text(json.dumps(env, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
