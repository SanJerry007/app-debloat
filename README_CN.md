# app-debloat

把一个带广告的 Windows 软件精简到只剩你装它的用途，软件更新以后也不反弹。

[![Claude Code Skill](https://img.shields.io/badge/Claude%20Code-Skill-orange?style=flat)](https://docs.anthropic.com/en/docs/claude-code)
[![Version](https://img.shields.io/badge/version-1.2.0-blue?style=flat)](CHANGELOG.md)
[![Engine](https://img.shields.io/badge/engine-1.8.1-blue?style=flat)](skills/app-debloat/scripts/DebloatEngine.ps1)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Languages](https://img.shields.io/badge/Languages-EN%20%2F%20CN-blue?style=flat)](README.md)

[English](README.md) | [中文版](README_CN.md)

## 它做什么

- **找到真正的开关**：查清广告、AI 插件、遥测和更新器各由谁拉起，哪份配置真正决定它们跑不跑，加密的、放在共享内存里的设置都算。
- **堵住每条回来的路**：列出更新器、修复服务、远程配置这些会把组件装回来的路径，用最轻的手段逐条封住。
- **撤回对系统的改动**：右键菜单、图标角标、“此电脑”里的图标、Office 加载项、浏览器扩展、被抢走的默认打开方式、开机自启和 P2P 监听。
- **只交付一个脚本**：由 manifest 生成的单个 PowerShell 文件，默认只演练，每步都记日志，能完整撤销，登录时和每 6 小时自动重做一遍。
- **用行为来证明**：进程、模块、网络连接、核心功能测试、重启一次、触发一次修复，结果都记进证据账本。

## 设计理念

**只保留核心功能。** 你说清软件是拿来干什么的：网盘是上传下载，翻译软件是翻译，输入法是打字。其余的默认全部拦掉，软件对系统动过的手脚也一并撤回；想留哪个功能，就开对应的 Keep 开关。先找到真正的开关和每条回来的路，再用最轻的手段处置，最后用行为验证结果。详见 [PHILOSOPHY.md](PHILOSOPHY.md)。

## 安装与快速开始

在 Claude Code 里安装：

```
/plugin install github:SanJerry007/app-debloat
```

然后直接说需求，比如：“有道翻译老弹广告和 AI 助手，帮我找出是谁拉起来的，拦掉，但别影响翻译。”skill 先只读分析，写出方案，问你核心功能以外还用哪些，你同意后再生成脚本：

```powershell
.\ExampleDebloat.ps1               # 演练：打印方案和 Keep 开关，什么都不改
.\ExampleDebloat.ps1 -Apply        # 需要管理员；严格按打印的方案执行
.\ExampleDebloat.ps1 -Install      # 需要管理员；执行后在登录时和每 6 小时重新确认
.\ExampleDebloat.ps1 -Uninstall    # 需要管理员；按日志倒序恢复原状
```

拿到成品脚本的普通用户，双击 `一键去广告.cmd` 就行，双击 `撤销.cmd` 全部还原。

运行环境：Windows 10 或 11、Windows PowerShell 5.1、Python 3。REA 和 Ghidra 可选（`scripts/setup_re_backend.ps1`）。

## 默认处置与 Keep 开关

你说定核心功能，分析找到的其余东西在 `-Apply` 时一律拦掉。一个 Keep 开关留下一个功能（下表的开关名只是例子，每个软件的方案里各有各的名字）。

| 默认去掉 | Keep 开关 | 去掉期间的副作用 |
|---|---|---|
| AI 助手和 AI 工具入口 | `-KeepAi` | 不影响软件以外 |
| 图标角标 | `-KeepOverlays` | 其他软件的角标会重新出现 |
| 厂商浏览器扩展（Chrome、Edge 策略） | `-KeepBrowserExtension` | 浏览器显示“由你的组织管理” |
| P2P 入站 | `-KeepP2PSeeding` | 下载照常，别人不能再从你这里拉数据 |
| 广告、推广、遥测、开机自启、右键菜单 | 按软件而定 | 每个软件的方案里逐条写明 |
| 更新器 | 无 | 收不到厂商更新，方案里写明怎么手动更新 |

对厂商界面的改动（CSS、皮肤 XML、`.asar` 里的条目、精确字节补丁）只在你自己的机器上做，按 sha256 钉在分析过的那个文件上，撤销时逐字节还原。不解锁任何付费功能。

## 用它做出来的仓库

| 软件 | 仓库 |
|---|---|
| 搜狗输入法 | [sogou-ime-debloat](https://github.com/SanJerry007/sogou-ime-debloat) |
| 网易有道翻译 | [youdao-translate-debloat](https://github.com/SanJerry007/youdao-translate-debloat) |
| 夸克与夸克网盘 | [quark-debloat](https://github.com/SanJerry007/quark-debloat) |
| 百度网盘 | [baidu-netdisk-debloat](https://github.com/SanJerry007/baidu-netdisk-debloat) |

每个仓库默认去掉了什么、还有什么没覆盖到，见 [docs/how-it-works_CN.md](docs/how-it-works_CN.md#实际成果)。

## 局限

- 偏移只对分析过的版本有效。声明过的版本族里的新版本照常运行；锚点变了的改动标成 `PEND`，等重新分析。
- 注入到别的进程里的代码（输入法、Shell 扩展）没法单独按程序拦防火墙。
- 服务器下发的开关可以不改任何文件就改变行为。
- 有些 Electron 客户端会校验整个 `.asar`，找到这个校验之前，那里的改动只能关着。
- 拦掉更新器，也就收不到厂商的安全修复。

## 延伸阅读

- [工作原理](docs/how-it-works_CN.md)：流水线、能发现什么、处置手段、引擎操作、安全模型、版本更新。
- [设计理念](PHILOSOPHY.md)和[设计说明](docs/design-rationale.md)（英文）。
- [SKILL.md](skills/app-debloat/SKILL.md) 和[参考文档](skills/app-debloat/reference/)（英文）。
- [更新日志](CHANGELOG.md)和[路线图](ROADMAP.md)。

## 引用

用 [`CITATION.cff`](CITATION.cff)（GitHub 上的“Cite this repository”），或者：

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

用 app-debloat 做出来的仓库都带一个“Built with app-debloat”徽章、一节“致谢与引用”和一份引用它的 `CITATION.cff`，缺的部分由 `Publish-Update.ps1` 补上。

## 许可证

[MIT](LICENSE)
