# app-debloat

<!-- generated:languages -->
**English** | [简体中文](README_CN.md)
<!-- /generated:languages -->

A Claude Code skill that builds a reversible PowerShell script to block ads, telemetry and auto-updaters in one Windows desktop app while keeping the features you use.

<!-- generated:badges -->
[![Claude Code: Skill](https://img.shields.io/badge/Claude%20Code-Skill-D97757)](https://docs.claude.com/en/docs/claude-code/skills)
[![Version: v1.4.0](https://img.shields.io/badge/Version-v1.4.0-blue)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
![Platform: Windows 10 | 11](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-0078D6)
![PowerShell: 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE)
<!-- /generated:badges -->

## How It Works

Tell the agent what should keep working, such as typing and dictionary sync in an input method. It inspects the installed app, identifies what starts or restores unwanted components, and shows you a plan. The generated script previews the changes by default. Its `Keep*` switches let you retain optional features.

On Sogou Pinyin 15.5.0.2004, the project recorded 49 threads in `SGTool` before blocking two SDKs and about 9 afterward. The process kept running. [Sogou case report](skills/app-debloat/reference/case-sogou.md#sdk-dll-removal-with-evidence)

## Which Tool Fits?

<!-- generated:comparison -->
| Tool | When to Use It | What It Does |
| --- | --- | --- |
| [app-debloat](skills/app-debloat/SKILL.md) | Keep using one Windows app while blocking unwanted components. | Generates a PowerShell script with a preview, per-feature options and undo. |
| [PopKiller](https://github.com/lmg325586/PopKiller#功能特性) | Close recurring pop-up windows. | Matches rules against the process or window title. You can pick a visible window to create a rule. |
| [Win11Debloat](https://github.com/Raphire/Win11Debloat#win11debloat) | Clean up Windows itself. | Runs PowerShell to remove selected preinstalled apps, disable Windows telemetry and customize the interface. |

Sources checked on 2026-12-06.
<!-- /generated:comparison -->

## Why It Works This Way

Apps like these are built to survive the usual cleanup: a settings toggle often only hides the entry point while the component still loads, and a deleted component comes back days later through a repair service. So the skill first finds the switch that really decides and every way back, then applies the lightest reversible lever, and verifies by processes, modules and network behavior rather than by whether files exist. The reason and cost of each principle are in [PHILOSOPHY.md](PHILOSOPHY.md).

## Install

For Claude Code 2.1.275 or later, use the first command in a session. For the skills CLI, use the second.

<!-- generated:install -->
```text
/plugin install app-debloat --marketplace SanJerry007/app-debloat
```

```bash
npx skills add SanJerry007/app-debloat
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

## Ready-Made Scripts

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
