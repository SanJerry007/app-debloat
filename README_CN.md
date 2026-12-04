# app-debloat

<!-- generated:languages -->
[English](README.md) | **简体中文**
<!-- /generated:languages -->

把一个带广告的 Windows 软件精简到只剩你装它的用途，软件更新以后也不反弹。

<!-- generated:badges -->
[![Claude Code: Skill](https://img.shields.io/badge/Claude%20Code-Skill-D97757)](https://docs.claude.com/en/docs/claude-code/skills)
[![Version: v1.4.0](https://img.shields.io/badge/Version-v1.4.0-blue)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
![Platform: Windows 10 | 11](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-0078D6)
![PowerShell: 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE)
<!-- /generated:badges -->

## 它做什么，不做什么

这是一个 Claude Code skill，一次只处理一个装好的第三方桌面软件：输入法、网盘、翻译软件、办公套件、厂商工具或聊天客户端。你先说清它的核心用途（输入法是打字，网盘是上传下载），skill 再只读分析：广告、AI 插件、遥测和更新器各由谁拉起，哪份配置真正决定它们跑不跑，哪些路径会把它们装回来。分析完生成一个 PowerShell 脚本，核心以外的东西默认全部拦掉，软件伸到系统别处的手脚（右键菜单、图标角标、浏览器扩展、Office 加载项、开机自启、P2P 监听）也一并撤回。还想留哪个功能，打开对应的 `Keep*` 开关就行。

脚本默认只演练，每一步改动都记日志，随时能完整撤销，装好后在登录时和每 6 小时自动重新确认一遍。改厂商界面文件只在你自己的机器上做，按 sha256 钉在分析过的那份原文件上，撤销时逐字节还原。

它不做整个 Windows 的精简（那是 Win11Debloat、winutil 的活），也不是卸载工具、杀毒工具或浏览器广告拦截器。它从不解锁付费功能，也从不发布改过的厂商文件或密钥。

## 为什么这样设计

这类软件专门设计成能扛过常见的清理办法：界面上的开关常常只藏起入口，组件照样加载；删掉的组件过几天又被修复服务装回来。所以先找到真正起作用的开关和每一条回来的路，再用最轻、能撤销的手段处置，最后看进程、模块和网络行为来验证，不看文件在不在。每条原则的理由和代价见 [PHILOSOPHY.md](PHILOSOPHY.md)（英文）。

## 安装

<!-- generated:install -->
```text
/plugin install github:SanJerry007/app-debloat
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
