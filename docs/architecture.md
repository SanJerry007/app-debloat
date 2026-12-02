# How app-debloat Works

How the parts fit together, what the analysis looks for, and what a built script does by default. The stage-by-stage rules are in [SKILL.md](../skills/app-debloat/SKILL.md); manifest fields and engine action types in [manifest.md](../skills/app-debloat/reference/manifest.md); lever tradeoffs in [levers.md](../skills/app-debloat/reference/levers.md); the reasons in [PHILOSOPHY.md](../PHILOSOPHY.md).

## Components

The pipeline runs through five parts, in order.

1. **Analysis tools** (`skills/app-debloat/scripts/`), all read-only. `inventory.ps1` snapshots files, services, tasks, registrations, processes, connections and cross-app integrations; `elevated_readonly.ps1` collects the facts that need administrator rights under one UAC prompt; `launch_monitor.ps1` records launch chains, connections and resource use over time; `pe_triage.py` and `strscan.py` read binaries and packages; `snapshot_diff.py` and `new_files_since.py` compare states; `ui_pin_map.py` lists what pins a UI file before a vendor edit; the frida scripts confirm launches at run time; `setup_re_backend.ps1` installs or checks the optional REA and Ghidra backend.
2. **The evidence ledger** (`ledger.jsonl`, [ledger.md](../skills/app-debloat/reference/ledger.md)). Every finding is written there before the next stage starts, so a run resumes from it after a context reset. The analysis notes and the plan cite its entry IDs.
3. **The manifest** (`<app>.manifest.json` plus an optional hooks file). The approved plan, written as actions: target, lever, evidence, default or switch, check and undo.
4. **The engine** (`DebloatEngine.ps1`). `New-AppScript` inlines the engine and the manifest into one self-contained `<App>Debloat.ps1`, and with `-LauncherDir` writes the two one-click launchers next to it. The built script is the only thing that changes the machine.
5. **Maintenance scripts.** `Update-AppVersion.ps1` (read-only) sorts a manifest's actions against a new vendor build, `smoke_test.ps1` launches the app and flags a crash loop, and `Publish-Update.ps1` rebuilds and releases a per-app public repo.

Real ledgers, snapshots, manifests and verification records stay in the owner's private companion repo. A public per-app repo gets the built script, its launchers, docs and synthetic examples only; [examples/](../examples/) shows two built from invented apps.

## What a Built Script Does

One mode per run:

- **Dry run** (no switch): prints the plan, each Keep switch and what it would skip; changes nothing.
- **`-Apply`** (elevated): executes exactly the printed plan, journaling each target's original state before the first change under `%ProgramData%\AppDebloat\<app>\`.
- **`-Install`** (elevated): after a clean apply, registers a watch task that re-asserts the blocking actions at logon and every 6 hours.
- **`-Uninstall`** (elevated): replays the journal in reverse and restores only what still holds the value the script wrote; anything else is reported as a conflict and left alone.

The script refuses an app version it was not built for, except a new build inside a declared version family: there it keeps every version-agnostic action running, re-pins vendor edits whose anchors still match exactly, and reports the rest as `PEND`. The first run on such a version writes a `NOTICE` line to `history.log` and runs the owner's own `notify.cmd` if one exists in the state folder. Nothing is downloaded. The maintainer routine for that case is [maintenance.md](../skills/app-debloat/reference/maintenance.md).

`一键去广告.cmd` elevates once and runs `-Install` interactively: a Chinese menu offers the Keep switches (Enter, or 15 seconds without input, keeps none), the app is stopped first and restarted afterwards when it was running, and a short summary is printed. `撤销.cmd` runs `-Uninstall` the same way.

## What the Analysis Looks For

**Inside the app.** Launch chains (process spawns, DLL loads, COM activation, TSF and shell loads) confirmed at run time; config gates, including encrypted component tables and settings kept in shared memory; updaters, repair executables, SYSTEM services woken by COM and scheduled wake tasks; dynamically loaded telemetry and ad SDKs; remote-config switches; half-applied self-updates; helpers that start long after launch. Credential-like values on command lines are written as `<redacted>`.

**Reach into other software**, live or dormant:

- Context menus, including `SystemFileAssociations` entries.
- Icon overlays, ranked against the 11 of Explorer's 15 overlay slots that third parties get.
- This PC, Desktop and navigation pane namespace entries.
- Office and WPS add-ins (`Addins`, `Resiliency`, `LoadBehavior`), including payloads shipped unregistered.
- Browser extensions and native messaging hosts.
- Default-app takeover of file types, protocols and the browser (`UserChoice`).
- P2P engines and listening ports, vendor inbound allow rules and UPnP mappings.
- Staged installers dropped outside the install folders.
- In-app settings (ini and json files, Chromium `Local State` and `Preferences`), collected into a Settings Map with menu paths and toggle-probe results.

## Defaults and Their Side Effects

What the owner names as the core function stays; everything else the analysis finds is blocked by default. A Keep switch keeps one feature by skipping the defaults that would remove it. A few switches do the opposite and turn on a block that cannot be a default yet: unverified evidence, a discouraged lever such as a hosts entry, or a block that touches a core component.

Some defaults change how other software behaves. The plan and the per-app README name each with the switch that avoids it; the common ones:

- **Vendor browser extension blocked by policy:** Chrome and Edge show "Managed by your organization" while the policy value is set.
- **Magnet and torrent ownership released:** magnet links open nothing until another handler is picked, when the app was the only one.
- **Inbound block on a P2P engine:** downloads keep working; other peers can no longer pull from the machine.
- **Overlay identifiers removed:** the app's sync icons disappear after Explorer restarts, and other apps' overlays come back.
- **Updater blocked:** no more vendor updates, security fixes included; the plan says how to update by hand. No switch avoids this one; the plan states the cost.

## Safety Boundaries

The script touches only resolved install roots and declared folders, refuses drive roots, Windows, Program Files and the Users folder, stops processes by full path, disables vendor services instead of deleting them and never disables or excludes antivirus. A vendor file is edited only while it holds the original the analysis pinned by sha256, and comes back byte for byte on uninstall. The full list is [safety.md](../skills/app-debloat/reference/safety.md).
