# app-debloat

把一个带广告的 Windows 软件精简到只剩你装它的用途，软件更新以后也不反弹。

<!-- generated:badges -->
[![Claude Code: Skill](https://img.shields.io/badge/Claude%20Code-Skill-D97757)](https://docs.claude.com/en/docs/claude-code/skills)
[![Version: v1.3.2](https://img.shields.io/badge/Version-v1.3.2-blue)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-green)](LICENSE)
![Platform: Windows 10 | 11](https://img.shields.io/badge/Platform-Windows%2010%20%7C%2011-0078D6)
![PowerShell: 5.1](https://img.shields.io/badge/PowerShell-5.1-5391FE)
<!-- /generated:badges -->

[English](README.md) | [中文版](README_CN.md)

## 它做什么

这是一个 Claude Code skill，一次只处理一个装好的第三方桌面软件：输入法、网盘、翻译软件、办公套件、厂商工具或聊天客户端。你说清它的核心用途（输入法是打字，网盘是上传下载），skill 先只读分析：广告、AI 插件、遥测和更新器各由谁拉起，哪份配置真正决定它们跑不跑，哪些路径会把它们装回来。然后生成一个 PowerShell 脚本，把核心以外的东西默认全部拦掉，软件对系统动过的手脚（右键菜单、图标角标、浏览器扩展、Office 加载项、开机自启、P2P 监听）也一并撤回；想留哪个功能，就开对应的 Keep 开关。

脚本默认只演练，每一步都记日志，能完整撤销，登录时和每 6 小时自动重新确认一遍。对厂商界面的改动只在你自己的机器上做，按 sha256 钉在分析过的文件上，撤销时逐字节还原。它不解锁付费功能，也不发布改过的厂商文件或密钥。普通用户拿到成品脚本后，双击旁边的 `一键去广告.cmd` 就行，双击 `撤销.cmd` 全部还原。

## 为什么这样设计

只保留核心功能，是因为这类软件专门设计成能扛过常见的清理办法：界面上的开关常常只是藏起入口，删掉的组件过几天又被修复服务装回来。所以先找到真正的开关和每条回来的路，再用最轻、能撤销的手段处置，最后用进程、模块和网络行为来验证。理由和代价见 [PHILOSOPHY.md](PHILOSOPHY.md)（英文）。

## 安装

在 Claude Code 里运行 `/plugin install github:SanJerry007/app-debloat`。需要 Windows 10 或 11、Windows PowerShell 5.1 和 Python 3；REA 和 Ghidra 可选。装好后直接用中文说需求，比如“有道翻译老弹广告和 AI 助手，帮我拦掉，但别影响翻译”。

## 配置

没有配置文件。分析工具每次运行时用参数指定选择，每个软件的选择写在它自己的清单里，装好的脚本把 Keep 开关存在自己的状态目录。唯一和机器有关的设置是 `setup_re_backend.ps1` 记下的分析后端位置，存成用户环境变量；每个变量的含义和没设时的行为见 [re-backends.md](skills/app-debloat/reference/re-backends.md#environment-variables)（英文）。

## 延伸阅读（英文）

- [README.md](README.md)：用法、局限和用它做出来的仓库。
- [docs/architecture.md](docs/architecture.md)：各部分怎么配合，能发现什么，默认拦什么、有什么副作用。
- [SKILL.md](skills/app-debloat/SKILL.md)：流水线和硬性规则。
- [examples/](examples/)：两个虚构软件的示例清单和生成脚本，由 `tools/make_fixtures.py` 生成。
- [ROADMAP.md](ROADMAP.md) 和 [CHANGELOG.md](CHANGELOG.md)。
- 引用见 [CITATION.cff](CITATION.cff)，许可证 [MIT](LICENSE)。
