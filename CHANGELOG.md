# Changelog

All notable changes to this project are documented here (Keep a Changelog style).

## [1.4.0] - 2026-12-04

### Changed

- The private companion follows one tree, `layout.json`, with a description on every node; it replaces `storage.contract.json`. One app is one folder under `data/apps/<id>/`: ledger, analysis, plan, manifest, hooks and verification record at its top, the current build in `build/`, earlier builds in `releases/`, round reports and sweep tables in `reports/`, tool output in `snapshots/`, `triage/` and `screens/`, cited transcripts in `scratch/`. Work over several apps goes to `batches/`, design research to `research/`, evaluation to `eval/`; vendor working folders go to the machine-local `work`.
- SKILL.md and the reference files ask for paths by address (`python -m fleet_guards.layout_cli path <repo> apps app=<id> --write`, `$App` and `$Work` in commands) instead of `<private dir>` placeholders. The companion root override is `APP_DEBLOAT_CONFIG`; `APP_DEBLOAT_DATA_DIR` is retired.
- New `DATA.md` and `DATA_CN.md` describe what the skill keeps, with the generated tree.

### Added

- `skills/app-debloat/config/migrations.json` with transition 0 to 1 (`m0001_layout.py`): moves an existing companion into the tree by rule, rewrites ledger `path` and `snapshot` anchors that name a moved file, and refuses any file no rule covers. Dry run by default; `--apply` stages with git and never commits.

## [1.3.3] - 2026-12-02

### Changed

- README.md and README_CN.md are a language pair again: `creator_language` (zh-CN) is recorded in `.skill-profile.json`, both files carry a generated language switcher, and the install command and documentation list are rendered for each language.
- README_CN.md is now a full Chinese README (usage, limitations, repos built with app-debloat), not a short card.

## [1.3.2] - 2026-12-02

### Changed

- The selection record is now `.skill-profile.json` (was `profile.json`). It records that the skill has no settings file and why, and adds Platform and PowerShell badges.
- README and README_CN carry a generated badge row (version, license, platform) and a short Configuration section.
- `reference/re-backends.md` lists every environment variable the skill reads, who writes it and what happens when it is unset, now including `APP_DEBLOAT_PYTHON` and `APP_DEBLOAT_NO_NUMPY`.

## [1.3.1] - 2026-12-02

### Changed

- The skill's design principles are back in `PHILOSOPHY.md` at the repository root, each with its reason, its cost and the alternative it rejects; SKILL.md points to it for the plan.
- README links a new `docs/architecture.md` (components, what the analysis looks for, defaults and their side effects), a Chinese card `README_CN.md` and `ROADMAP.md` with the open work.

## [1.3.0] - 2026-12-01

### Added

- Engine 1.9.0: `file-stub` takes `stub: noop-exe` for `.exe` targets the vendor may start through ShellExecute, where a folder placeholder would open in Explorer. The stub is a windowless program whose `Main` returns 0, compiled on the machine with `Add-Type` (no binary ships), kept as `noop-stub.exe` in the state folder so its sha256 stays stable, journaled and restored from the backup on undo. A dry run compiles to a temp folder only, and building it under PowerShell 7 is refused. `levers.md` says when to use it and why the name stays out of `ifeo-block`.
- Examples: contoso-pinyin stubs `ContosoBizLauncher.exe` with `noop-exe` and drops it from its IFEO list.

### Changed

- The design principles moved to `reference/principles.md`, loaded when writing the plan.

## [1.2.0] - 2026-11-30
### Added
- Version families (engine 1.8.0): `version.supported.families` takes dotted prefixes (`"12.4.*"`) or `{min, max}`. On a new build inside a family every version-agnostic action runs; build-pinned actions (vendor edits that do not fit, stubs over an unpinned build, hooks unless `versionAgnostic: true`, any action with `buildPinned: true`) print `PEND` and one `new version X: N pinned edit(s) pending adaptation` line, and `-Install` still registers the watch task. Versions outside every family are refused as before.
- Anchor re-pinning: a vendor edit whose file holds an unpinned sha256 tries the same anchors on it; with every match count exact and the post-checks passed (asar read-back, well-formed XML, `node --check` when node is on PATH, said so when skipped) the new sha256 goes into `learned-pins.json` in the state folder with a `note` journal line, and the plan says "re-pinned for new build". A `byte-patch` re-pins only with `allowRepin: true`. On a tested version a failed re-pin stays a drift FAIL.
- New-version notice: the first `-Auto` run on a version outside the tested set writes one `NOTICE` line to `history.log` (remembered in `notified.txt`) and runs the owner's own `notify.cmd` from the state folder once, if present; nothing is shipped for it. `-Auto` history lines end with `PENDING: <ids>`.
- One-click launchers: `New-AppScript -LauncherDir` writes `一键去广告.cmd` and `撤销.cmd` (UTF-8 with `chcp 65001`, from `templates/launcher-*.cmd`) next to the script. They run `-Install -Interactive` or `-Uninstall -Interactive`, asking for admin rights once by elevating `powershell.exe` directly (never the `.cmd`, which `cmd /C` would split at an `&` in the folder name): a keep menu of the `Keep*` options with their new `helpZh` text (Enter or 15 seconds keeps none), the app stopped first and restarted unelevated afterwards, and a short Chinese summary. Nothing is downloaded.
- `scripts/Update-AppVersion.ps1` (read-only): plans every action on the installed build, re-tests every vendor-edit anchor and diffs two inventory snapshots, then reports No Change Needed, Anchors Failing and New Components or Autostarts (exit 0, 1, 2). It reads the journal, so a file still carrying this tool's own edit counts as applied, not as drift.
- `scripts/smoke_test.ps1`: launches the app from a private working folder, samples its UI host every 5 seconds for 2 minutes, flags a crash or crash loop, takes screenshots, prints PASS or FAIL.
- `scripts/Publish-Update.ps1` (local only): rebuilds script and launchers, scans with caller-supplied PII patterns, bumps the patch version in CHANGELOG and README badges, commits, pushes and creates a GitHub release with the script, launchers and a zip; dry run by default, asserts the `gh` account, refuses a repo with changes already staged and commits only the files it wrote.
- `reference/maintenance.md` and a Maintenance section in SKILL.md: detect, check, adapt only the delta, smoke test, publish.
- Examples: both manifests declare a family, every option has `helpZh`, contoso-pinyin's component hook is `versionAgnostic` and ships the two launchers.
- Attribution (owner rule 2026-11-30): every public repo whose script app-debloat produced cites the skill. `New-AppScript` writes the first line of every built script, `# Generated by app-debloat <engine version> (https://github.com/SanJerry007/app-debloat), MIT. Do not edit by hand; regenerate from the manifest.`, and the engine carries its MIT copyright line into the script. `Publish-Update.ps1` fills what a repo lacks instead of refusing: a "Built with app-debloat" badge in each README, a "致谢与引用" / "Acknowledgements and Citation" section naming the engine version, a `CITATION.cff` citing app-debloat under `references` (its version and the engine version refreshed on later releases) and an MIT `LICENSE`. The rule and its template text are in SKILL.md (Deliverables), `reference/maintenance.md` (Attribution in Public Repos) and `reference/pipeline-apply.md` (P5 step 6, P7 step 4).
- `CITATION.cff` for the skill and a How to Cite section in both READMEs.
- Examples regenerated with the attribution header.

### Changed
- Home: the skill now lives at https://github.com/SanJerry007/app-debloat under the author alias SanJerry007 (plugin.json, `CITATION.cff`, `LICENSE`, the engine notice, the script header and every link), and the private companion is `app-debloat-config` under the same account.
- Engine 1.8.1: the script header reads `# Generated by app-debloat <engine version> (https://github.com/SanJerry007/app-debloat), MIT. Do not edit by hand; regenerate from the manifest.` `Publish-Update.ps1` rewrites the app-debloat item under `references` whole (version, URL, alias) and points older app-debloat links at the current URL.
- READMEs rewritten short: tagline, five bullets, Quick Start, one Defaults and Keep Switches table, the repos built with it, limitations, citation. The pipeline, detection, levers, engine actions, safety model, updates and real-world details moved to `docs/how-it-works.md` and `docs/how-it-works_CN.md`.
- Engine internals: the run context and root resolution are `New-AdContext` and `Resolve-AdContext`, shared by `Invoke-AppDebloat`, `-Interactive` and `Update-AppVersion.ps1`. `Interactive` is a reserved option name.
- `.gitattributes` keeps `.cmd` files CRLF.
- Engine: a vendor edit marked `buildPinned` is judged per file on a new build of a family (it runs while its file holds a pinned sha256 and PENDs otherwise) instead of being skipped as a whole, and `Test-AdVeditRepin` refuses it first (`buildPinned: never re-pinned (it runs only on a pinned sha256)`), on a tested version too. This was already in a built per-app script and is now in the shared engine, so a rebuild keeps it.

## [1.1.0] - 2026-11-30
### Added
- Vendor edits (owner decision 2026-11-26): to remove ads and non-core features the built script may edit vendor UI resources and binaries on the owner's machine at run time. Engine 1.7.0 adds `file-text-append` (a block between AppDebloat marker comments, css, js or html style), `xml-attr-set` (a text-level edit of the start tags matched by attribute value, exact count), `file-text-replace` (literal or regex, exact count), `asar-edit` (entries inside an `.asar`: new entry bytes appended, only their offset, size and per-file integrity rewritten, every other entry and the unpacked folder kept byte for byte; the plan prints the header sha256 before and after for an exe that pins it) and `byte-patch` (exact hex pattern of equal length, exact count of every occurrence, overlapping occurrences refused; the plan says when a PE file's signature becomes invalid). A shared guard pins each edit to the analysed original by `expectSha256`: the plan edits only that original or the tool's own write over it (several actions chain on one file; targets are normalized, so two spellings of one path share the chain) and FAILs with `drift` otherwise; an edit the manifest changed under the same id is made again from the bytes under its old write while it is the newest edit of the file, and FAILs (uninstall, then apply) when another edit sits on it; the bytes before each edit are kept as `backup\vedit-<sha16>.bin`, writes go through a temp file and `Replace` keeping encoding, BOM and newlines, `onlyWhenNotRunning` defers them, and `-Uninstall` restores the bytes newest edit first while the file is exactly what the tool wrote (CONFLICT otherwise), byte for byte. `reapply` edits a vendor-restored original again.
- `file-stub`: replaces a file with fixed inert content (`empty-html`, `empty-png`, `empty`), read-only, for pages and images a Chromium window loads; takes over a folder placeholder the tool journaled at the same path; optional `expectSha256`.
- `scripts/ui_pin_map.py` (read-only): lists the files of a web UI tree or `.asar` that an SRI attribute, a runtime chunk hash map, asar header integrity, a native hash list or an exe pins, each asar's header sha256, and the Electron fuses of the exes next to it.
- `strscan.py --kw`: custom-keyword mode (only your own keywords when no `--set` is given); every non-ASCII custom keyword is also searched in its escaped JavaScript form, reported as encoding `uescape`.
- Examples: synthetic uses of every new type (`skin-vip`, `popup-patch` behind `-PatchPopupDll` and `promo-page` in contoso-pinyin; `asar-ui`, `web-css`, `web-cfg` and `banner-image` in fabrikam-drive, whose `app.asar` moved from `core.files` to `core.preserve`); the fake trees hold the files they pin.

### Changed
- `hosts-block` writes one marked block per action (`0.0.0.0` and `::` for each name) through a temp file, leaves names the owner already maps, replaces its own block in place when the list changes, replaces the lines engine 1.6 wrote for its names (found in the file, not in the journal, which held only the last 1.6 run), removes exactly that block and the newline it added on undo (after a write that failed past its journal line, the block between the same markers while it holds only the tool's own lines) together with every line engine 1.6 wrote for the app, clears the DNS client cache after apply and undo, prints that it reaches only apps that resolve through Windows, and refuses wildcards, IP addresses and shared domains (Microsoft, Windows Update, Google, Apple, Cloudflare, Akamai, certificate status hosts, CDN suffixes; a brand word only as the start of the registrable domain, so vendor names such as `applet.vendor.example.com` pass) when the script is built. The example names are `example.com` style.
- Journal: a later line for a key also updates its `prim`, action and description (the first original still wins), and `-Uninstall` retries an undo that waits for a newer edit of the same file in a later pass.
- Docs: the "no binary patching" rule is replaced by the owner's rule across SKILL.md (When to Use and Stop, Hard Rules), PHILOSOPHY (P3, P5, P7), safety.md, levers.md (lever 12 Vendor Edits with when-safe, undo and update behaviour per type, and an edit of what the client sends limited to ad-request or telemetry parameters, never a payment, cashier, license or login field; stub files for pages under lever 2; DNS path and proxy notes under lever 9; new Choosing Quickly rows), manifest.md (type rows, Vendor Edits section, journal keys), pipeline P2 step 7, pipeline-apply P4, the electron-cef, generic and ime profiles, the template help and both READMEs. Cracking, VIP or license bypass and publishing modified vendor files or extracted keys stay refused.
- Design rule "keep only the core" across PHILOSOPHY (Keep Only the Core, P7), SKILL.md, the plan template, pipeline P0, P4 and P6, the ledger, manifest, safety and levers references and the profiles: everything outside the core function contract is blocked by default, the app's changes to the system included (context menus, overlays, This PC entries, file and protocol associations, autostart, tray residency, browser and Office hooks, services, tasks, P2P exposure, toasts). The plan lists what is kept and why; options are mainly Keep switches named in `unless`, and the few `when` options that remove more (unverified evidence, a discouraged lever, a block that touches a core component, a policy key other software also reads) say why they are not defaults; side effects on other software (the browser policy banner, magnet links without a handler, seeding stopped) are allowed in defaults and stated in the plan and README with their Keep switch. Evidence decides how an action is verified and labeled. The safety rules (dry run by default, journal and undo, least invasive lever, refusals) are unchanged.
- Engine: actions accept `verifiedBy`, a non-empty list of `L-VER-NNN` ledger ids of P6 checks in which the core contract held with the action applied, after apply and after the reboot. An `inferred` or `hypothesis` action that has it may omit `when` and is a default; without it the action still needs `when`. Plan lines read `evidence inferred, verified by L-VER-012, L-VER-013`, and Options Not Selected and the generated option help list each Keep switch as "keeps what these default blocks remove: ...". The template help describes Keep switches.
- Examples: fabrikam-drive's overlay removal, browser extension block and inbound P2P block are defaults with `KeepOverlays`, `KeepBrowserExtension` and `KeepP2PSeeding`, its crash-report firewall rule is an `inferred` default whose `verifiedBy` cites an after-apply and an after-reboot entry, and its AI settings switch is a separate `ai-switch` action, so `-KeepAi` keeps it with the plugin; contoso-pinyin's sync block is a default with `KeepSync`.
- Docs for 1.1.0: both READMEs list, per real-world app, what its script removes by default and what it does not reach yet (live runs with engine 1.7.0); `hosts-block` is described as an owner opt-in, never a default. levers.md (lever 12) and the netdisk profile record that some Electron clients check the whole `.asar` archive: on Baidu Netdisk 8.2.1.102 any `core.asar` change, one entry included, made the UI host crash-loop after login, so that edit ships off behind `-PatchCoreAsar`, and P6 samples the UI host repeatedly over a few minutes after an archive edit instead of looking once. The netdisk profile records Quark's read-only placeholder file at `{userData}\updates`, which stopped the silent installer downloads.
- References: a `VER` entry's `actions` lists manifest action ids, and each plan row names its manifest id beside `A-NN`; the levers summary table lists `browser-ext-block` as a default with `KeepBrowserExtension`; the Sogou case says which of its switches the current rule turns into Keep switches.

## [1.0.0] - 2026-11-25
### Changed
- First stable release: the P0 to P7 pipeline, the evidence ledger, seven category profiles plus a generic picker, the read-only analysis tools and the manifest engine with 18 action types, exercised in live apply, verify and watch-task runs on Youdao Translate 11.3.24.0, Quark 7.4.9.1045 and Baidu Netdisk 8.2.1.102.
- `shot_windows.ps1` recognizes Chromium's restore-pages bubble by shape as well as by title (English and Chinese), so a fork's untitled bubble is tagged. The shape route (a small untitled `Chrome_WidgetWin_*` window beside a main window of the same process, sized at 96 DPI) runs only with `-AfterForcedStop`, and its matches are reported as possible bubbles and counted apart from title matches, because a small untitled popup has the same shape; the index records `bubble_match`, `owner` and `monitor_dpi`.
- `launch_monitor.ps1 -Launch` starts the exe in `launch-cwd\` next to `-Out`, and the pipeline and safety rules require a private working directory for every manual start of a vendor exe (`Start-Process -WorkingDirectory`, updater triggers, `frida -f`), so vendor debug logs never land in the agent's current directory. The monitor lists the files the app wrote to `launch-cwd\` in a `note` line before `end`, to be summarized in the ledger and deleted before the companion is committed.
- README and README_CN rewritten: what the skill detects (cross-app hijacks included), the levers and engine action types, the safety model and the public Sogou Pinyin case built with it; PHILOSOPHY gains the cross-app reach principle; ROADMAP describes the current scope.
- Reference consistency: overlay slots stated as 11 of Explorer's 15 everywhere, the IFEO target is the engine's nonexistent path (no stub option), built script named `<App>Debloat.ps1` throughout; headings, bold lead-ins and table headers in Title Case.

## [0.1.7] - 2026-11-24
### Changed
- Hijack coverage from three real sweeps: inventory sections browser (native messaging hosts, extensions, policies), office_addins, dormant_payloads, shell_namespace, overlay rank and pushed-out overlays, default_apps, shell_new, consent_store, settings (redacted), devtools, upnp, listen scope, staged installers, Uninstall-name matching; engine types reg-delete-value and browser-ext-block, reg-delete-key matchDefault, reg-set Binary; launch_monitor -Sample/-Attach; strscan.py keyword scanner; pipeline steps for cross-app integration, network exposure and P2P, in-app setting discovery; Settings Map.

## [0.1.6] - 2026-11-23
### Changed
- Durability round on the three live apps: deleted placeholders are re-created from the journal (incl. under the tool's own deny ACE), history lines report held counts, vendor-restored binaries with a new hash are kept as backups, token/cookie redaction in captured command lines, launch_monitor refuses an elevated -Launch, new_files_since.py for staged downloads outside the roots, P7 revert tests, ledger.jsonl as the single store from P0.

## [0.1.5] - 2026-11-23
### Changed
- Round-3 live feedback: non-elevated task searches say SYSTEM tasks are invisible and show the last elevated enumeration (elevated_readonly -Key); per-target knownFailure (registry hive spellings normalized, regdel covered); dry run counts changes known to fail; compact history.log line; sc.exe denials no longer appear as TerminatingError; shot_windows lists minimized windows and never restores them; weaker P6 pass; JSON files written with ConvertTo-Json -Compress or json.dumps, never heredocs.

## [0.1.4] - 2026-11-21
### Changed
- Improvements from the first live apply/verify/install runs: recursive taskPath matching with visible search counts, knownFailure, access-denied diagnostics, -Install registers only after a clean apply, quiet existence lookups, module-check exemptions for isolated security and VM processes plus -IgnoreUninspectable/checkLoadedExempt, unused-option warnings; snapshot_diff case-insensitive paths and --journal/--expect-removed; list_modules.ps1; prior task state in elevated_readonly; docs on security-suite vetoes and no third-party database copies.

## [0.1.3] - 2026-11-21
### Changed
- Improvements from the first live runs: Toolhelp32 module check by full path (32-bit included), ini-set and json-set actions, core.preserve, Options Not Selected in dry runs, root provenance and identity in the header; inventory fixes (autorunsc lookup, -AppFile, runtime-name exclusion, per-root caps, DNS cache, pending updates); snapshot_diff --out/--summary; new shot_windows, launch_monitor, stop_app, elevated_readonly and frida file/stack tracers; pipeline steps for half-applied updates, first-launch self-update and UAC handling; chromium-fork profile and Baidu 8.x notes.

## [0.1.2] - 2026-11-21
### Changed
- Reject malformed version.sources at build time and warn when no version resolves; pe_triage works under python -I by adding the user site-packages.

## [0.1.1] - 2026-11-20
### Changed
- Engine safety fixes from the first G1 review: exclusive modes, version refusal in Auto, real-path checks, evidence-gated actions, conflict-aware undo, failure-preserving uninstall; plan template; numpy dependency and pure-Python fallback in pe_triage.

## [0.1.0] - 2026-11-19
### Added
- Skill entry with the P0 to P7 pipeline and the mandatory app-specific checkpoints.
- Reference docs: pipeline, levers, safety, ledger format, manifest format, RE backends, a Sogou Pinyin worked case and seven category profiles.
- Read-only analysis scripts (`inventory.ps1`, `pe_triage.py`, `snapshot_diff.py`, `frida/trace_launch.js`).
- `DebloatEngine.ps1` with `New-AppScript` and the single-file per-app template.
- `setup_re_backend.ps1` doctor and user-scope installer.
- Synthetic examples generated by `tools/make_fixtures.py`.
