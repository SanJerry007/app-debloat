# app-debloat

<!-- generated:languages -->
**English** | [简体中文](README_CN.md)
<!-- /generated:languages -->

Strip one adware-ish Windows app down to what you installed it for, and keep it that way after every update.

<!-- generated:badges -->
[![Claude Code: Skill](https://img.shields.io/badge/Claude%20Code-Skill-D97757)](https://docs.claude.com/en/docs/claude-code/skills)
[![Version: v1.3.3](https://img.shields.io/badge/Version-v1.3.3-blue)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
![Platform: Windows 10 | 11](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-0078D6)
![PowerShell: 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE)
<!-- /generated:badges -->

## What It Is (and Is Not)

A Claude Code skill for one installed third-party desktop app at a time: an input method, cloud drive, translator, office suite, OEM utility or IM client. You name the app's core function (typing for an input method, upload and download for a cloud drive). The skill maps what launches each ad, AI add-on, telemetry or updater component, which config really decides whether it runs, and every path that brings it back. It then builds one PowerShell script that blocks everything outside the core by default, including the app's hooks into the rest of the system (context menus, overlays, browser extensions, Office add-ins, autostart, P2P listeners). Each `Keep*` switch keeps one feature you still want.

The script is a dry run by default, journals every change, undoes it on request and re-applies itself at logon and every 6 hours. Vendor UI edits run only on your machine, pinned by sha256 to the analysed file and undone byte for byte.

It is not Windows-wide debloat (use Win11Debloat or winutil), an uninstaller, malware response or a browser ad blocker. It never unlocks paid features and never publishes modified vendor files or keys.

## Why It Works This Way

Apps like these are built to survive the usual cleanup: a settings toggle often only hides the entry point while the component still loads, and a deleted component comes back days later through a repair service. So the skill first finds the switch that really decides and every way back, then applies the lightest reversible lever, and verifies by processes, modules and network behavior rather than by whether files exist. The reason and cost of each principle are in [PHILOSOPHY.md](PHILOSOPHY.md).

## Install

<!-- generated:install -->
```text
/plugin install github:SanJerry007/app-debloat
```
<!-- /generated:install -->

Requirements: Windows 10 or 11, Windows PowerShell 5.1, Python 3. REA and Ghidra are optional (`scripts/setup_re_backend.ps1`).

## Configuration

There is no settings file. Analysis tools take their choices as arguments on each run, each app's choices live in its manifest, and an installed script keeps its Keep switches in its own state folder. The only per-machine settings are the backend tool locations that `setup_re_backend.ps1` records as user environment variables; [re-backends.md](skills/app-debloat/reference/re-backends.md#environment-variables) lists each one and what happens when it is unset.

## Use

Ask in plain words: "Youdao Translate keeps showing ads and an AI assistant; find what launches them and block it without breaking translation." The skill analyses read-only, writes a plan that says what is kept and why, asks which extras you still use, and builds the script once you approve. A built script, here for a made-up app:

```powershell
.\ExampleDebloat.ps1               # dry run: prints the plan and the Keep switches
.\ExampleDebloat.ps1 -Apply        # elevated; executes exactly the printed plan
.\ExampleDebloat.ps1 -Install      # elevated; apply, then re-assert at logon and every 6 hours
.\ExampleDebloat.ps1 -Uninstall    # elevated; replays the journal in reverse
```

End users can double-click `一键去广告.cmd` next to the script; `撤销.cmd` undoes everything.

## Limitations

- Offsets hold for the analysed build. New builds inside a declared version family keep running; edits whose anchors moved wait as `PEND` until re-analysed.
- Code injected into another process (an IME, a shell extension) cannot be firewalled per program.
- Server-pushed switches can change behavior without any file change.
- Some Electron clients check the whole `.asar`; edits there stay off until that check is found.
- Blocking an updater also blocks the vendor's security fixes.

## Built with app-debloat

| App | Repo |
|---|---|
| Sogou Pinyin | [sogou-ime-debloat](https://github.com/SanJerry007/sogou-ime-debloat) |
| NetEase Youdao Translate | [youdao-translate-debloat](https://github.com/SanJerry007/youdao-translate-debloat) |
| Quark and Quark Netdisk | [quark-debloat](https://github.com/SanJerry007/quark-debloat) |
| Baidu Netdisk | [baidu-netdisk-debloat](https://github.com/SanJerry007/baidu-netdisk-debloat) |

Each repo's README states its script's defaults, side effects and Keep switches.

## Documentation

<!-- generated:docs -->
- [DATA.md](DATA.md)
- [PHILOSOPHY.md](PHILOSOPHY.md)
- [ROADMAP.md](ROADMAP.md)
- [docs/architecture.md](docs/architecture.md)
<!-- /generated:docs -->

More reference:

- [SKILL.md](skills/app-debloat/SKILL.md): the pipeline, the app-specific checks and the hard rules.
- [Levers](skills/app-debloat/reference/levers.md), [manifest and engine actions](skills/app-debloat/reference/manifest.md), [safety](skills/app-debloat/reference/safety.md), [maintenance after vendor updates](skills/app-debloat/reference/maintenance.md).
- [Examples](examples/): synthetic manifests and built scripts for two made-up apps, generated by `tools/make_fixtures.py`.
- [Changelog](CHANGELOG.md).

## Citation and License

Cite with [`CITATION.cff`](CITATION.cff) ("Cite this repository" on GitHub). Repos built with app-debloat cite it as described in [maintenance.md](skills/app-debloat/reference/maintenance.md). [MIT](LICENSE).
