# Roadmap

Current: **v1.2.0**

Release history is recorded in [CHANGELOG.md](CHANGELOG.md).

## v1.2.0 (current)
- Version families (engine 1.8.0): a new build inside a declared family keeps every version-agnostic action running, re-pins vendor edits whose anchors still match exactly and reports the rest as PEND; `Update-AppVersion.ps1`, `smoke_test.ps1` and `Publish-Update.ps1` turn a vendor update into a delta-only rebuild and release (`reference/maintenance.md`).
- Engine 1.8.1; the skill moved to SanJerry007/app-debloat; short READMEs with the detail in `docs/how-it-works.md`.
- One-click launchers (`一键去广告.cmd`, `撤销.cmd`) next to each per-app script.
- Attribution: every public repo built with app-debloat cites it (badge, credit section with the engine version, `CITATION.cff`, MIT), and every built script starts with an attribution header; the skill has its own `CITATION.cff`.

## v1.1.0
- Keep only the core: everything outside an app's core function contract, its changes to the system included, is blocked by default; options are mainly Keep switches (`unless`) that keep one feature, the few `when` options that remove more say why they are not defaults, and the dry run lists what each one keeps or enables.
- `verifiedBy` on manifest actions: an `inferred` or `hypothesis` action is a default once P6 `VER` entries show the core contract held with it applied, after apply and after a reboot; the plan labels it `evidence inferred, verified by L-VER-012, L-VER-013`.
- Vendor edits on the owner's machine (engine 1.7.0): `file-text-append`, `xml-attr-set`, `file-text-replace`, `asar-edit`, `byte-patch` and `file-stub`, each pinned to the analysed original by sha256 and undone byte for byte; `ui_pin_map.py` first lists what pins each file. Some Electron clients check the whole archive, so P6 samples the UI host repeatedly after an archive edit.
- `hosts-block` writes one marked block per action and refuses shared domains; it is an owner opt-in, never a default.
- Real-world scripts for Youdao Translate, Quark and Baidu Netdisk rebuilt on these rules; the README lists what each removes and what it does not reach yet.

## v1.0.0
- Pipeline P0 to P7 with mandatory app-specific checkpoints, an evidence ledger that survives context resets, category profiles (IME, Electron/CEF, Chromium-fork browser, netdisk and downloader, Tencent IM, OEM utility, office suite) and a worked Sogou Pinyin case.
- Cross-app hijack coverage: context menus, icon overlays and their slot rank, This PC and Desktop namespace entries, Office and WPS add-ins, browser extensions and native messaging hosts, default-app takeover, P2P engines and listening ports, staged installers, dormant payloads, and a Settings Map of in-app switches with toggle probes.
- Read-only analysis tools: `inventory.ps1`, `elevated_readonly.ps1` (one UAC prompt), `launch_monitor.ps1` (launch chains, connections, resource sampling), `pe_triage.py` (imports, launch strings, xrefs; optional REA decompilation), `strscan.py` (keyword sets in large binaries and packages), `snapshot_diff.py`, `new_files_since.py`, `list_modules.ps1`, `shot_windows.ps1`, `stop_app.ps1` and frida tracers.
- Manifest-driven engine with 18 action types that builds one single-file script per app with dry run, `-Apply`, `-Install`, `-Uninstall` and a write-ahead journal: exactly one mode per run, unknown versions refused in every mutating mode, real-path and vendor-identity checks on roots and targets, `inferred` and `hypothesis` actions inactive behind named options, undo that restores only what the tool wrote and reports conflicts, per-target `knownFailure`, re-created placeholders, and an uninstall that keeps its journal when anything fails.
- `reference/plan-template.md`: the five required plan sections (core preservation, targeted levers, durability, reversibility, feasibility and honesty).
- RE backend doctor and installer for REA + Ghidra 12.1.4 + JDK 21, with ReVa or pyghidra-mcp and pefile/capstone fallbacks.
- Verification limits: the engine was exercised in live apply, verify and watch-task runs on three real apps and on synthetic trees; there is no sandbox suite for repeatable apply, reboot and repair cycles yet.

## Planned
- Windows Sandbox and Hyper-V checkpoint harness for repeatable apply, reboot and repair cycles.
- Order manifest actions by antivirus-flag risk automatically instead of by manifest order.
- A signed no-op stub as an IFEO target option.
- More category profiles as new apps are processed.
