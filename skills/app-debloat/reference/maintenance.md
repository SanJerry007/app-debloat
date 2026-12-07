# Maintenance: Keeping a Published Script Current

A vendor update should cost the delta, not a new pipeline run. Most updates change no gate: the same placeholders,
registry values, tasks and firewall rules still apply, and only a few vendor edits meet a file with a new sha256.
This routine finds that delta, adapts only it, proves the app still starts, and republishes. Real snapshots, ledger
entries and smoke-test records are DATA and go to the private companion; the public repo gets only the rebuilt
script, its launchers and docs.

## What the Script Already Absorbs

Declare a version family in the manifest (`version.supported.families`, `reference/manifest.md` Version Families)
for every line of builds you inspected. On a new build inside a family the installed script, including its watch
task, keeps running every version-agnostic action, re-pins each vendor edit whose anchors still match exactly
(`learned-pins.json`, journaled), and reports the rest as `PEND` with one line:
`new version X: N pinned edit(s) pending adaptation (ids)`. The first watch run on that version writes a `NOTICE`
line to `history.log` and, when the owner created `notify.cmd` in the state folder, calls it once. Nothing is
downloaded, ever: the public script ships no update channel and no notification endpoint.

A version outside every family is still refused until the manifest is rebuilt.

## The Routine

1. **Detect.** A `NOTICE` or `PENDING:` line in `%ProgramData%\AppDebloat\<id>\history.log`, the owner's
   `notify.cmd` message, or a vendor release note. Note the version and take a fresh inventory snapshot of the new
   build (`inventory.ps1 -Out $App\snapshots\after-update.json`).
2. **Check.** Run `scripts/Update-AppVersion.ps1` (read-only) against the manifest, with the snapshot taken on the
   old build:

   ```powershell
   & "$S\Update-AppVersion.ps1" -ManifestPath <manifest> -HooksPath <hooks> `
       -PreviousSnapshot $App\snapshots\before.json -CurrentSnapshot $App\snapshots\after-update.json
   ```

   It resolves the root with the identity checks, classes the version (tested, new build of a family, outside every
   family), plans every action as a dry run does (gated ones included), re-tests every vendor-edit anchor with the
   re-pin checks, and diffs the snapshots. Three buckets, three exit codes:

   | Exit | Bucket | Next step |
   |---|---|---|
   | 0 | No Change Needed | add the version to `versions` (or rely on the family), rebuild, smoke test, publish |
   | 1 | Anchors Failing | step 3 for the listed actions only |
   | 2 | New Components or Autostarts | P1 to P3 on the new items first (`reference/pipeline.md`), then step 3 |

3. **Adapt only the delta.** For each failing anchor, redo P2 on that one file of the new build: find the new
   anchor (`strscan.py`, `ui_pin_map.py`), update `find`/`regex`/`match`/`count` and `expectSha256` (keep the old
   sha256 too while the old build is still in the field), and add a ledger entry. For a `byte-patch`, re-derive the
   pattern by analysis; set `allowRepin: true` only when the pattern is specific enough that an exact count on a
   future build means the same instruction. A new component or autostart gets its own actions per
   `reference/levers.md`, behind the same evidence rules as at first build. Do not touch actions in the
   No Change Needed bucket.
4. **Rebuild and dry run.** `New-AppScript ... -LauncherDir <public repo folder>`; run the dry run on the new build
   and confirm the plan holds no `PEND` and no `FAIL`.
5. **Smoke test.** After `-Apply` on the owner's machine, run `scripts/smoke_test.ps1 -Exe <main exe> -UiProcess
   <ui host>`: it starts the app from a private working folder, samples its processes every 5 seconds for 2
   minutes, flags a crash (the UI host gone) or a crash loop (UI host replaced twice or more after startup), takes
   screenshots with `shot_windows.ps1`, and prints PASS or FAIL. An archive or integrity-checked file edit needs
   this repeated sampling: a client that checks the whole archive crashes after login, not at start. Then run the
   core-function probe of the manifest (P6) and record both as `VER` entries.
6. **Publish.** `scripts/Publish-Update.ps1` (local only, no CI) rebuilds the script and launchers from manifest
   and hooks into a temp folder, lists what changed in the public repo folder, bumps the patch version in
   `CHANGELOG.md` and the README badges, scans every file it would publish and every tracked file with the PII
   patterns you pass (`-PiiPattern`, or `-PiiPatternFile` pointing at the companion's `pii-patterns` file; the script holds none),
   and asserts that `gh` is signed in as `-GhAccount`. Dry run by default; `-Execute` commits with a short English
   message (hooks run), pushes and creates the release with the script, both launchers and a zip of all three. Before the scan
   it fills whatever attribution the repo lacks (next section); it never refuses over it.

## Helping Users Find the Right Script

The plugin README links to the ready-made scripts. Start a new script's English and Chinese READMEs
from the [per-app README template](../templates/per-app-readme.md). Fill it from the released script
and the documented result for its tested build. Use the same evidence when updating existing READMEs.
The publisher adds a credit linking readers back to the skill's installation instructions.

Choose alternatives that answer the same user request. Check each feature on the other project's own
page, link it in the comparison, and describe when each tool fits. Scope numbers to the build and
observation that produced them. For the plugin, edit the dated rows in `alternatives.json` once for
both languages. Run `python tools/render_listing.py` from the repository root to refresh both tables,
the skill description, marketplace and install commands. Use `--sync-github` to set the plugin's
GitHub description from its English README lead and topics from its manifest keywords. For a script
repository, use its own English lead and topics for the app, Windows and PowerShell.

## Attribution in Public Repos

Owner rule (2026-11-30): every public repo whose script app-debloat produced cites the skill. Each such repo has:

1. A badge in every README, next to the other badges:
   `[![Built with app-debloat](https://img.shields.io/badge/Built%20with-app--debloat-blue?style=flat)](https://github.com/SanJerry007/app-debloat)`
2. A credit section. English README (`## Acknowledgements and Citation`): "The analysis method, the engine and the
   script generator behind `<App>Debloat.ps1` come from [app-debloat](https://github.com/SanJerry007/app-debloat)
   (app-debloat engine X.Y.Z). The generated script embeds the app-debloat engine (MIT) and keeps its notice; this
   repo is MIT as well. To cite this repo, use `CITATION.cff`, which also cites app-debloat." Chinese README
   (`## 致谢与引用`): "`<App>Debloat.ps1` 用到的分析方法、引擎和脚本生成器都来自 app-debloat（app-debloat 引擎
   X.Y.Z）。生成的脚本内嵌 app-debloat 引擎（MIT 许可），保留了它的版权声明；本仓库同样采用 MIT 许可。引用本仓库请用
   `CITATION.cff`，里面也引用了 app-debloat。" A repo with one README carries both sections.
3. `CITATION.cff` for the repo (cff-version 1.2.0, its own title, authors, version, license MIT, repository-code)
   whose `references` holds `type: software`, `title: app-debloat`, `authors: [alias: SanJerry007]`,
   `repository-code: "https://github.com/SanJerry007/app-debloat"` and `version:` the engine version.
4. `LICENSE` stays MIT. The script's first line, written by `New-AppScript`, is
   `# Generated by app-debloat X.Y.Z (https://github.com/SanJerry007/app-debloat), MIT. Do not edit by hand; regenerate from the manifest.`,
   and the inlined engine keeps its copyright line.

X.Y.Z is the engine version (`$script:AdEngineVersion`). `Publish-Update.ps1` adds a missing badge, section,
`CITATION.cff` or `LICENSE`, refreshes the engine version where the text names it, rewrites the app-debloat item
under `references` whole (version, URL, author alias) and points any older app-debloat link at the URL above, so a
release always carries the current attribution; it reports what it filled and never blocks on it. The author is
always the alias SanJerry007: no real name and no other account appears in a public repo.

## One-Click Use for End Users

Each public app repo ships `<App>Debloat.ps1` with `一键去广告.cmd` and `撤销.cmd` next to it (`New-AppScript
-LauncherDir`). A double click elevates once, offers the `Keep*` switches with their Chinese help (Enter or 15
seconds keeps none), stops the app, runs `-Install`, restarts the app, and prints a Chinese summary with how to undo;
`撤销.cmd` runs `-Uninstall` the same way. There is no launcher that spans apps: each repo stands alone.

GitHub renames release assets whose names are not ASCII, so the zip asset (whose entries keep their names) is the
download to point users to; the files in the repo keep their Chinese names.
