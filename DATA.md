# Data Files

What app-debloat keeps and where. Real runs write only to the owner's private companion repository
(`app-debloat-config`), never to this repository. Where each file lives is the tree under Layout
below, generated from [layout.json](layout.json). Commands ask for a path by address, for example
`python -m fleet_guards.layout_cli path <repo> apps app=<id> --write` for one app's folder, and never
build a companion path by hand. The formats of the ledger, the plan and the manifest are in
[ledger.md](skills/app-debloat/reference/ledger.md),
[plan-template.md](skills/app-debloat/reference/plan-template.md) and
[manifest.md](skills/app-debloat/reference/manifest.md).

One app is one folder, named by its manifest id. Its top holds the decisions and the record (ledger,
analysis view, plan, manifest, hooks, verification record); tool output goes into `snapshots/`,
`triage/` and `screens/`, the transcripts and probe scripts the ledger cites into `scratch/`, the
current build into `build/` and each earlier build into `releases/`. Ledger anchors name files
relative to the app's folder. Nothing in the machine-local `work` folder is evidence: summarize it
into the ledger, then delete it.

The installed script's own state (journal, `auto.log`, `history.log`, saved Keep switches) stays on
the machine under `%ProgramData%\AppDebloat\<id>\`, outside the companion.

## Layout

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
