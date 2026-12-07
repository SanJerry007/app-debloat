#Requires -Version 5.1
<#
.SYNOPSIS
  Publish a rebuilt per-app script to its public repo: rebuild, copy, PII scan, bump the patch version, commit, push
  and create a GitHub release. Local only (no CI). Dry run by default; -Execute acts.

.DESCRIPTION
  1. Asserts the GitHub CLI account: `gh api user` must return -GhAccount, else nothing is published.
  2. Rebuilds <Prefix>Debloat.ps1 from -ManifestPath (+ -HooksPath) with New-AppScript, together with the one-click
     launchers, into a temp folder, and lists which files of -RepoDir it would add or change.
  3. Bumps the patch version: a new "## [x.y.z+1] - date" section in CHANGELOG.md (an "## [Unreleased]" section
     with content becomes that section instead) and every "version-x.y.z-" badge in README*.md. -Version x.y.z
     releases that version instead: when the top "## [x.y.z]" heading already names it (a hand-written section),
     that section is released as it stands; otherwise it must be higher than the top heading and gets the new
     section.
     Attribution (owner rule 2026-11-30): fills what the repo lacks instead of refusing. A "Built with app-debloat"
     badge in every README*.md, an "Acknowledgements and Citation" section (README_CN or README_ZH: "致谢与引用"; a
     repo with a single README gets both) naming the engine version, CITATION.cff with app-debloat under
     references (written when missing; its version, date and app-debloat engine version refreshed otherwise), and an
     MIT LICENSE when none exists. The engine version in existing credit sections is refreshed.
  4. Scans every file it would publish plus every tracked file of -RepoDir for the PII patterns given by
     -PiiPattern and/or -PiiPatternFile (one regex per line, # comments), case-insensitive. Patterns come only from
     the caller: this script holds no personal data and refuses to run a scan with no patterns. Any hit stops it.
  5. With -Execute: writes the files, `git add` and `git commit -- <paths>` of exactly those files (short English
     message, hooks run as usual; never --no-verify; a repo with changes already staged is refused up front), `git push`, then `gh release create v<x.y.z>` with the script, the launchers
     and a zip of all three as assets. Each step checks its exit code and stops at the first failure.
  Exit code: 0 done (or dry run clean), 1 a step failed, 2 refused (gh missing or account mismatch, PII hit, no patterns, bad repo
  or staged changes).

.EXAMPLE
  .\Publish-Update.ps1 -ManifestPath <private dir>\exampleapp.manifest.json -RepoDir C:\src\exampleapp-debloat -GhAccount example-user -PiiPatternFile <private dir>\pii-patterns.txt
.EXAMPLE
  .\Publish-Update.ps1 ... -Note 'Adapt to ExampleApp 8.3' -Execute
.EXAMPLE
  .\Publish-Update.ps1 ... -Version 1.2.0 -Execute
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ManifestPath,
    [string]$HooksPath,
    [Parameter(Mandatory)][string]$RepoDir,
    [Parameter(Mandatory)][string]$GhAccount,
    [string[]]$PiiPattern = @(),
    [string]$PiiPatternFile,
    [string]$Note,
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [string]$Remote = 'origin',
    [switch]$Execute,
    [string]$EnginePath
)
$ErrorActionPreference = 'Stop'
# Resolved here: under powershell.exe -File, PowerShell 5.1 leaves $PSScriptRoot empty in param defaults.
if (-not $EnginePath) { $EnginePath = Join-Path $PSScriptRoot 'DebloatEngine.ps1' }
Set-StrictMode -Version 2
$refused = New-Object System.Collections.Generic.List[string]
function Step([string]$tag, [string]$msg) { Write-Host ('[{0,-4}] {1}' -f $tag, $msg) -ForegroundColor $(switch ($tag) { 'OK' { 'Green' } 'FAIL' { 'Red' } 'WARN' { 'Magenta' } 'DO' { 'Yellow' } default { 'Gray' } }) }
function Invoke-Native([string]$exe, [string[]]$argv) {
    $ErrorActionPreference = 'Continue'
    if (-not (Get-Command $exe -ErrorAction SilentlyContinue)) { return [pscustomobject]@{ Code = 127; Out = "$exe not found on PATH" } }
    $global:LASTEXITCODE = 0
    $out = & $exe @argv 2>&1 | ForEach-Object { "$_" }
    [pscustomobject]@{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
}

# Owner rule 2026-11-30: every public repo built with app-debloat cites it. Fills $edits (path -> new text) for what
# is missing and refreshes the engine version where the text names it; reads $RepoDir, $edits, $m, $leaf, $ver.
function Add-AdAttribution {
    $ev = $script:AdEngineVersion; $up = 'https://github.com/SanJerry007/app-debloat'; $upRx = 'https://github\.com/[A-Za-z0-9-]+/app-debloat(?![\w.-])'; $u8 = New-Object Text.UTF8Encoding $false
    $cur = { param($p) if ($edits.ContainsKey($p)) { $edits[$p] } elseif (Test-Path -LiteralPath $p -PathType Leaf) { [IO.File]::ReadAllText($p) } else { $null } }
    $badge = "[![Built with app-debloat](https://img.shields.io/badge/Built%20with-app--debloat-blue?style=flat)]($up)"
    $en = "## Acknowledgements and Citation`n`nThe analysis method, the engine and the script generator behind ``$leaf`` come from [app-debloat]($up) (app-debloat engine $ev). The generated script embeds the app-debloat engine (MIT) and keeps its notice; this repo is MIT as well. To cite this repo, use ``CITATION.cff``, which also cites app-debloat."
    $zh = "## 致谢与引用`n`n``$leaf`` 用到的分析方法、引擎和脚本生成器都来自 [app-debloat]($up)（app-debloat 引擎 $ev）。生成的脚本内嵌 app-debloat 引擎（MIT 许可），保留了它的版权声明；本仓库同样采用 MIT 许可。引用本仓库请用 ``CITATION.cff``，里面也引用了 app-debloat。"
    $readmes = @(Get-ChildItem -LiteralPath $RepoDir -Filter 'README*.md' -File)
    $hasZh = @($readmes | Where-Object { $_.BaseName -match '(?i)[_-](CN|ZH)' }).Count -gt 0
    foreach ($rd in $readmes) {
        $t = & $cur $rd.FullName; $o = $t; $nl = if ($t.Contains("`r`n")) { "`r`n" } else { "`n" }
        if ($t -notmatch 'Built with app-debloat|Built%20with-app--debloat') {
            $lines = [Collections.Generic.List[string]]($t -split "`r?`n")
            $at = -1; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\[!\[') { $at = $i } elseif ($at -ge 0 -and $lines[$i].Trim()) { break } }
            if ($at -ge 0) { $lines.Insert($at + 1, $badge) }
            else { $h = 0; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^# ') { $h = $i + 1; break } }; $lines.Insert($h, ''); $lines.Insert($h + 1, $badge) }
            $t = $lines -join $nl
        }
        $want = if ($rd.BaseName -match '(?i)[_-](CN|ZH)') { @('zh') } elseif ($hasZh) { @('en') } else { @('zh', 'en') }
        foreach ($w in $want) {
            $has = if ($w -eq 'zh') { $t -match '(?m)^#+\s*致谢与引用' } else { $t -match '(?m)^#+\s*Acknowledgements and Citation' }
            if (-not $has) { $t = $t.TrimEnd() + "$nl$nl" + ($(if ($w -eq 'zh') { $zh } else { $en }) -replace "`n", $nl) + $nl }
        }
        $t = $t -replace 'app-debloat engine \d+\.\d+\.\d+', "app-debloat engine $ev" -replace 'app-debloat 引擎 \d+\.\d+\.\d+', "app-debloat 引擎 $ev" -replace $upRx, $up
        # Point the README credit at the plugin install instructions, including existing credits.
        $t = $t.Replace("[app-debloat]($up)", "[app-debloat]($up#install)")
        if ($t -ne $o) { $edits[$rd.FullName] = $t; Step 'INFO' "$($rd.Name): app-debloat badge and credit section filled or refreshed" }
    }
    if (-not $readmes.Count) { Step 'WARN' 'no README*.md in the repo: add one; the attribution goes into it on the next run' }
    $ref = "  - type: software`n    title: app-debloat`n    authors:`n      - alias: SanJerry007`n    repository-code: `"$up`"`n    version: `"$ev`"`n    notes: `"DebloatEngine version that generated the script`"`n    license: MIT"
    $cff = Join-Path $RepoDir 'CITATION.cff'; $c = & $cur $cff; $date = Get-Date -Format 'yyyy-MM-dd'
    if ($null -eq $c) {
        $url = "$((Invoke-Native 'git' @('-C', $RepoDir, 'remote', 'get-url', $Remote)).Out)".Trim() -replace '^git@github\.com:', 'https://github.com/' -replace '\.git$', ''
        $c = "cff-version: 1.2.0`nmessage: `"If you use this script, please cite it as below. It is built with app-debloat, cited under references.`"`ntitle: `"$($m.name) Debloat`"`ntype: software`nauthors:`n  - alias: `"$GhAccount`"`nversion: `"$ver`"`ndate-released: `"$date`"`nlicense: MIT`n" + $(if ($url -match '^https://') { "repository-code: `"$url`"`n" } else { '' }) + "references:`n$ref`n"
        $edits[$cff] = $c; Step 'INFO' 'CITATION.cff: written (cites app-debloat under references)'
    } else {
        $o = $c
        $c = $c -replace '(?m)^version:.*$', "version: `"$ver`"" -replace '(?m)^date-released:.*$', "date-released: `"$date`""
        # The app-debloat reference item is rewritten whole, so its version, upstream URL and author alias stay current.
        $item = ([regex]::Matches($c, '(?ms)^  - (?:(?!^  - |^\S).)*') | Where-Object { $_.Value -match '(?m)^\s*-?\s*title:\s*"?app-debloat"?\s*$' } | Select-Object -First 1)
        if ($item) { $c = $c.Substring(0, $item.Index) + $ref + "`n" + $c.Substring($item.Index + $item.Length) }
        elseif ($c -match '(?m)^references:\s*$') { $c = [regex]::Replace($c, '(?m)^references:\s*$', "references:`n$ref", 1) }
        else { $c = $c.TrimEnd() + "`nreferences:`n$ref`n" }
        $c = $c -replace $upRx, $up
        if ($c -ne $o) { $edits[$cff] = $c; Step 'INFO' 'CITATION.cff: version and app-debloat reference filled or refreshed' }
    }
    $lic = Join-Path $RepoDir 'LICENSE'
    if (-not (Test-Path -LiteralPath $lic)) {
        $edits[$lic] = "MIT License`n`nCopyright (c) $((Get-Date).Year) $GhAccount`n`nPermission is hereby granted, free of charge, to any person obtaining a copy`nof this software and associated documentation files (the `"Software`"), to deal`nin the Software without restriction, including without limitation the rights`nto use, copy, modify, merge, publish, distribute, sublicense, and/or sell`ncopies of the Software, and to permit persons to whom the Software is`nfurnished to do so, subject to the following conditions:`n`nThe above copyright notice and this permission notice shall be included in all`ncopies or substantial portions of the Software.`n`nTHE SOFTWARE IS PROVIDED `"AS IS`", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR`nIMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,`nFITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE`nAUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER`nLIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,`nOUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE`nSOFTWARE.`n"
        Step 'INFO' 'LICENSE: missing, MIT written'
    } elseif ([IO.File]::ReadAllText($lic) -notmatch '(?m)^\s*MIT License') { Step 'WARN' 'LICENSE is not MIT; the owner rule keeps app-debloat repos MIT (left as is)' }
}

$RepoDir = (Resolve-Path -LiteralPath $RepoDir).ProviderPath
Write-Host "Mode     : $(if ($Execute) { 'EXECUTE' } else { 'dry run (add -Execute to publish)' })"
Write-Host "Repo     : $RepoDir"

# 1. gh account
$gh = Invoke-Native 'gh' @('api', 'user', '--jq', '.login')
$login = "$($gh.Out)".Trim()
if ($gh.Code -or -not $login) { $refused.Add("gh api user failed (exit $($gh.Code)): $($gh.Out)") }
elseif ($login -ine $GhAccount) { $refused.Add("gh is signed in as '$login', not '$GhAccount'; switch with gh auth switch") }
else { Step 'OK' "gh account is $login" }
if ((Invoke-Native 'git' @('-C', $RepoDir, 'rev-parse', '--is-inside-work-tree')).Out.Trim() -ne 'true') { $refused.Add("$RepoDir is not a git work tree") }
elseif ((Invoke-Native 'git' @('-C', $RepoDir, 'diff', '--cached', '--quiet')).Code) { $refused.Add("$RepoDir has staged changes; commit or unstage them first so the release commit holds only the files written here") }

# 2. rebuild into a temp folder
. $EnginePath
$m = Get-Content -Raw -Encoding UTF8 $ManifestPath | ConvertFrom-Json
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("ad-publish-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $leaf = "$($m.taskPrefix)Debloat.ps1"
    $bp = @{ ManifestPath = $ManifestPath; OutFile = (Join-Path $tmp $leaf); EnginePath = $EnginePath; LauncherDir = $tmp }
    if ($HooksPath) { $bp.HooksPath = $HooksPath }
    New-AppScript @bp | Out-Null
    $built = @(Get-ChildItem -LiteralPath $tmp -File | Sort-Object Name)
    $changes = @()
    foreach ($f in $built) {
        $dest = Join-Path $RepoDir $f.Name
        $state = if (-not (Test-Path -LiteralPath $dest)) { 'new' } elseif ((Get-FileHash -LiteralPath $dest).Hash -ne (Get-FileHash -LiteralPath $f.FullName).Hash) { 'changed' } else { 'same' }
        if ($state -ne 'same') { $changes += $f }
        Step 'INFO' "$($f.Name): $state"
    }
    if (-not $changes.Count) { Step 'INFO' 'the rebuilt files equal the published ones; a release still bumps the version' }

    # 3. version bump
    $clPath = Join-Path $RepoDir 'CHANGELOG.md'
    $edits = @{}
    if (-not (Test-Path -LiteralPath $clPath -PathType Leaf)) { $refused.Add('CHANGELOG.md not found in the repo') }
    else {
        $cl = [IO.File]::ReadAllText($clPath)
        $vm = [regex]::Match($cl, '(?m)^## \[(\d+)\.(\d+)\.(\d+)\]')
        if (-not $vm.Success) { $refused.Add('CHANGELOG.md has no "## [x.y.z]" heading to bump') }
        else {
            $old = "$($vm.Groups[1].Value).$($vm.Groups[2].Value).$($vm.Groups[3].Value)"
            $ver = "$($vm.Groups[1].Value).$($vm.Groups[2].Value).$([int]$vm.Groups[3].Value + 1)"
            # -Version naming the top heading releases that hand-written section as it stands.
            $asIs = ($Version -and $Version -eq $old)
            if ($asIs) {
                $pm = [regex]::Match($cl.Substring($vm.Index + $vm.Length), '(?m)^## \[(\d+\.\d+\.\d+)\]')
                $ver = $old; $old = if ($pm.Success) { $pm.Groups[1].Value } else { $old }
            } elseif ($Version) {
                if ([version]$Version -le [version]$old) { $refused.Add("-Version $Version is not higher than the top CHANGELOG heading $old") }
                $ver = $Version
            }
            $nl = if ($cl.Contains("`r`n")) { "`r`n" } else { "`n" }
            $vers = @(@(AdGet (AdGet (AdGet $m 'version') 'supported') 'versions' @()) | ForEach-Object { "$_" })
            $line = if ($Note) { "- $Note" } else { "- Rebuild $leaf for $($m.name) $($vers -join ', ') (engine $script:AdEngineVersion)." }
            $head = "## [$ver] - $(Get-Date -Format 'yyyy-MM-dd')"
            $um = [regex]::Match($cl, '(?ms)^## \[Unreleased\][^\r\n]*\r?\n(.*?)(?=^## \[)')
            if ($asIs) {
                if ($Note) { $sm = [regex]::Match($cl, "(?ms)^## \[$([regex]::Escape($ver))\][^\r\n]*\r?\n(.*?)(?=^## \[|\z)"); $at = $sm.Groups[1].Index + $sm.Groups[1].Value.TrimEnd().Length; $cl = $cl.Substring(0, $at) + "$nl$line" + $cl.Substring($at) }
            } elseif ($um.Success -and $um.Groups[1].Value.Trim()) {
                $body = $um.Groups[1].Value.TrimEnd() + $(if ($Note) { "$nl$line" } else { '' })
                $cl = $cl.Substring(0, $um.Index) + "## [Unreleased]$nl$nl$head$nl$nl" + $body.TrimStart() + "$nl$nl" + $cl.Substring($um.Index + $um.Length)
            } else {
                $cl = $cl.Substring(0, $vm.Index) + "$head$nl$nl$line$nl$nl" + $cl.Substring($vm.Index)
            }
            $clText = $cl
            if ($cl -ne [IO.File]::ReadAllText($clPath)) { $edits[$clPath] = $cl }
            foreach ($rd in @(Get-ChildItem -LiteralPath $RepoDir -Filter 'README*.md' -File)) {
                $t = [IO.File]::ReadAllText($rd.FullName)
                $t2 = $t.Replace("version-$old-", "version-$ver-")
                if ($t2 -ne $t) { $edits[$rd.FullName] = $t2 } else { Step 'WARN' "$($rd.Name) has no version-$old- badge to bump" }
            }
            Step 'INFO' "version $old -> $ver"
        }
    }

    # 3b. attribution: fill what is missing (badge, credit sections, CITATION.cff, LICENSE); never a refusal.
    if (Get-Variable ver -ErrorAction SilentlyContinue) { Add-AdAttribution }

    # 4. PII scan
    $pats = @($PiiPattern | Where-Object { "$_".Trim() })
    if ($PiiPatternFile) { $pats += @([IO.File]::ReadAllLines($PiiPatternFile) | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('#') }) }
    if (-not $pats.Count) { $refused.Add('no PII patterns given (-PiiPattern or -PiiPatternFile): a scan without patterns proves nothing') }
    else {
        $rx = @($pats | ForEach-Object { [regex]::new($_, 'IgnoreCase', [TimeSpan]::FromSeconds(5)) })
        $texts = [ordered]@{}
        foreach ($f in $built) { $texts["(new) $($f.Name)"] = [IO.File]::ReadAllText($f.FullName) }
        foreach ($k in $edits.Keys) { $texts["(new) $(Split-Path -Leaf $k)"] = $edits[$k] }
        $ls = Invoke-Native 'git' @('-C', $RepoDir, 'ls-files', '-z')
        if ($ls.Code) { $refused.Add("git ls-files failed: $($ls.Out)") }
        foreach ($rel in @($ls.Out -split "`0" | Where-Object { $_ })) {
            $fp = Join-Path $RepoDir $rel
            if ((Test-Path -LiteralPath $fp -PathType Leaf) -and (Get-Item -LiteralPath $fp).Length -lt 20MB) { $texts[$rel] = [IO.File]::ReadAllText($fp) }
        }
        $hits = 0
        foreach ($k in $texts.Keys) {
            $lines = $texts[$k] -split "`r?`n"
            for ($i = 0; $i -lt $lines.Count; $i++) {
                for ($j = 0; $j -lt $rx.Count; $j++) {
                    $mt = $rx[$j].Match($lines[$i])
                    if ($mt.Success) { $hits++; $v = $mt.Value; Step 'FAIL' ("PII pattern {0} in {1}:{2}: {3}" -f ($j + 1), $k, ($i + 1), $(if ($v.Length -gt 2) { $v.Substring(0, 2) + ('*' * [Math]::Min(12, $v.Length - 2)) } else { '**' })) }
                }
            }
        }
        if ($hits) { $refused.Add("$hits PII hit(s)") } else { Step 'OK' "PII scan: $($pats.Count) pattern(s), $($texts.Count) file(s), no hits" }
    }

    if ($refused.Count) { foreach ($r in $refused) { Step 'FAIL' "refused: $r" }; Write-Host 'Nothing was published.'; exit 2 }
    $assets = @($built | ForEach-Object { $_.Name })
    if (-not $Execute) {
        Step 'DO' "would copy $($built.Count) file(s), update $($edits.Count) doc(s), commit 'Release v${ver}: rebuild $leaf', push to $Remote and create release v$ver with $($assets -join ', ') and a zip"
        Write-Host 'Dry run: nothing was changed. Run again with -Execute to publish.'
        exit 0
    }

    # 5. execute
    $paths = @()
    foreach ($f in $built) { Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $RepoDir $f.Name) -Force; $paths += $f.Name }
    foreach ($k in $edits.Keys) { [IO.File]::WriteAllText($k, $edits[$k], (New-Object Text.UTF8Encoding $false)); $paths += (Split-Path -Leaf $k) }
    Step 'OK' "wrote $($paths.Count) file(s)"
    $r = Invoke-Native 'git' (@('-C', $RepoDir, 'add', '--') + $paths); if ($r.Code) { Step 'FAIL' "git add: $($r.Out)"; exit 1 }
    $msg = "Release v${ver}: rebuild $leaf"
    # A release of a section committed earlier (-Version naming it) can have nothing left to commit.
    if (-not (Invoke-Native 'git' @('-C', $RepoDir, 'diff', '--cached', '--quiet')).Code) { Step 'INFO' 'nothing to commit: the release is made from the current HEAD' }
    else {
        $r = Invoke-Native 'git' (@('-C', $RepoDir, 'commit', '-m', $msg, '--') + $paths); if ($r.Code) { Step 'FAIL' "git commit (exit $($r.Code)):`n$($r.Out)"; exit 1 }
        Step 'OK' "committed: $msg"
    }
    $r = Invoke-Native 'git' @('-C', $RepoDir, 'push', $Remote, 'HEAD'); if ($r.Code) { Step 'FAIL' "git push (exit $($r.Code)):`n$($r.Out)"; exit 1 }
    Step 'OK' "pushed to $Remote"
    $zip = Join-Path $tmp "$($m.taskPrefix)Debloat-v$ver.zip"
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $za = [IO.Compression.ZipFile]::Open($zip, 'Create')
    try { foreach ($f in $built) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $f.FullName, $f.Name) } } finally { $za.Dispose() }
    $notesFile = Join-Path $tmp 'notes.md'
    $sec = [regex]::Match($clText, "(?ms)^## \[$([regex]::Escape($ver))\][^\r\n]*\r?\n(.*?)(?=^## \[|\z)")
    [IO.File]::WriteAllText($notesFile, $(if ($sec.Success) { $sec.Groups[1].Value.Trim() } else { $msg }), (New-Object Text.UTF8Encoding $false))
    Push-Location -LiteralPath $RepoDir
    try { $r = Invoke-Native 'gh' (@('release', 'create', "v$ver", '--title', "v$ver", '--notes-file', $notesFile) + @($built | ForEach-Object { $_.FullName }) + @($zip)) }
    finally { Pop-Location }
    if ($r.Code) { Step 'FAIL' "gh release create (exit $($r.Code)):`n$($r.Out)"; exit 1 }
    Step 'OK' "release v$ver created: $($r.Out.Trim())"
    exit 0
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
