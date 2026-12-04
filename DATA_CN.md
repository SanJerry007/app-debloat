# 数据文件

app-debloat 保存什么、放在哪里。真实运行只写进机主的私有伴生仓（`app-debloat-config`），从不写进本仓库。每个文件的位置见下方“目录结构”，由 [layout.json](layout.json) 生成。命令按地址取路径，例如某个软件的目录用 `python -m fleet_guards.layout_cli path <repo> apps app=<id> --write`，不要手工拼伴生仓路径。证据账本、方案和清单的格式见 [ledger.md](skills/app-debloat/reference/ledger.md)、[plan-template.md](skills/app-debloat/reference/plan-template.md) 和 [manifest.md](skills/app-debloat/reference/manifest.md)（英文）。

一个软件一个目录，以清单 id 命名。目录顶层放决定和记录（账本、分析视图、方案、清单、钩子、验证记录）；工具输出放进 `snapshots/`、`triage/` 和 `screens/`，账本引用的会话记录和探测脚本放进 `scratch/`，当前构建放进 `build/`，每个旧构建放进 `releases/`。账本里的锚点按相对于该软件目录的路径指向文件。本机的 `work` 目录里没有证据：要点记进账本后就删掉。

已安装脚本自己的状态（journal、`auto.log`、`history.log`、保存的 Keep 开关）留在本机 `%ProgramData%\AppDebloat\<id>\` 下，不进伴生仓。

## 目录结构

<!-- generated:layout -->
Generated from `layout.json`. Code asks for an address; the tree decides the path.

- `data/`: everything else the skill keeps
  - `apps/{app}/` `apps`: One folder per debloated app, named by its manifest id: the evidence, the decisions and the built script. Ledger anchors name files relative to this folder (protected).
    - `ledger.jsonl` `app-ledger`: The one evidence ledger: every claim with its ID, status and anchors; a run resumes from it.
    - `analysis.md` `app-analysis`: Readable view of the ledger by stage, citing entry IDs; holds no fact of its own.
    - `plan.md` `app-plan`: The reviewed P4 plan: what is blocked by default, what is kept and why, and each action's lever, undo and check.
    - `manifest.json` `app-manifest`: Build input: the actions, options and contract probes the plan approved.
    - `hooks.ps1` `app-hooks`: Build input: app-specific PowerShell functions the manifest calls.
    - `verification.md` `app-verification`: Verification record: counts and probe results before, after apply, after reboot and after a triggered repair or update.
    - `build/` `app-build`: The current built script and its one-click launchers (rebuild: `New-AppScript -ManifestPath manifest.json -HooksPath hooks.ps1 -OutFile build/<id>-debloat.ps1 -LauncherDir build`).
    - `releases/{release}.ps1` `app-releases`: Earlier builds kept byte for byte as they were installed, one per release; the current manifest cannot rebuild them.
    - `reports/{report}.{ext}` `app-reports`: Reports for the owner, one per round: live runs, durability, coverage, and sweep tables with their findings.
    - `snapshots/` `app-snapshots`: Captured machine state: inventories and their diffs, launch, process and module captures, new-file sweeps and elevated bundles.
    - `triage/` `app-triage`: Output derived from vendor files: PE triage, string scans and UI pin maps.
    - `screens/` `app-screens`: Screenshots of the app's own windows with their index files.
    - `scratch/` `app-scratch`: Transcripts, logs, small captures and one-off probe scripts the ledger cites; files over 50 MB are deleted once their findings are recorded.
  - `batches/` `batches`: Working files of one operation over several apps at once, such as an elevated install of rebuilt scripts; what it found goes into each app's ledger.
  - `pii-patterns.txt` `pii-patterns`: Regular expressions, one per line, that Publish-Update.ps1 -PiiPatternFile refuses to publish (written by the owner).
  - `research/` `research`: Design research behind changes to the skill: briefs and per-lens reports with their sources (protected).
  - `eval/` `eval`: Independent evaluation of skill releases.
    - `policy/` `eval-policy`: Frozen acceptance policy, rubric, proof tasks and query sets, pinned by their SHA-256 list; never edited in place (protected).
    - `runs/` `eval-runs`: Paired-run outputs, tool logs, trigger trials, scores and evidence manifests, one folder per gate attempt.
- local, `%LOCALAPPDATA%/skill-local/app-debloat-<id8>/`: losable caches, logs and scratch
  - `work/` `work`: Per-app working folders (work/<app>/): vendor exe working directories, full Procmon or ETW captures, dumps and downloaded packages. Summarize into the ledger; nothing here is evidence.

Skeleton: `.companion`, `.skill-config.json`, `README.md`, `.gitignore`.
<!-- /generated:layout -->
