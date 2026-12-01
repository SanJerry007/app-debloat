# How app-debloat Works

The detail behind the [README](../README.md): the pipeline, what it detects, the levers and engine action types, the safety model, updates and the real-world results. Field reference: [manifest.md](../skills/app-debloat/reference/manifest.md); lever trade-offs: [levers.md](../skills/app-debloat/reference/levers.md); design reasons: [PHILOSOPHY.md](../PHILOSOPHY.md).

## The Pipeline

| Stage | Goal | Main Tools |
|---|---|---|
| P0 Prepare | Install roots, versions and hashes; half-applied updates; elevated facts under one UAC prompt; RE backend; core function contract; risk tier; the updater noted before the first launch | `inventory.ps1`, `elevated_readonly.ps1`, `setup_re_backend.ps1` |
| P1 Inventory | Every file, service, task, registration, process and connection; before and after use; cross-app integrations; network exposure; resource use | `inventory.ps1`, `launch_monitor.ps1`, `strscan.py`, `snapshot_diff.py` |
| P2 Launch Chain and Gates | Who starts each bloat component and what decides whether it runs; toggle tests; the Settings Map; hash pins on the web UI before a vendor edit | `pe_triage.py`, REA or Ghidra, `frida/*.js`, `stop_app.ps1`, `ui_pin_map.py` |
| P3 Re-Install Paths | Every vector that brings junk back, each with a proof it is closed; vendor writes outside its own folders | Procmon, `new_files_since.py`, service recovery actions |
| P4 Plan | `plan.md`: each action with target, lever, evidence, default or option, original state, undo and check | `reference/plan-template.md`, `reference/levers.md` |
| P5 Build | One idempotent single-file script from a manifest | `DebloatEngine.ps1` `New-AppScript` |
| P6 Verify | Behavior after apply, after reboot, after a triggered repair or update | `launch_monitor.ps1`, `shot_windows.ps1`, `list_modules.ps1`, contract probes |
| P7 Keep Applied | A watch task re-asserts the blocking actions at logon and every 6 hours | the built script's `-Install` |

Every stage writes to the ledger before the next one starts, so a run resumes from the ledger after a context reset. Eight app-specific questions (tier and ban risk, injection, the real gate, settings that fight back, server switches, who writes the install folder, what only looks like bloat, cosmetic switches) must each have an anchored answer or a reasoned "unknown".

## What It Detects

**Inside the App.** Launch chains (process spawns, DLL loads, COM activation, TSF and shell loads) confirmed at run time; config gates, including encrypted component tables and settings kept in shared memory; updaters, repair executables, SYSTEM services woken by COM, scheduled wake tasks in vendor subfolders; dynamically loaded telemetry and ad SDKs; remote-config switches; half-applied self-updates and exe swaps on launch; helpers that start ten or more minutes after launch; credential-like values on command lines (written as `<redacted>`).

**Cross-App Hijacks.** A read-only sweep of every place the app plugs into other software, live or dormant:

- Context menus, including `SystemFileAssociations` and Windows 11 packaged menus.
- Icon overlays, with their rank among the 11 of Explorer's 15 overlay slots that third parties get, and which other vendors' overlays they push out.
- This PC, Desktop and navigation pane namespace entries.
- Office and WPS add-ins (`Addins`, `Resiliency`, `LoadBehavior`), and dormant add-in payloads that ship unregistered.
- Browser extensions (`Extensions\<id>` keys, policies, profile entries written from outside) and native messaging hosts for Chrome, Edge, Chromium, Brave and Firefox.
- Default-app takeover: file types, protocols and the browser, with key write times that separate an installer's choice from the owner's.
- P2P engines and listening ports: listener scope, UDP fan-out, vendor inbound allow rules, UPnP mappings, debugging ports.
- Staged installers: full packages downloaded into the profile or dropped outside the install folders.
- In-app settings: plain ini, json, `Local State` and `Preferences` keys, encrypted or server-side ones, and installer verbs and environment switches, collected into a Settings Map with menu paths and toggle-probe results.

## Levers and Engine Actions

Levers are picked least-flagged and narrowest first: config gate off, same-named placeholder, file or folder deny-write ACL, service disable, scheduled task disable, per-program firewall rule (outbound, or inbound for a listener), shell extension block, IFEO by image name, and a hosts block for names only the vendor's ads use, offered as an owner opt-in and never a default. Registry entry removal and a browser extension policy block answer the cross-app hijacks. When none of them reaches an ad that the same page, window or skin draws along with core UI, the script edits the vendor's own files on your machine: CSS, skin XML, HTML, JS, entries inside `.asar` archives, or an exact byte patch (a stored integrity hash included). Each edit is pinned to the analysed original by sha256, prefers changes to what is drawn over changes to what the client sends, and is undone byte for byte; a modified file is never published, nothing unlocks paid features, and no edit touches what the client sends to a payment, license or login endpoint. Some Electron clients check the whole archive, not only its header: there, any change to one entry made the UI host crash-loop after login, so an archive edit counts as verified only after P6 samples the UI host several times over a few minutes and finds no restart loop.

| Group | Engine Action Types |
|---|---|
| Services and Tasks | `service-disable`, `task-disable` (recursive `taskPath` search) |
| Files and Folders | `file-placeholder-dir`, `dir-placeholder-file`, `acl-deny-write` (`write` or `write+protect`, `emptyFirst`) |
| Processes and Network | `ifeo-block`, `firewall-block-program` (`Outbound` or `Inbound`), `hosts-block` (owner opt-in, not a default) |
| Registry and Shell | `reg-set` (including `Binary` StartupApproved flags), `reg-delete-key` (`match`, `matchDefault`), `reg-delete-value`, `shellext-block`, `toast-off` |
| Browser Policy | `browser-ext-block` (`ExtensionInstallBlocklist` for Chrome and Edge, optional `removeExternal`) |
| Settings Files | `ini-set`, `json-set` (both with `onlyWhenNotRunning`), `preboot-file-edit` (a one-shot pre-logon edit for settings held in shared memory) |
| Vendor Edits | `file-text-append` (a marked CSS, JS or HTML block), `xml-attr-set` (skin element attributes), `file-text-replace` (exact count), `asar-edit` (entries inside an `.asar`, header integrity updated), `byte-patch` (exact bytes, exact count), `file-stub` (an inert page, image or empty file, or a no-op exe compiled on the machine) |
| App-Specific | `hook` (named scriptblocks, for example a config codec that derives its key at run time from the owner's install) |

The full field reference is [manifest.md](../skills/app-debloat/reference/manifest.md); lever trade-offs and hijack recipes are in [levers.md](../skills/app-debloat/reference/levers.md).

## Defaults and Keep Switches

What you name as the core function contract stays; everything else the analysis finds is blocked when you run `-Apply`. A built script has two kinds of switches:

- **Keep switches** (`-KeepAi`, `-KeepOverlays`, `-KeepBrowserExtension`, ...) keep one feature: the default blocks that would remove it are skipped. The dry run lists each one with the actions it would skip.
- **Other switches** turn on a block that is not a default: one whose evidence is not yet verified, a discouraged lever such as a hosts entry, or one that touches a core component.

An action backed only by `inferred` or `hypothesis` evidence becomes a default only after verification runs showed the core function still working with it applied, once after apply and once after a reboot; the plan then prints `evidence inferred, verified by L-VER-012, L-VER-013`, and until then it waits behind its switch.

Some defaults change how other software behaves. The plan and the per-app README name each one with the Keep switch that avoids it; the common ones are:

| Default Block | Side Effect | Keep Switch Avoids It |
|---|---|---|
| Vendor browser extension blocked by Chrome and Edge policy | The browsers show "Managed by your organization" while the policy value is set | yes |
| Magnet and torrent ownership released | Magnet links open nothing until you pick another handler, when the app was the only one | yes |
| Inbound block on a P2P engine | Downloads keep working; other peers can no longer pull from your PC | yes |
| Overlay identifiers removed | The app's sync icons disappear (after Explorer restarts), and other apps' overlays come back | yes |
| Updater blocked | No more vendor updates, security fixes included; the plan says how to update by hand | no, the plan states the cost |

## Safety Model

- **Dry Run by Default.** The built script prints the plan and changes nothing; `-Apply` executes exactly the printed plan. One mode per run.
- **Core Contract as the Gate.** Non-core features are blocked by default; an `inferred` or `hypothesis` action is a default only when verification runs (recorded as `VER` ledger entries) showed the core function working with it applied. Unverified ones stay inactive behind named switches, and the plan lists them.
- **Journal and Undo.** Every change is journaled before it happens with its original state. `-Uninstall` replays the journal in reverse and restores only what still holds the value the tool wrote; anything else is reported as a conflict and left alone.
- **Watch Task.** `-Install` registers only after a clean apply, then re-asserts blocking actions at logon and every 6 hours. An unknown app version stops re-application until the analysis is redone.
- **Known Failures.** An explained, accepted failure (a security suite vetoing one service change) becomes a manifest `knownFailure {reason, ref}`: logged as a WARN with its reason on every run, so a new failure still shows as one.
- **Guards.** Only resolved install roots and declared folders are touched; drive roots, Windows, Program Files, the Users folder and reparse points are refused; processes are stopped by full path, then PID; vendor services are disabled, never deleted; antivirus is never disabled or excluded.
- **Vendor Edits, Local and Pinned.** A vendor file is edited only while it holds the original the analysis pinned by sha256 (or the script's own earlier edit over it); any other build is a drift failure that writes nothing. The bytes before each edit are kept and come back byte for byte on `-Uninstall`. `ui_pin_map.py` shows first which files an SRI attribute, a chunk hash map, asar integrity or an exe pins. After an archive edit, P6 samples the UI host repeatedly instead of looking once, because a client that checks the whole archive restarts in a loop rather than failing once.
- **Private Data Stays Private.** Ledgers, snapshots, journals and verification records live in a private companion repo; public outputs carry no extracted keys, decrypted configs, modified vendor files or vendor binaries.

## Updates and One-Click Launchers

A built script keeps working across most vendor updates. Declare the inspected lines of builds as version families (`"families": ["12.4.*"]`): on a new build inside a family the script, its watch task included, still runs every version-agnostic action, re-pins each vendor edit whose anchors match exactly on the new file (after an asar read-back, an XML check or `node --check`), and reports the rest as `PEND` with one line, `new version X: N pinned edit(s) pending adaptation`. The first watch run on a new version writes a `NOTICE` line to `history.log` and runs the owner's private `notify.cmd` when one exists. Nothing is ever downloaded.

The maintainer routine (`reference/maintenance.md`) covers only the delta. `Update-AppVersion.ps1` (read-only) sorts the actions into no change needed, anchors failing, and new components or autostarts. `smoke_test.ps1` launches the app and flags a crash loop over two minutes. `Publish-Update.ps1` rebuilds, scans for PII with your own patterns, bumps the version, commits, pushes and creates the release; it is a dry run by default and asserts the `gh` account.

For end users, `New-AppScript -LauncherDir` puts two launchers next to each script. `一键去广告.cmd` elevates once, offers the Keep switches in a Chinese menu (Enter keeps none), closes the app, applies, reopens it and prints a Chinese summary; `撤销.cmd` undoes everything the same way.

## Real-World Results

Per-app public repos built with this method:

| App | Version Analyzed | Kind | Removed by Default | Repo |
|---|---|---|---|---|
| Sogou Pinyin | 15.5 | Input method; the original case the method was distilled from | Ad popups and toast ads, the AI assistant, online stickers, game center and desktop pet, the PDF editor and its context menu, Tencent telemetry and ad SDKs, auto-update and component re-install | [sogou-ime-debloat](https://github.com/SanJerry007/sogou-ime-debloat) |
| NetEase Youdao Translate | 11.3.24.0 | Translation client (CEF), per-user install | The membership offer, the AI tool row (AIBox, AI writing, paper tools, rewriting), the AI assistant button, the knowledge base and simultaneous transcription tabs; the query box, model selector, document drop zone, screenshot translation and word and selection lookup stay. A hosts block for the ad hosts is an opt-in (`-BlockAdHosts`) | [youdao-translate-debloat](https://github.com/SanJerry007/youdao-translate-debloat) |
| Quark and Quark Netdisk | 7.4.9.1045 | Chromium-fork browser with a cloud drive and SYSTEM updater services | The first-month discount badge and the AI video summary, recording minutes and quick transfer tool tiles (an `app.asar` edit; the netdisk still opens and lists files), and silent 7.5.x installer downloads (a read-only placeholder file owned by Administrators at `{userData}\updates`) | [quark-debloat](https://github.com/SanJerry007/quark-debloat) |
| Baidu Netdisk | 8.2.1.102 | Cloud drive (Electron) with a BitTorrent engine, overlays and a SYSTEM utility service | Updates, log upload, inbound P2P, overlays, the context menu, the Office add-in, notifications, the browser extension, Open With entries, autostart and the This PC entry | [baidu-netdisk-debloat](https://github.com/SanJerry007/baidu-netdisk-debloat) |

The Youdao, Quark and Baidu rows come from live runs with engine 1.7.0. What they do not reach yet:

- **Youdao.** The result-page ad and AI toolbar edits are applied but not yet confirmed on screen.
- **Quark.** The edits for the PC backup card and the quick transfer sidebar dot did not take effect; this is under investigation.
- **Baidu.** In-window ads remain. Any edit to `core.asar`, even of one entry, made the UI host crash-loop after login, while the original runs stable: the client checks the whole archive. The `core.asar` ad edit ships off behind `-PatchCoreAsar` (experimental, do not use) until that check is located.

The listed version is the build that was analyzed. Offsets and paths hold for that build, and a script built with the engine refuses any other version (unless run with `-Force`) until its manifest is rebuilt from a fresh analysis.
