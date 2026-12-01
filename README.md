# app-debloat

Strip one adware-ish Windows app down to what you installed it for, and keep it that way after every update.

[![Claude Code Skill](https://img.shields.io/badge/Claude%20Code-Skill-orange?style=flat)](https://docs.anthropic.com/en/docs/claude-code)
[![Version](https://img.shields.io/badge/version-1.2.0-blue?style=flat)](CHANGELOG.md)
[![Engine](https://img.shields.io/badge/engine-1.8.1-blue?style=flat)](skills/app-debloat/scripts/DebloatEngine.ps1)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Languages](https://img.shields.io/badge/Languages-EN%20%2F%20CN-blue?style=flat)](README_CN.md)

[English](README.md) | [中文版](README_CN.md)

## What It Does

- **Finds the Real Gate.** Maps who launches each ad, AI add-on, telemetry or updater component and which config actually decides whether it runs, encrypted or shared-memory settings included.
- **Closes Every Way Back.** Lists each path that re-installs junk (updaters, repair services, remote config) and blocks it with the least invasive lever.
- **Undoes the System Hooks.** Context menus, overlays, This PC entries, Office add-ins, browser extensions, default-app takeovers, autostart and P2P listeners.
- **Ships One Script.** A single PowerShell file built from a manifest: dry run by default, journaled, fully reversible, re-applied at logon and every 6 hours.
- **Proves It by Behavior.** Processes, modules, connections, a core-function probe, a reboot and a triggered repair, all recorded in an evidence ledger.

## Design Philosophy

**Keep Only the Core.** You name what the app is for: upload and download for a cloud drive, translation for a translator, typing for an input method. Everything else is blocked by default, including what the app changed on the rest of the system, and each Keep switch brings back one feature you still want. Find the real gate and every way back, use the least invasive lever, prove the result by behavior. More in [PHILOSOPHY.md](PHILOSOPHY.md).

## Install and Quick Start

Install the skill in Claude Code:

```
/plugin install github:SanJerry007/app-debloat
```

Then ask in plain words: "Youdao Translate keeps showing ads and an AI assistant; find what launches them and block it without breaking translation." The skill analyses read-only, writes a plan, asks which extras you still use, and builds the script once you approve:

```powershell
.\ExampleDebloat.ps1               # dry run: prints the plan and the Keep switches
.\ExampleDebloat.ps1 -Apply        # elevated; executes exactly the printed plan
.\ExampleDebloat.ps1 -Install      # elevated; apply, then re-assert at logon and every 6 hours
.\ExampleDebloat.ps1 -Uninstall    # elevated; replays the journal in reverse
```

End users of a built script just double-click `一键去广告.cmd`; `撤销.cmd` undoes everything.

Requirements: Windows 10 or 11, Windows PowerShell 5.1, Python 3. REA and Ghidra are optional (`scripts/setup_re_backend.ps1`).

## Defaults and Keep Switches

You name the core function; everything else the analysis finds is blocked on `-Apply`. Each Keep switch keeps one feature (example names; each app's plan names its own).

| Removed by Default | Keep Switch | Side Effect While Removed |
|---|---|---|
| AI assistants and AI tool entries | `-KeepAi` | None outside the app |
| Icon overlays | `-KeepOverlays` | Other apps' overlays come back |
| Vendor browser extension (Chrome and Edge policy) | `-KeepBrowserExtension` | Browsers show "Managed by your organization" |
| Inbound P2P | `-KeepP2PSeeding` | Downloads work; peers can no longer pull from you |
| Ads, promotions, telemetry, autostart, context menus | per app | Listed in each app's plan |
| Updater | none | No vendor updates; the plan says how to update by hand |

Vendor UI edits (CSS, skin XML, `.asar` entries, exact byte patches) run only on your machine, pinned to the analysed file by sha256 and undone byte for byte. Nothing unlocks paid features.

## Built with app-debloat

| App | Repo |
|---|---|
| Sogou Pinyin | [sogou-ime-debloat](https://github.com/SanJerry007/sogou-ime-debloat) |
| NetEase Youdao Translate | [youdao-translate-debloat](https://github.com/SanJerry007/youdao-translate-debloat) |
| Quark and Quark Netdisk | [quark-debloat](https://github.com/SanJerry007/quark-debloat) |
| Baidu Netdisk | [baidu-netdisk-debloat](https://github.com/SanJerry007/baidu-netdisk-debloat) |

What each removes and what it does not reach yet: [docs/how-it-works.md](docs/how-it-works.md#real-world-results).

## Limitations

- Offsets hold for the analysed build. New builds inside a declared version family keep running; edits whose anchors moved wait as `PEND` until re-analysed.
- Code injected into another process (an IME, a shell extension) cannot be firewalled per program.
- Server-pushed switches can change behavior without any file change.
- Some Electron clients check the whole `.asar`; edits there stay off until that check is found.
- Blocking an updater also blocks the vendor's security fixes.

## Learn More

- [How it works](docs/how-it-works.md): pipeline, detection, levers, engine actions, safety model, updates.
- [Design philosophy](PHILOSOPHY.md) and [design rationale](docs/design-rationale.md).
- [SKILL.md](skills/app-debloat/SKILL.md) and the [references](skills/app-debloat/reference/).
- [Changelog](CHANGELOG.md) and [roadmap](ROADMAP.md).

## Citation

Use [`CITATION.cff`](CITATION.cff) ("Cite this repository" on GitHub), or:

```bibtex
@software{app_debloat,
  author  = {SanJerry007},
  title   = {app-debloat},
  version = {1.2.0},
  year    = {2026},
  url     = {https://github.com/SanJerry007/app-debloat},
  license = {MIT}
}
```

Repos built with app-debloat carry a "Built with app-debloat" badge, an Acknowledgements and Citation section and a `CITATION.cff` that cites it; `Publish-Update.ps1` fills in whatever is missing.

## License

[MIT](LICENSE)
