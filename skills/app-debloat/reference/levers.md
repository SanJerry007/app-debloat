# Neutralization Levers

Pick the least-flagged lever that actually closes the path. Levers 1 to 9 are ordered least likely to be flagged by antivirus first; 10 and 11 (registry entries, browser policy) are low-risk levers that the Hijack Recipes below lean on; 12 (vendor edits) changes the vendor's own files and comes after the levers that block from outside. Every lever is journaled with its original state on first touch, and every lever has an undo.

Columns used in each entry: Stops, Survives upgrade, AV risk, Reversible, Pitfalls.

## 1. Config Gate Off

Turn the component off where the app itself decides to load it (component table, feature flag, ini, registry value).

- Stops: the load or spawn at its source, including paths you have not mapped yet.
- Survives upgrade: no. Installers and component managers rewrite config. Must be re-asserted by the `-Install` task.
- AV risk: none.
- Reversible: yes, restore the original value.
- Pitfalls:
  - Settings UI switches are often cosmetic: they hide the entry point while the component still loads. Verify with the module list.
  - Missing values may default to "on": write the off value, do not delete it.
  - Encrypted or checksummed config: rewrite only with material derived at run time from the user's own install; never ship keys or decrypted config.
  - Shared-memory settings are flushed back over the file by any process holding them. Edit the file in a preboot SYSTEM task that runs before logon and deletes itself.
  - Some apps strip the read-only attribute before writing, so read-only alone protects nothing.
  - A "force enable" field may override the plain enable field; clear both.
  - Plain INI and JSON settings files (`Preferences`, `Local State`, vendor ini) use the engine's `ini-set` and `json-set` action types with `onlyWhenNotRunning`, not a hand-written hook; list the file in `core.preserve`. Chromium Secure Preferences carry MACs: a value covered by a MAC is reset or flagged when edited, so prefer `Local State` or an unprotected key.
  - Autostart through a Run value: switch it off the way Task Manager does, with `reg-set` kind `Binary` in the StartupApproved key of the Run value's hive (`manifest.md`, Registry Values and Browser Policy): HKCU `...\Explorer\StartupApproved\Run` for an HKCU Run value, HKLM `...\Explorer\StartupApproved\Run` for a 64-bit HKLM Run value, HKLM `...\Explorer\StartupApproved\Run32` for a `WOW6432Node` Run value. A flag written to the wrong key reads `03` and changes nothing. A vendor that rewrites only its Run value at every start does not undo it; check after a sign-in that the app does not autostart.
  - Environment-variable switches (`<VENDOR>_DISABLE_*` names found by `strscan.py --set env`): `reg-set` on `HKCU\Environment`, read by processes started after the next logon. Probe each one first, and never set one that turns off a signature or integrity check.
  - Settings that only the owner can flip (encrypted, server-side) have no lever: they go into the Settings Map (`ledger.md`) as owner actions.

## 2. Same-Named Placeholder

Delete `x.exe` (or a DLL) and create an empty directory named `x.exe` at the same path. For a component directory, the inverse: delete the directory and create a read-only empty file with its name.

- Stops: process creation and library load from that path; updaters and repairers cannot write the file back because the name is taken.
- Survives upgrade: only for that path. A new version directory brings a fresh copy. Pair with IFEO (lever 6) for executables, and re-assert from the task.
- AV risk: very low.
- Reversible: delete the placeholder, reinstall over the top.
- Pitfalls:
  - Only for files with no static or delay import from any kept binary. For a DLL, confirm it is loaded dynamically (`LoadLibrary` with a checked result) using imports, delay imports and an xref to the failure branch, then confirm at runtime (thread count or module list drops, host keeps running).
  - Stop the owning process by PID first; a loaded DLL cannot be removed.
  - The parent must not be writable to the updater in a way that lets it remove the placeholder; if it is, add lever 3.
  - A page or image that a Chromium window loads (a `file://` URL, an ad window's html, a banner png): use `file-stub` (`empty-html`, `empty-png` or `empty`), a read-only file with inert content, not a folder; a folder in its place shows up as an "Index of" listing. `file-stub` takes over a folder placeholder the tool placed at the same path, keeping its backup, and like a placeholder it keeps a vendor-restored build as `backup\<key16>.<sha8>.bin` before stubbing it again.
  - An exe the vendor may start through the shell (ShellExecute, a `.url` or shortcut, a protocol handler): a folder placeholder named like an exe makes `CreateProcess` fail, but ShellExecute opens the folder in an Explorer window, which looks to the owner like a random popup. Use `file-stub` with `stub: noop-exe`: a Windows program whose `Main` returns 0, with no window and no network, compiled on the owner's machine with `Add-Type` (no binary ships), kept as `noop-stub.exe` in the state folder so its sha256 stays stable, journaled and restored on undo like any stub. Keep that name out of `ifeo-block`: the IFEO `Debugger` is a path that never exists, so the shell launch fails instead and the caller may show an error box. When unsure how the vendor starts an exe, prefer `noop-exe` for every exe placeholder; folders stay right for DLLs, which are only loaded.

## 3. File or Directory ACL Deny

Add a deny ACE for the identity that rewrites the target. `rights: write` (default) denies WriteData, AppendData, WriteEA and WriteAttributes. `rights: write+protect` also denies Delete, DeleteSubdirectoriesAndFiles, ChangePermissions and TakeOwnership, and only on an Administrators-owned target.

- Stops: writes by that identity.
- Survives upgrade: yes for that path, unless the writer runs as SYSTEM or TrustedInstaller and resets the ACL.
- AV risk: low.
- Reversible: `-Uninstall` removes exactly the rights the tool journaled. Do not use `icacls /remove:d`, which drops every deny entry of the SID. Record the full original SDDL first.
- Trade-off: the user can no longer delete or clean that folder; the engine lifts its own entry (journaled as a note) when it must re-create a placeholder inside it.
- Pitfalls:
  - A deny on the file does not stop rename-and-replace: anyone with `FILE_DELETE_CHILD` on the parent directory can delete or rename the file regardless. Deny on the parent, or use a placeholder.
  - A deny for the user does nothing against a SYSTEM service writer. Disable the service (lever 4).
  - Deny ACEs on shared locations can break unrelated software. Keep them on app-owned paths only.

## 4. Service Disable

Set the vendor service start type to Disabled and clear its recovery actions if they restart it.

- Stops: SYSTEM-level silent writes, repair and re-install through that service.
- Survives upgrade: no. Installers reset start type. Re-assert.
- AV risk: low.
- Reversible: restore the recorded start type and recovery actions.
- Pitfalls:
  - Never `sc delete` a vendor service. Disable it.
  - Driver-protected services may refuse reconfiguration; do not fight the driver, mark the app `out-of-process only` for that path.
  - Some services are core (hotkeys, EC, fan, display, input). Check the contract first.
  - Manual is not off. A service set to Manual (demand start) still runs whenever the app, its tasks or a COM activation start it; a snapshot showing `Manual, Stopped` proves nothing. Check updater logs or a Procmon capture of a launch, and use Disabled when the service must not run.
  - COM wakes services too. A COM server registered with an AppID `LocalService` value (often an updater's elevation or "on demand" class) starts that service whenever any process activates the class, and `sc qtriggerinfo` lists start triggers (network, device, ETW). Record which wake each service has; Disabled stops all of them, a firewall rule stops only the traffic.
  - A security suite may veto the change for one service: `ChangeServiceConfig` returns access denied although the service DACL and protection level (`sc qprotection`) allow it. Do not work around it. Record the evidence (error, `sc sdshow`, protection level, `fltmc` minifilters, installed AV), mark the action `knownFailure {reason, ref}` in the manifest so each run logs a WARN with the reason instead of a failure, and fall back to lever 5 for its wake tasks and lever 6 for its exe.
  - Look for System event 7006 within a few seconds of each denied change ("The ScRegSetValueExW call failed for Start with the following error: Access is denied."). It confirms the veto is at the registry level, on the service's `Start` value (a registry filter, typically a security suite), not in the service's permissions. It names no service, so match it by timestamp to the denied `sc.exe config`, and add it as an anchor on the knownFailure's ledger entry (`pipeline-field-notes.md`, P5 Build: Known Failures).
  - Check `sc qfailure` (elevated) for recovery actions that restart it.

## 5. Scheduled Task Disable

Disable (do not delete) vendor tasks that run updaters, telemetry or promotions.

- Stops: timer and logon triggers.
- Survives upgrade: no. Re-assert.
- AV risk: low.
- Reversible: re-enable.
- Pitfalls:
  - Tasks are often recreated under a new name by the updater; match by action path pattern and re-scan each run.
  - Vendor tasks often sit in subfolders (for example `\<Vendor>UpdaterSystem\<Vendor>Updater\`), not in the root. A name pattern alone searches only the root folder; give the action a `taskPath` (folder, matched recursively) plus the name pattern. The dry run prints the searched path and the match count, so "0 matches" is visible as a miss, not a plain SKIP.

## 6. Firewall Rule per Program

Block rule for a specific executable path: outbound by default, `direction: Inbound` for a listener.

- Stops: network traffic from that process (outbound), or connections from other machines to its listeners (inbound).
- Survives upgrade: no when the path includes a version directory. Regenerate rules each run for the current path.
- AV risk: low.
- Reversible: remove rules by the script's own display-name prefix.
- Pitfalls:
  - No wildcard paths. One rule per resolved executable.
  - A block rule beats the vendor's allow rules for the same traffic, so the vendor's rules can stay. Loopback is never filtered: a block does not touch a local hand-off listener on 127.0.0.1, and does not protect one either.
  - Fallback when a service change is denied (security-suite veto, driver protection): an outbound rule for the service exe and for each exe it launches stops its downloads while the service still runs. Pair it with task disable for its wake tasks, and say in `plan.md` that the service itself still starts.
  - Traffic from a DLL belongs to the host process. You cannot block an in-process SDK or an IME DLL loaded into a browser without blocking the browser.
  - Blocking a helper that also downloads what a core function needs (the dictionaries typing uses) breaks that function: leave it, or make the block a `when` option that says what breaks. Content outside the contract (skins, themes) is no reason to keep the helper.

## 7. Shell Extension Block

Add the extension CLSID under `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Shell Extensions\Blocked`, and unregister it.

- Stops: Explorer loading the extension, even if the app re-registers it.
- Survives upgrade: yes, CLSIDs are usually stable. Verify the CLSID after an upgrade.
- AV risk: low.
- Reversible: delete the value.
- Pitfalls:
  - Check both registry views (64-bit and WOW6432Node) and HKCU against HKLM.
  - Some referencing keys are owned by TrustedInstaller and cannot be removed without taking ownership; do not take ownership of system keys. A dangling reference to a deleted and blocked CLSID is harmless.
  - Restarting Explorer to unload the extension: restart it in a `finally` block.
  - Vendors that offer their own toggle may disable a handler by appending `-` to the CLSID in the handler key. Match handlers with that suffix too, and check which view wins in the merged HKCR (an HKCU value overrides HKLM for that user).
  - Icon overlays: Blocked alone is not proven to give the slot back. Delete the identifier keys too (Overlay Removal below).

## 8. IFEO by Image Name

`HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\<name.exe>` with `Debugger` set.

- Stops: any process creation with that file name, from any path, by any launcher (CreateProcess, ShellExecute, COM). Survives new version directories.
- Survives upgrade: yes.
- AV risk: medium. Defender (`Behavior:Win32/ifeoDebugger`) and some third-party AV flag or silently delete IFEO debuggers.
- Reversible: delete the key the script created.
- Pitfalls:
  - Only vendor-specific names. Never generic names (`crashrpt.exe`, `update.exe`, `pdfsdk.exe`) or any system, security or accessibility binary.
  - If a `Debugger` value already exists, leave it and warn.
  - Target: `ifeo-block` points `Debugger` at a path that never exists, so creation fails cleanly (as in the Sogou case). The engine has no signed-stub target; when an AV product treats the missing target as suspicious and removes the key, record that and use another lever for that name.
  - Does not stop `LoadLibrary`. DLLs still need placeholders.
  - Re-read after a delay and after reboot to catch silent AV removal.

## 9. Hosts or DNS Block

- Stops: name resolution of vendor-specific hosts, including from in-process SDKs.
- Survives upgrade: yes.
- AV risk: high for Microsoft domains (`HostsFileHijack`), medium otherwise.
- Reversible: `-Uninstall` removes exactly the block it wrote, and the newline it added before it; when that write failed after its journal line, it removes the block the file holds between the same markers (while it holds only the tool's own lines), and every line an engine before 1.7 wrote for the app.
- What the engine writes: one block per action between `# AppDebloat:<app>:<action> begin` and `end`, with `0.0.0.0 <name>` and `:: <name>` for each name; a name the owner already maps outside the tool's lines is left to the owner (WARN). It refuses wildcards, IP addresses and shared domains (Microsoft, Windows Update, Google, Apple, Cloudflare, Akamai, certificate status hosts and CDN suffixes; a brand word counts only as the start of the registrable domain, so `applet.vendor.example.com` passes) and clears the DNS client cache after apply and undo. Always a `when` option with `acknowledgeFlagging`.
- Pitfalls:
  - Discouraged for shared vendor domains (one company's CDN or remote config shared by several of its apps). Prefer a router, DNS filter or proxy the owner already runs.
  - It only reaches apps that resolve names through Windows. Check the DNS path before proposing it: `strscan.py --kw` for DNS-over-HTTPS and vendor resolvers (`dns-query`, `httpdns`, `dns.google`, `dns.alidns.com`, `8.8.8.8`, `223.5.5.5`), live connections to resolver addresses, and `Get-DnsClientCache` after use. An app with its own resolver ignores hosts; there, only a per-program firewall rule fits.
  - A system proxy resolves names itself: while one is on, the app's traffic bypasses hosts. The owner then adds the same names as reject rules in the proxy client, outside the script.

## 10. Registry Entry Removal

`reg-delete-key` for a key the vendor owns (with `match` on subkey names, or `matchDefault` on each subkey's default value), `reg-delete-value` for one vendor value inside a key other apps share (a `Run` value, a ProgID under `OpenWithProgids`, a `Capabilities\FileAssociations` entry). Fields and examples: `manifest.md`, Registry Values and Browser Policy.

- Stops: the registration itself: a menu entry, an overlay, a native host, an association claim, an autostart.
- Survives upgrade: no. Installers and many apps write their keys back at every start. Set `reapply`.
- AV risk: low.
- Reversible: the key is exported (`reg import` on undo); a value is re-created with its first original kind and data while it is absent.
- Pitfalls:
  - Deleting a whole shared key (`OpenWithProgids`, `Run`) takes other apps' entries with it. Delete the value.
  - Generic names (overlay identifiers like `   .SyncExt0`, host names) are fragile matches; `matchDefault` matches what the entry points at (a CLSID, a manifest path).
  - Under a Run key the engine deletes only a value that starts a program under the install root or an `allowedRoots` entry.
  - 32-bit registrations live under WOW6432Node: write one action with `view: 32` next to the 64-bit one.
  - A key the app rewrites at every launch is back between two watch runs. Neutralize what it points at instead (Native Messaging Host below) and keep the delete as the visible part.

## 11. Browser Extension Policy Block

`browser-ext-block`: the extension id goes into Chrome's and Edge's `ExtensionInstallBlocklist` list in force: HKLM, or HKCU of the account running `-Apply` when only HKCU has entries, under the lowest free value number (`manifest.md`, Registry Values and Browser Policy).

- Stops: installing or enabling that extension in every profile of those browsers, whichever way the vendor installs it (Web Store, `Extensions\<id>` registry keys, a profile entry written from outside). `removeExternal` also deletes the vendor's `Extensions\<id>` keys.
- Survives upgrade: yes; the vendor does not own the policy key. Set `reapply` all the same.
- AV risk: low.
- Reversible: only the value the tool wrote is removed, while it still holds the id; keys it created go while empty.
- Pitfalls:
  - While any policy value exists, the browsers show "Managed by your organization". Some owners read that as malware. The block is still a default (the extension is the vendor's hook into other software): state the banner in the plan and the README, and give it a Keep switch (`KeepBrowserExtension`) whose help says the switch avoids the banner.
  - Machine-wide only when the list in force is HKLM: then every Windows user of that browser gets the block. Written to HKCU, it covers only the account that ran `-Apply`; the plan says which list it uses.
  - Other Chromium browsers (Brave, Vivaldi, a vendor's own Chromium fork) read their own policy paths and are not covered.

## 12. Vendor Edits

Edit the vendor's own files on the owner's machine, at run time, when no switch, placeholder or block from outside reaches an ad or a non-core feature: a slot drawn by the same page, window or skin as core UI, a promo flag in a bundle's own config, a popup routine in a DLL, a stored integrity hash that guards the file being edited. Owner decision (2026-11-26): the skill may edit vendor UI resources (CSS, skin XML, HTML, JS, entries inside `.asar` archives) and binaries (exact byte patches, stored integrity hashes included) this way. Two things stay forbidden: unlocking paid or VIP features (license bypass), and publishing modified vendor files or extracted keys; a public repo ships only the script, which makes each edit locally from the original it finds.

Engine types (`manifest.md`, Vendor Edits): `file-text-append`, `xml-attr-set`, `file-text-replace`, `asar-edit`, `byte-patch`; `file-stub` (lever 2) shares the sha256 pin. Each pins the analysed original by `expectSha256`, edits only that original or the tool's own earlier edit over it (several actions may chain on one file; an edit changed in a rebuilt manifest is made again from the bytes under its old write while it is the newest edit of the file), keeps the bytes before each edit in `backup\`, and `-Uninstall` puts them back byte for byte while the file is exactly what the tool wrote. They follow the same default, `verifiedBy` and `when` rules as every other action.

Prefer, in this order:
1. Edits that only change rendering: CSS that hides an ad selector, a skin element set invisible or to zero size, a promo element cut from a page. What the client sends to the vendor stays as it was.
2. Client logic that only decides what is shown: a bundle's own flag (`showVipBanner:!0` to `!1`), the call that opens a popup.
3. Edits that change what the client sends to the vendor's servers (an ad-request or telemetry parameter) and byte patches of code: only when 1 and 2 cannot reach the feature, with the anchor in the ledger, and for an account-bound app with the ban risk stated. Never a field sent to a payment, cashier, license or login endpoint.

Never an edit that unlocks a paid feature, lifts a speed or quota limit, or fakes a membership.

- Stops: exactly what the edited bytes draw or run, including slots no outside lever can reach.
- Survives upgrade: no. A new build of the file has another sha256: the plan FAILs with `drift` and writes nothing until the ad sweep is re-run and `expectSha256` lists the new original. When an update or repair puts an analysed original back, an action with `reapply` edits it again.
- AV risk: low for text files and asar entries; medium for a PE byte patch (an invalidly signed vendor binary looks like tampering to some products).
- Reversible: yes, byte for byte, from `backup\` (one copy per content, named by its sha256).
- Pitfalls:
  - Pins first. Run `scripts/ui_pin_map.py` over the web UI folders and every `.asar`: it lists the files that an SRI attribute, a runtime chunk hash map (webpack `sriHashes`), a native hash list, asar header integrity or an exe pins. Edit an unpinned file, or update the pin in the same plan: `asar-edit` rewrites the edited entries' header integrity itself; an SRI value is a `file-text-replace` of the html; a hash stored in a binary is a `byte-patch` from the old value to the new one. Never leave a pin that no longer matches.
  - Electron fuses. With `EnableEmbeddedAsarIntegrityValidation` on (usually with `OnlyLoadAppFromAsar`), the exe checks the sha256 of the asar header at start against a value in its `INTEGRITY`/`ELECTRONASAR` resource and exits on a mismatch. `ui_pin_map.py` reads the fuse wire (sentinel `dL7pKGdnNz796PbbjQWNKmHXBZaB9tsX`, then one state byte per fuse: `0` off, `1` on, `r` removed) and says whether the exe holds the header's sha256; `npx @electron/fuses read --app <exe>` reads the fuses too, read-only. The `asar-edit` plan line prints the header sha256 before and after: add a `byte-patch` of the exe from the old 64-hex value to the new one, or choose another lever.
  - Whole-archive checks. Some clients check the whole archive, not only its header or the edited entries, and neither the fuses nor `ui_pin_map.py` show it: on Baidu Netdisk 8.2.1.102 any change to `core.asar`, one entry included, made the UI host crash-loop after login, while the original ran stable. After an `asar-edit`, P6 samples the UI host process several times over a few minutes after login (`launch_monitor.ps1 -Attach -Sample`, or repeated process lists with start times) and checks that its PID and start time hold; a single look proves nothing, because the loop brings the window back. Until such a check is located, the edit ships behind `when` and its help says it is experimental.
  - Authenticode. A byte patch invalidates the signature of a PE file, and so does any edit of a signed file. A loader that verifies signatures (a component manager, a helper started only when signed, an IME registration) then refuses it; the integrity probe at P0 tells. The PE checksum field is not checked for user-mode exes and DLLs.
  - Exact counts. A literal, regex, tag match or byte pattern that occurs more or fewer times than `count` refuses the edit; byte patterns count overlapping occurrences, and two that overlap refuse the patch. Anchor it on text unique to the ad component (a class, an id, a string only the ad SDK uses: `strscan.py --kw`).
  - Containers. Hide the ad element, never the element that also holds core UI (a drop zone, a file list); the P6 screenshot checks it.
  - Encoding. A skin in GBK or another code page needs `encoding` when the edit writes non-ASCII text; ASCII edits keep every other byte as it is.
  - Running apps. List the exe that holds the file open (Electron maps its asar while it runs) in `onlyWhenNotRunning`.
  - Account-bound apps. An in-tree edit needs the owner's consent for that app (`safety.md`), and a client-side check may still flag a modified build.

| Type | When Safe | Undo | After an App Update |
|---|---|---|---|
| `file-text-append` | an unpinned stylesheet, page or script; the block only hides ad selectors or adds a `<style>` | the bytes before the edit, from `backup\` | new build: drift FAIL; an analysed original back: appended again (`reapply`) |
| `xml-attr-set` | skin XML whose matched element (`Name="VipInfo"`) is the ad entry, not a container of core UI | same | same |
| `file-text-replace` | a literal or regex unique to the ad code path, at an exact count | same | same |
| `asar-edit` | entries that nothing outside the archive pins (or the exe pin is patched in the same plan); not `unpacked` | the whole archive, from `backup\` (as large as the archive) | same; a fresh asar from the updater is either an analysed original or drift |
| `byte-patch` | an exact pattern at an anchored site (RVA and xref in the ledger), found `count` times; the signature loss accepted | same | same |
| `file-stub` | a file only the ad references (lever 2 rules), such as a page or image a Chromium window loads | the original, while the stub is unchanged | a different build the vendor restored is kept as `<key16>.<sha8>.bin`, then stubbed again; with `expectSha256` an unknown build is drift |

## Hijack Recipes

How the levers above answer the hijacks the cross-app sweep finds (`pipeline.md` P1 steps 5 and 6). Each hijack is a change the app made to the system, so its recipe is a default with a Keep switch for an owner who wants the feature. Evidence rules apply as everywhere: on `inferred` or `hypothesis` entries the recipe needs `verifiedBy` (a P6 contract probe that passed with it applied) before it is a default.

**Inbound Block for P2P.** A BitTorrent, PCDN or upload-sharing engine listening on all interfaces, often opened up by vendor inbound allow rules on every profile. Lever: `firewall-block-program` with `"direction": "Inbound"` on each exe that listens and each exe a vendor inbound rule names (read the rule's program). The block wins over the vendor's allow rules, outbound transfers keep working, and loopback listeners are not touched. Peers can no longer connect in, so seeding to them stops. Never block outbound on the transfer host: core transfers die. Mappings the engine already requested by UPnP stay on the router until they expire or the router restarts; remove them there. It is a default; the owner's transfer test with it applied is its P6 check (a `VER` entry), and the plan states that seeding to peers stops, with a Keep switch that keeps it (`pipeline.md` P1 step 6). The in-app P2P upload switch, where it is plain, is the narrower first choice.

**Overlay Removal.** Explorer has 15 overlay slots and Windows keeps 4, so only the first 11 handlers that load, in identifier name order, get an overlay; a vendor that names its identifiers with leading spaces pushes other apps' sync icons out. Lever: `reg-delete-key` on the app's `ShellIconOverlayIdentifiers` subkeys in both views (one action per view, `match` on the names or `matchDefault` on the CLSIDs), plus `shellext-block` on the CLSIDs so a re-registration does not load. It takes effect after Explorer restarts, which the engine does not do: the owner signs out or restarts Explorer. Check the inventory `shell_ext` rank afterwards. It is a default; a Keep switch (`KeepOverlays`) keeps them for an owner who uses the vendor's sync folder.

**Native Messaging Host.** A key `Software\<browser vendor>\<browser>\NativeMessagingHosts\<name>` (HKCU, HKLM, and WOW6432Node with `view: 32`) whose default value names a manifest JSON, which names the host exe. Lever: `reg-delete-key` with `reapply`, `matchDefault` on the manifest path. An app that rewrites the key at every launch makes that a race the watch task loses, so placeholder the target instead: `file-placeholder-dir` on the manifest JSON (the rewritten key then points at a folder, and the browser cannot start the host) or on the host exe. Probe once that the app starts cleanly with the placeholder and record it as a `VER` entry (for `verifiedBy` when the entry is not observed).

**Browser Extension.** A vendor extension pushed through `Extensions\<id>` keys, a policy, or a profile entry written from outside: lever 11, a default with the "Managed by your organization" banner stated in the plan, the README and its Keep switch's help. Without the policy, `reg-delete-key` on the `Extensions\<id>` keys removes the install path but not an extension already in a profile.

**Office Add-In.** Add-ins register under `Software\Microsoft\Office\<app>\Addins\<ProgID>` with `LoadBehavior` (3 loads at start). Levers, narrowest first: a placeholder on the add-in DLL after the import check (nothing kept imports it), which stops both registration and loading; `reg-delete-key` on the `Addins` key the vendor wrote, with `reapply` (reactive: it acts only after the vendor registered); and, as an inferred addition, the per-user Office policy `HKCU\Software\Policies\Microsoft\Office\16.0\<App>\Resiliency\AddinList` with a string value `<ProgID>` = `0` (always disabled), which holds before any registration. The policy is written in the HKCU of the elevated account, so it reaches the owner only when the owner elevates with the same account. Never pre-create `Addins\<ProgID>` with `LoadBehavior` 0: Office then lists an add-in without a server, and the vendor's registration writes 3 over it.

**Default-App Takeover.** An installer or the app sets itself as the default for file types, protocols or the browser. `UserChoice` is hash-protected: no lever writes it, and the engine never tries. Release instead: turn the vendor's re-association switch off (`ini-set`, `json-set`; for example a "register URI scheme" or "set as default player" setting), remove the vendor's extra claims where they are separate values (`reg-delete-value` on its `OpenWithProgids` entries and its `RegisteredApplications` value; `reg-delete-key` on its ProgIDs only when no kept feature opens files through them), then the owner picks the default again in Settings. A key write time within seconds of the install marks the installer's choice, not the owner's. When the app takes the default back on a timer and no switch stops it, record a residual; the toggle probe is run once, not watched.

**Clipboard Watchers.** Reading the clipboard is an in-process API call; no external lever stops it short of stopping the app. Only the app's own switch: `ini-set` or `json-set` when it is plain, an owner action in the Settings Map when it is encrypted or server-side.

**In-App Update Downloaders.** The main process downloads a full installer into the profile (for example `{userData}\updates`) and offers it later, outside the blocked updater. Lever: `acl-deny-write` with `emptyFirst` on that folder (no backup; the package is hundreds of MB), with `reapply`; the folder is outside the install root, so list it in the manifest's `allowedRoots`. A deny on the folder does not stop anyone with delete rights on its parent from removing the empty folder and creating a new one; if a later run shows a fresh download, use `dir-placeholder-file`. Tell the owner not to accept the "update ready" prompt: the new version is outside `supported.versions`, and every `-Auto` run stops re-applying until P1 to P3 are re-run.

## Not Levers, Not in Public Outputs

Injected bypass DLLs, memory edits and signature-check bypass values (a vendor's own "skip signature check" switch) are not levers: they load code into the vendor's processes or switch off a check that protects the owner. Modified vendor files, extracted keys and decrypted configs never go into a public repo; a per-app repo ships the script, which makes each vendor edit on the owner's machine (`safety.md`). If no lever above works, record a residual in the ledger.

## Choosing Quickly

| Goal | First Choice | Add If Needed |
|---|---|---|
| Component loaded by the app | Config gate off | Placeholder on its DLL dir |
| Bloat exe spawned by core | Placeholder | IFEO by name |
| Dynamically loaded SDK DLL | Placeholder after import check | none |
| SYSTEM service re-installs | Service disable | Placeholder on its payloads |
| Updater on a timer | Task disable plus placeholder | IFEO by name |
| Shell or preview extension | Unregister plus Blocked | ACL deny on its install dir |
| Network-only helper | Firewall per program | none |
| Service change denied by a security suite | `knownFailure` on the service action | Task disable plus firewall per program |
| Shared-memory settings | Preboot SYSTEM edit | none |
| P2P or upload engine listening on all interfaces | Firewall per program, `direction: Inbound` | The app's P2P switch, if plain |
| Overlays pushing other apps' icons out | Delete the identifier keys in both views, restart Explorer | Shell extension block on the CLSIDs |
| Native messaging host rewritten at every launch | Placeholder on the host manifest JSON or exe | Key delete with `reapply` |
| Browser extension pushed by the app | `browser-ext-block` (default; banner stated, Keep switch `KeepBrowserExtension`) | `removeExternal` |
| Office or WPS add-in | Placeholder on the add-in DLL after the import check | `AddinList` policy `0` (inferred) |
| One vendor value in a shared key | `reg-delete-value` | StartupApproved `Binary` flag for a Run value (`Run32` for a `WOW6432Node` Run value) |
| Default app taken over | Vendor switch off; the owner picks again | `reg-delete-value` on the vendor's claims |
| Clipboard watcher | The app's own switch (Settings Map) | none |
| In-app downloader staging an installer | `acl-deny-write` with `emptyFirst`, folder in `allowedRoots` | `dir-placeholder-file` |
| Ad drawn by a page or skin that also draws core UI | `file-text-append` CSS on an unpinned stylesheet, or `xml-attr-set` on the skin element (`ui_pin_map.py` first) | `asar-edit` of the bundle's page, style or config |
| Ad page or image a Chromium window loads | `file-stub` (`empty-html`, `empty-png`) | none |
| Exe the vendor may start through ShellExecute | `file-stub` with `noop-exe` (no `ifeo-block` on that name) | `file-placeholder-dir` only when every launch is `CreateProcess` |
| Promo flag in a bundle's own config | `file-text-replace` with an exact count | `asar-edit` when it lives in the asar |
| Popup decided in native code, no switch | `byte-patch` at the anchored site, signature loss stated | a residual in the ledger |
| An exe pins the asar header (embedded asar integrity) | `byte-patch` of the stored header sha256 next to the `asar-edit` | another lever |
