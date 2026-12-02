# app-debloat

Strip one adware-ish Windows app down to what you installed it for, and keep it that way after every update.

[![Claude Code Skill](https://img.shields.io/badge/Claude%20Code-Skill-orange?style=flat)](https://docs.anthropic.com/en/docs/claude-code)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README.md) | [中文版](README_CN.md)

## What It Is (and Is Not)

A Claude Code skill for one installed third-party desktop app at a time: an input method, cloud drive, translator, office suite, OEM utility or IM client. You name the app's core function (typing for an input method, upload and download for a cloud drive). The skill maps what launches each ad, AI add-on, telemetry or updater component, which config really decides whether it runs, and every path that brings it back. It then builds one PowerShell script that blocks everything outside the core by default, including the app's hooks into the rest of the system (context menus, overlays, browser extensions, Office add-ins, autostart, P2P listeners). Each `Keep*` switch keeps one feature you still want.

The script is a dry run by default, journals every change, undoes it on request and re-applies itself at logon and every 6 hours. Vendor UI edits run only on your machine, pinned by sha256 to the analysed file and undone byte for byte.

It is not Windows-wide debloat (use Win11Debloat or winutil), an uninstaller, malware response or a browser ad blocker. It never unlocks paid features and never publishes modified vendor files or keys.

## Install

```
/plugin install github:SanJerry007/app-debloat
```

Requirements: Windows 10 or 11, Windows PowerShell 5.1, Python 3. REA and Ghidra are optional (`scripts/setup_re_backend.ps1`).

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

## Learn More

- [SKILL.md](skills/app-debloat/SKILL.md): the pipeline, the app-specific checks and the hard rules.
- [How it works](docs/architecture.md): the components, what the analysis looks for, defaults and their side effects.
- [Philosophy](PHILOSOPHY.md), [levers](skills/app-debloat/reference/levers.md), [manifest and engine actions](skills/app-debloat/reference/manifest.md), [safety](skills/app-debloat/reference/safety.md), [maintenance after vendor updates](skills/app-debloat/reference/maintenance.md).
- [Roadmap](ROADMAP.md) and [changelog](CHANGELOG.md).

## Citation and License

Cite with [`CITATION.cff`](CITATION.cff) ("Cite this repository" on GitHub). Repos built with app-debloat cite it as described in [maintenance.md](skills/app-debloat/reference/maintenance.md). [MIT](LICENSE).
