# app-debloat

<!-- generated:languages -->
[English](README.md) | **简体中文**
<!-- /generated:languages -->

想关掉某个 Windows 软件的广告弹窗、遥测或自动更新，又想保留常用功能？这个 Claude Code 技能会针对你装的那款软件生成一份可撤销的 PowerShell 脚本。

<!-- generated:badges -->
[![Claude Code: Skill](https://img.shields.io/badge/Claude%20Code-Skill-D97757)](https://docs.claude.com/en/docs/claude-code/skills)
[![Version: v1.4.0](https://img.shields.io/badge/Version-v1.4.0-blue)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
![Platform: Windows 10 | 11](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-0078D6)
![PowerShell: 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE)
<!-- /generated:badges -->

## 怎么用它精简软件

先告诉它哪些功能要留，比如输入法要能打字、同步词库。它会检查已经安装的软件，找出谁在启动广告组件、谁又会把组件装回来，再列出处理方案。生成的脚本默认先预览，想留下哪项可选功能，就打开对应的 `Keep*` 开关。

在搜狗拼音 15.5.0.2004 上，项目记录了屏蔽两个 SDK 前后的变化：`SGTool` 从 49 个线程降到约 9 个，进程仍在运行。[搜狗拼音案例（英文）](skills/app-debloat/reference/case-sogou.md#sdk-dll-removal-with-evidence)

## 哪个工具适合你？

<!-- generated:comparison -->
| 工具 | 适合什么情况 | 具体做法 |
| --- | --- | --- |
| [app-debloat](skills/app-debloat/SKILL.md) | 继续使用某个 Windows 软件，只拦掉不想要的组件。 | 生成 PowerShell 脚本，可先预览、按功能选择保留项，也能撤销。 |
| [PopKiller](https://github.com/lmg325586/PopKiller#功能特性) | 关掉反复出现的弹窗。 | 可按进程或窗口标题匹配规则，也可以点选屏幕上的弹窗来创建规则。 |
| [Win11Debloat](https://github.com/Raphire/Win11Debloat#win11debloat) | 精简 Windows 系统。 | 通过 PowerShell 移除选定的预装应用、关闭 Windows 遥测、调整系统界面。 |

资料核对日期：2026-12-06。
<!-- /generated:comparison -->

## 为什么这样设计

这类软件专门设计成能扛过常见的清理办法：界面上的开关常常只藏起入口，组件照样加载；删掉的组件过几天又被修复服务装回来。所以先找到真正起作用的开关和每一条回来的路，再用最轻、能撤销的手段处置，最后看进程、模块和网络行为来验证，不看文件在不在。每条原则的理由和代价见 [PHILOSOPHY.md](PHILOSOPHY.md)（英文）。

## 安装

在 Claude Code 2.1.275 或更高版本的会话里运行第一条命令。用 skills CLI 安装则运行第二条。

<!-- generated:install -->
```text
/plugin install app-debloat --marketplace SanJerry007/app-debloat
```

```bash
npx skills add SanJerry007/app-debloat
```
<!-- /generated:install -->

需要 Windows 10 或 11、Windows PowerShell 5.1 和 Python 3。REA 和 Ghidra 可选，用 `scripts/setup_re_backend.ps1` 安装和登记。

## 配置

没有配置文件。分析工具每次运行时用参数指定选择，每个软件的选择写在它自己的清单（manifest）里，装好的脚本把 Keep 开关存在自己的状态目录。唯一和机器有关的设置，是 `setup_re_backend.ps1` 找到分析后端后记下的位置，存成用户环境变量；每个变量的含义和没设时的行为见 [re-backends.md](skills/app-debloat/reference/re-backends.md#environment-variables)（英文）。

## 用法

直接用中文说需求就行，比如“有道翻译老弹广告和 AI 助手，帮我找出是谁拉起来的，拦掉，但别影响翻译”。skill 先只读分析，写一份计划说明留下什么、为什么留，问你哪些附加功能还在用，你点头后才生成脚本。下面是给一个虚构软件生成的脚本：

```powershell
.\ExampleDebloat.ps1               # 演练：打印计划和所有 Keep 开关，什么都不改
.\ExampleDebloat.ps1 -Apply        # 需管理员：照打印出来的计划执行
.\ExampleDebloat.ps1 -Install      # 需管理员：执行后在登录时和每 6 小时重新确认
.\ExampleDebloat.ps1 -Uninstall    # 需管理员：按日志倒序全部还原
```

普通用户不用碰命令行：双击脚本旁边的 `一键去广告.cmd` 就行，想恢复原样就双击 `撤销.cmd`。

## 局限

- 字节偏移只对分析过的那个版本成立。声明过的版本族里出了新版本，脚本照常运行；锚点挪了位置的改动标成 `PEND`，等重新分析。
- 注入到别的进程里的代码（输入法、外壳扩展）没法按程序单独设防火墙规则。
- 服务器下发的开关不改任何文件也能改变软件行为。
- 有些 Electron 客户端会校验整个 `.asar`，找到这道校验之前，对它的改动一直关着。
- 拦掉更新器，也就收不到厂商的安全修复。

## 用 app-debloat 做出来的仓库

| 软件 | 仓库 |
|---|---|
| 搜狗拼音 | [sogou-ime-debloat](https://github.com/SanJerry007/sogou-ime-debloat) |
| 网易有道翻译 | [youdao-translate-debloat](https://github.com/SanJerry007/youdao-translate-debloat) |
| 夸克与夸克网盘 | [quark-debloat](https://github.com/SanJerry007/quark-debloat) |
| 百度网盘 | [baidu-netdisk-debloat](https://github.com/SanJerry007/baidu-netdisk-debloat) |

每个仓库的 README 都写明了脚本默认拦什么、有什么副作用、有哪些 Keep 开关。

## 文档

<!-- generated:docs -->
- [DATA_CN.md](DATA_CN.md)
- [PHILOSOPHY.md](PHILOSOPHY.md)（英文）
- [ROADMAP.md](ROADMAP.md)（英文）
- [docs/architecture.md](docs/architecture.md)（英文）
<!-- /generated:docs -->

更多参考（英文）：

- [SKILL.md](skills/app-debloat/SKILL.md)：流水线、针对具体软件要查的问题和硬性规则。
- [处置手段](skills/app-debloat/reference/levers.md)、[清单与引擎动作](skills/app-debloat/reference/manifest.md)、[安全规则](skills/app-debloat/reference/safety.md)、[厂商更新后的维护](skills/app-debloat/reference/maintenance.md)。
- [examples/](examples/)：两个虚构软件的示例清单和生成脚本，由 `tools/make_fixtures.py` 生成。
- [CHANGELOG.md](CHANGELOG.md)。

## 引用与许可

引用请用 [`CITATION.cff`](CITATION.cff)（GitHub 页面上的 “Cite this repository”）。用 app-debloat 做出来的仓库怎么引用它，见 [maintenance.md](skills/app-debloat/reference/maintenance.md)。许可证 [MIT](LICENSE)。
