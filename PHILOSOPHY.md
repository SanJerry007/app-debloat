# Philosophy

app-debloat optimizes for one thing: an installed desktop app that keeps doing what its owner installed it for and nothing else, and stays that way through the vendor's updates and repairs. It refuses to trade away reversibility, the owner's consent and the vendor's paid boundaries to get there. Its boundary is one third-party app per run; Windows itself, malware and browser ads belong to other tools.

The skill exists because adware-ish desktop apps are built to survive the obvious fixes. Each principle below records the problem it answers, the decision, what it costs and the alternative it rejects. The operative rules are in `skills/app-debloat/SKILL.md`; this file holds the reasons.

## Keep Only the Core

Strip the app down to its core function and undo what it did to the rest of the system. The core is what the owner installed it for: upload and download for a cloud drive, translation for a translator, typing for an input method. Every other feature is blocked by default, and so are the app's own changes to the system: context menus, overlays, This PC entries, file and protocol associations, autostart, tray residency, browser hooks and extensions, Office add-ins, services, tasks, peer-to-peer exposure, toasts. Options are mainly Keep switches, each keeping one feature. The few that remove more (`when`) are blocks that cannot be defaults yet (unverified evidence, a discouraged lever, or a block that touches a core component), and each says why in its help. The core function contract decides what stays, and its probes decide when an unproven block may be a default.

- **Rejected alternative:** a fixed tweak list of the kind Windows-wide tools use (winutil, privacy.sexy). Those lists record original values and undo well, and the engine borrows that, but they cover Windows components only and have no answer for a vendor's own self-repair.

## Find the Real Gate Before Touching Anything

- **Problem and evidence:** Settings pages and registry toggles often only hide an entry point while the component still loads. In the Sogou Pinyin case the switches users can see changed nothing about loading; the real gate was an encrypted global component table read by the IME core.
- **Decision:** Every bloat component needs an anchored gate (file hash plus RVA, an xref list, or a runtime capture) or an anchored "no gate, block externally" before a plan is written. Every finding goes into an evidence ledger first, so the analysis survives a context reset and an offset nobody anchored is caught. Verification checks module lists and processes, not file state.
- **Tradeoffs and limits:** Mapping gates costs analysis time and needs a reverse-engineering backend; offsets are valid for one build only.
- **Rejected alternative:** trusting UI toggles or file state as proof that a component is off.

## Every Way Back Is Part of the Problem

- **Problem and evidence:** Removed components return through updaters, SYSTEM repair services, component managers, remote-config SDKs, Windows Update driver packages and OEM updaters. Community reports for Baidu Netdisk, Quark and Lenovo utilities show deletions undone within days.
- **Decision:** A re-install vector matrix is a required stage; each vector gets a block and a check that proves it is closed. `-Install` re-asserts the blocking actions at logon and every 6 hours. On a new build inside a declared version family it keeps every version-agnostic action running and reports pinned edits whose anchors moved as pending; a build outside every family is refused until the analysis is redone, and its first run writes a `NOTICE` line.
- **Tradeoffs and limits:** Blocking an updater also blocks security fixes from that vendor. A manual reinstall by an administrator still undoes everything until the next automatic run.
- **Rejected alternative:** re-running every action, destructive ones included, on each logon. The watch task re-asserts blocks only.

## Least Invasive Lever, Reversible by Default

- **Problem and evidence:** Debloat tools that delete or ACL-lock broadly break core features and leave incomplete undo; antivirus flags IFEO and hosts edits as hijacks.
- **Decision:** Levers are ordered least-flagged and narrowest first: config gate off, same-named placeholder, deny-write ACL, service or task disable, per-program firewall rule, shell extension block, IFEO; a hosts block is only an owner opt-in. Disable over delete, never `sc delete`. Every action journals its original state on first touch and `-Uninstall` replays the journal. When no block from outside reaches an ad drawn by the same file as core UI, the script may edit the vendor's own files on the owner's machine: CSS, skin XML, HTML, JS, entries inside `.asar` archives, and exact byte patches of binaries, stored integrity hashes included. Each edit is pinned to the analysed original by sha256 and undone byte for byte; edits that only change rendering come before edits that change what the client sends to the vendor. Unlocking paid or VIP features, and editing what the client sends to a payment, license or login endpoint, stay refused.
- **Tradeoffs and limits:** Some vendor files can only come back through a reinstall; the uninstall report names them. A vendor edit pins the script to one build of that file: an update outside a version family stops it with a drift failure until the analysis is redone, and a byte patch leaves the binary with an invalid signature. Some Electron clients check the whole archive in a way no pin map shows (Baidu Netdisk 8.2.1.102 crash-looped its UI on any `core.asar` change), so an archive edit is verified by sampling the UI host repeatedly over a few minutes, and one that fails stays off behind an experimental option.
- **Rejected alternative:** deleting or ACL-locking broadly without a core function contract, and an undo that restores the registry only.

## App-Specific Analysis Is Mandatory

- **Problem and evidence:** No generic list fits: one app keeps settings in shared memory and flushes them over the file, another injects into every process, another bans modified clients.
- **Decision:** A fixed list of app-specific questions (tier, injection, real gate and its protection, settings that fight back, server switches, who writes the install dir, what only looks like bloat, cosmetic switches) must be answered in the ledger, with an anchor or a reasoned "unknown". Category profiles carry the known patterns.
- **Tradeoffs and limits:** Answers rely on the agent's inspection; profiles from community sources are marked unverified until confirmed on the machine.
- **Rejected alternative:** one generic checklist applied to every app.

## Real Data Stays Private, Vendor Secrets Are Derived

- **Problem and evidence:** Real inventories reveal what the owner runs; vendors have issued takedown notices against repositories that published extracted keys.
- **Decision:** Ledgers, snapshots, journals and verification records live in a private companion repo. Public outputs carry no extracted keys, decrypted configs or modified vendor files (patched binaries, edited skins, pages or archives); a public repo ships only the script that makes each edit locally, and anything secret is derived at run time from the user's own install.
- **Tradeoffs and limits:** Runtime derivation adds a scan step and can break when a vendor changes its format; the script then stops with a clear error instead of guessing.
- **Rejected alternative:** shipping a ready-made patched file or a key, which is faster for the user and a takedown for the repo.

## The App's Reach into Other Software Is Part of the App

- **Problem and evidence:** The worst intrusions often sit outside the app's own folders and windows. Read-only sweeps of three real clients found native messaging hosts for two browsers, Office and WPS add-ins shipped unregistered and switched on by an in-app dialog, overlay identifiers named to push other vendors' sync icons out of Explorer's 11 third-party slots, video defaults re-checked on a timer and torrent and magnet ownership re-taken at every launch, a full installer staged in the profile outside the blocked updater, and a BitTorrent engine listening on all interfaces behind vendor inbound allow rules for every network profile. None of it shows in the app's settings page or its process list.
- **Decision:** A cross-app sweep (context menus, overlays, namespace entries, browser hosts and extensions, Office add-ins, defaults, listeners and P2P, staged installers) and a Settings Map of every in-app switch are required pipeline steps. Each category ends with a finding or a `negative` entry naming where it was searched, and the engine has dedicated actions for them (`reg-delete-value`, `browser-ext-block`, inbound firewall rules, `matchDefault` key deletes).
- **Tradeoffs and limits:** Some hijacks have no safe lever: `UserChoice` defaults are hash-protected and are released for the owner to re-pick, encrypted or server-side switches become owner actions, and a browser policy block shows "Managed by your organization", which the plan and the README state next to the Keep switch that avoids it.
- **Rejected alternative:** limiting the analysis to the app's install folders and process list.

## Everything Outside the Core Is Blocked by Default

- **Problem and evidence:** A rule that makes a block a default only on observed or anchored evidence, and turns every block with a side effect into an opt-in, leaves the default run short of what the owner asked for. Overlay squatting, a vendor browser extension, an inbound P2P listener and magnet ownership all stay in place until the owner finds and passes one switch for each, and an `inferred` block whose only gap is "does the app still work without it" waits behind an option that a verification probe could settle.
- **Decision:** The core function contract is the gate. Whatever it does not list is blocked by default, the app's changes to the system included, and the plan lists what is kept and why. Options are mainly Keep switches (manifest `unless`) that keep one feature; the few `when` options that remove more are blocks that cannot be defaults yet, each with its reason. Evidence decides how an action is verified and labeled, not whether a non-core block is a default: an `inferred` or `hypothesis` action is a default once `verifiedBy` names the verification-stage `VER` entries in which the contract probes passed with it applied, after apply and after a reboot, and stays behind `when` until then. A side effect on other software (a "Managed by your organization" banner, magnet links with no handler, seeding to peers stopped) is allowed in a default, and is stated in the plan and the README with its Keep switch. The safety rules do not move: dry run by default, a journal and undo for every change, the least invasive lever, vendor edits only from a pinned original and never published, and the refusals.
- **Tradeoffs and limits:** A default run changes more, so the contract has to be complete: a feature the owner uses but did not name is blocked until they pass its Keep switch. Verification costs time for every unproven block that should be a default. `verifiedBy` holds for the build and the action set it was checked on; a new version or a rebuilt plan reruns the probes.
- **Rejected alternative:** opt-in blocking, where each side-effecting block waits for the owner to discover its switch.

## The Owner's Desktop Is Not the Agent's

- **Problem and evidence:** Toggle tests and UI checks need keystrokes and clicks; a keystroke that lands in the owner's open document or chat is damage no journal can undo.
- **Decision:** Keystrokes go only into a window the agent created, with the foreground checked before every batch and the committed text read back. The owner's windows are never restored, activated or clicked. Elevation is asked once, with the owner present, and a declined prompt is never worked around.
- **Tradeoffs and limits:** Some checks wait for the owner, and a run without elevation stops after the dry run with the exact elevated commands written down.
- **Rejected alternative:** driving the owner's live session to save time.
