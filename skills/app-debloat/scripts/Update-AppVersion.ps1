#Requires -Version 5.1
<#
.SYNOPSIS
  Read-only update check for one app: compares the installed build with its manifest and sorts every action into
  three buckets, so a vendor update costs only the delta.

.DESCRIPTION
  Resolves the install root exactly as the per-app script does (identity checks included), reads the version and
  classes it (tested, a new build inside a declared family, or outside every family). Then it plans every action of
  the manifest, gated or not, the way a dry run does, and re-tests every vendor-edit anchor on the files as they are
  now (the re-pin test of engine 1.8: exact match counts, asar read-back, XML well-formedness, node --check when node
  is on PATH). With -PreviousSnapshot it also diffs an inventory snapshot taken on the old build against one of the
  new build (-CurrentSnapshot, or a fresh inventory.ps1 run into the temp folder) and lists new services, tasks,
  autostart entries, shell and browser integrations, firewall rules and binaries.

  Nothing is changed: no file, registry value, task or state file is written (the fresh inventory goes to the temp
  folder and is deleted). Learned pins already on this machine (%ProgramData%\AppDebloat\<id>\learned-pins.json) are
  read, so a build the watch task re-pinned counts as pinned.

  Report buckets:
    No Change Needed           actions that plan normally on this build (or have nothing to do)
    Anchors Failing            vendor edits, stubs and build-pinned hooks that do not fit this build, plan errors,
                               and a version outside every family
    New Components or Autostarts  what the snapshot diff found that the manifest does not cover yet
  Exit code: 0 nothing to adapt, 1 anchors failing (and no new components), 2 new components or autostarts (they
  need a P1 to P3 pass whatever the anchors say), 3 the check itself could not run (bad manifest, root not found).

.EXAMPLE
  .\Update-AppVersion.ps1 -ManifestPath .\exampleapp.manifest.json -HooksPath .\exampleapp.hooks.ps1
.EXAMPLE
  .\Update-AppVersion.ps1 -ScriptPath .\ExampleAppDebloat.ps1 -PreviousSnapshot <private dir>\before-old-build.json
#>
[CmdletBinding()]
param(
    [string]$ManifestPath,
    [string]$ScriptPath,
    [string]$HooksPath,
    [string]$InstallRoot,
    [string]$PreviousSnapshot,
    [string]$CurrentSnapshot,
    [string]$App,
    [string]$EnginePath
)
$ErrorActionPreference = 'Stop'
# Resolved here: under powershell.exe -File, PowerShell 5.1 leaves $PSScriptRoot empty in param defaults.
if (-not $EnginePath) { $EnginePath = Join-Path $PSScriptRoot 'DebloatEngine.ps1' }
Set-StrictMode -Version 2

if ([bool]$ManifestPath -eq [bool]$ScriptPath) { Write-Host '[FAIL] pass exactly one of -ManifestPath (source manifest) or -ScriptPath (built per-app script)' -ForegroundColor Red; exit 3 }
if ($ScriptPath) {
    $t = [IO.File]::ReadAllText($ScriptPath)
    $mm = [regex]::Match($t, "(?s)\`$ManifestJson = @'\r?\n(.*?)\r?\n'@")
    if (-not $mm.Success) { Write-Host "[FAIL] $ScriptPath holds no inlined manifest (not a script built by New-AppScript)" -ForegroundColor Red; exit 3 }
    $json = $mm.Groups[1].Value
} else { $json = [IO.File]::ReadAllText($ManifestPath) }

. $EnginePath
$Hooks = @{}
if ($HooksPath) { . $HooksPath }
$m = $json | ConvertFrom-Json
try { Test-AdManifest $m } catch { Write-Host "[FAIL] $($_.Exception.Message)" -ForegroundColor Red; exit 3 }

$script:Ad = New-AdContext $m $Hooks 'Plan' @{}
$script:Ad.LearnedPins = Read-AdLearnedPins
# The journal, as Invoke-AppDebloat loads it: without it a vendor file still carrying this tool's own edit reads as
# drift, and its anchors are re-tested on the already-edited bytes.
try { foreach ($e in @(Read-AdJournal)) { $k = [string]$e.key; $script:Ad.Journal[$k] = $e; $script:Ad.JournalKeys[$k] = Get-AdAfterKey (AdGet $e 'after') } }
catch { Write-Host "[WARN] journal not readable: $($_.Exception.Message)" -ForegroundColor Magenta }
try { $rr = Resolve-AdContext $m $InstallRoot } catch { Write-Host "[FAIL] install root: $($_.Exception.Message)" -ForegroundColor Red; exit 3 }
$script:Ad.Version = Get-AdVersion $m
$vs = Get-AdVersionStatus $script:Ad.Version $m
# Classed as a new build throughout, so a build-pinned action that does not fit is reported (PEND), never thrown.
$script:Ad.NewVersion = $true

$ok = New-Object System.Collections.Generic.List[string]
$bad = New-Object System.Collections.Generic.List[string]
$new = New-Object System.Collections.Generic.List[string]
if ($vs.Status -eq 'unsupported') { $bad.Add("version $(if ($script:Ad.Version) { $script:Ad.Version } else { '(unreadable)' }) is outside every declared family: add it to version.supported (versions after P1 to P3, or a family) and rebuild") }

$vedit = @('file-text-append', 'xml-attr-set', 'file-text-replace', 'asar-edit', 'byte-patch', 'file-stub')
$script:Ad.TaskCacheOn = $true
foreach ($a in @(AdGet $m 'actions' @())) {
    $id = AdGet $a 'id'; $type = AdGet $a 'type'
    $gate = if (AdGet $a 'when') { " (only with -$(AdGet $a 'when'))" } elseif (AdGet $a 'unless') { " (default; -$(AdGet $a 'unless') keeps it)" } else { '' }
    if ($type -eq 'hook' -and -not $Hooks.ContainsKey([string](AdGet $a 'hook'))) { $ok.Add("[$id] hook$gate`: not checked (pass -HooksPath)"); continue }
    $p0 = $script:Ad.Pending.Count
    try { $out = @(Get-AdActionPlan $a 6>&1) } catch { $bad.Add("[$id] $type$gate`: $($_.Exception.Message)"); continue }
    $items = @($out | Where-Object { $_ -isnot [Management.Automation.InformationRecord] -and $null -ne $_ -and $_.PSObject.Properties['ActionId'] })
    $lines = @($out | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { "$($_.MessageData)" })
    $pend = @($script:Ad.Pending | Select-Object -Skip $p0)
    $fails = @($lines | Where-Object { $_ -like '`[FAIL*' })
    if ($pend.Count -or $fails.Count) {
        foreach ($x in $pend) { $bad.Add("[$id] $type$gate`: $(("$x" -split ':\s', 2)[1])") }
        foreach ($x in $fails) { $bad.Add("[$id] $type$gate`: $(($x -replace '^\[FAIL\s*\]\s*', ''))") }
        continue
    }
    if ($type -eq 'hook' -and (Test-AdBuildPinnedAction $a) -and $vs.Status -ne 'tested') { $bad.Add("[$id] hook$gate`: build-pinned; check it reads this build, then mark it versionAgnostic: true"); continue }
    $repin = @($items | Where-Object { "$($_.Desc)" -like '*re-pinned for new build*' }).Count
    $absent = @($lines | Where-Object { $_ -match 'not present|parent folder not present|parent gone|no value named|no value matching|no subkey' }).Count
    $state = if ($items.Count) { "$($items.Count) item(s) to apply$(if ($repin) { ", re-pins on this build" })" }
             elseif ($absent) { 'target absent: nothing to do (check it did not move)' }
             else { 'in place or nothing to do' }
    if ($vedit -contains $type -and -not $items.Count -and -not $absent) { $state = 'already applied or no byte changes' }
    $ok.Add("[$id] $type$gate`: $state")
}
$script:Ad.TaskCacheOn = $false

# Inventory diff: what the new build added that the manifest does not cover.
$diffNote = 'not checked (pass -PreviousSnapshot)'
if ($PreviousSnapshot) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("ad-update-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        $cur = $CurrentSnapshot
        if (-not $cur) {
            $prev = Get-Content -Raw -Encoding UTF8 $PreviousSnapshot | ConvertFrom-Json
            $rx = if ($App) { $App } else { AdGet (AdGet $prev 'params') 'app' }
            if (-not $rx) { throw 'the previous snapshot names no -App pattern; pass -App or -CurrentSnapshot' }
            $cur = Join-Path $tmp 'current.json'
            & (Join-Path $PSScriptRoot 'inventory.ps1') -App $rx -Out $cur | Out-Null
        }
        $dj = Join-Path $tmp 'diff.json'
        $py = @(Get-Command python.exe, python3.exe -CommandType Application -ErrorAction SilentlyContinue)[0]
        if (-not $py) { throw 'python not found on PATH (snapshot_diff.py needs it)' }
        & $py.Source -I (Join-Path $PSScriptRoot 'snapshot_diff.py') $PreviousSnapshot $cur --out $dj | Out-Null
        if ($LASTEXITCODE) { throw "snapshot_diff.py exit $LASTEXITCODE" }
        $d = Get-Content -Raw -Encoding UTF8 $dj | ConvertFrom-Json
        $auto = @('services', 'tasks', 'run_keys', 'other_autostart', 'ifeo', 'shell_ext', 'tsf', 'url_protocols', 'com', 'wmi', 'bits',
                  'autoruns', 'appx', 'firewall', 'toast', 'shortcuts', 'file_assoc', 'progids')
        foreach ($c in $d.categories.PSObject.Properties) {
            foreach ($it in @(AdGet $c.Value 'added' @())) {
                $label = if ($c.Name -eq 'tasks') { "$(AdGet $it 'path' '')$(AdGet $it 'name' '')" }
                         else { foreach ($f in 'path', 'name', 'image', 'aumid', 'clsid', 'display_name', 'key') { $v = AdGet $it $f; if ($v) { "$v"; break } } }
                if ($auto -contains $c.Name) { $new.Add("[$($c.Name)] $label") }
                elseif ($c.Name -eq 'files' -and "$label" -match '\.(exe|dll|sys|asar|node)$') { $new.Add("[files] $label") }
            }
        }
        foreach ($r in @(AdGet $d.roots 'added' @())) { $new.Add("[roots] $r") }
        $diffNote = "$(Split-Path -Leaf $PreviousSnapshot) -> $(if ($CurrentSnapshot) { Split-Path -Leaf $CurrentSnapshot } else { 'fresh inventory' })"
    } catch { $diffNote = "FAILED: $($_.Exception.Message)"; $bad.Add("inventory diff could not run: $($_.Exception.Message)") }
    finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ("App      : {0} ({1})" -f $m.name, $m.id)
Write-Host ("Root     : {0} ({1})" -f $script:Ad.Root, $rr[1])
Write-Host ("Version  : {0} -> {1}" -f $(if ($script:Ad.Version) { $script:Ad.Version } else { 'unknown' }), $(switch ($vs.Status) { 'tested' { 'tested' } 'family' { "new build of family $($vs.Family)" } default { 'outside every family' } }))
Write-Host ("Inventory: {0}" -f $diffNote)
foreach ($b in @(@('No Change Needed', $ok, 'Green'), @('Anchors Failing', $bad, 'Red'), @('New Components or Autostarts', $new, 'Magenta'))) {
    Write-Host ''
    Write-Host ("{0}: {1}" -f $b[0], $b[1].Count)
    foreach ($x in $b[1]) { Write-Host "  $x" -ForegroundColor $b[2] }
}
$code = if ($new.Count) { 2 } elseif ($bad.Count) { 1 } else { 0 }
Write-Host ''
Write-Host $(switch ($code) { 0 { 'Result: no change needed; add the version to the manifest (or let the family cover it) and rebuild.' }
                               1 { 'Result: adapt only the failing anchors (P2 on those files), update expectSha256, rebuild, then run smoke_test.ps1.' }
                               2 { 'Result: new components or autostarts: run P1 to P3 on them before adapting anything else.' } })
exit $code
