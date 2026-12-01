#Requires -Version 5.1
<#
.SYNOPSIS
  Smoke test after an apply or a rebuild: launch the app, watch its UI host for two minutes, flag a crash loop,
  screenshot its windows, print PASS or FAIL.

.DESCRIPTION
  Starts -Exe from a private working directory (a new folder under %TEMP%\app-debloat-smoke unless -WorkDir names
  one), so the app never sees the agent's own folder as its current directory. Every -Interval seconds it samples the
  processes whose image lies under -Root (default: the exe's folder) and, among them, the UI host (-UiProcess, default
  the exe's own name). After the first -Grace seconds (a launcher handing over to its UI counts as startup):
    - the UI host count dropping to 0 after it was running is a crash (FAIL);
    - a UI host replaced by a new process (another PID or start time) is a restart; two or more restarts are a crash
      loop (FAIL), one is a WARN;
    - a UI host that never appears is a FAIL.
  At the end it takes screenshots of the app's own windows with shot_windows.ps1 (no input is sent) into
  <WorkDir>\shots and leaves the app running. It changes nothing else: no settings, files or registry values.
  Exit code: 0 PASS, 1 FAIL, 2 bad arguments.

.EXAMPLE
  .\smoke_test.ps1 -Exe 'C:\Program Files\ExampleApp\ExampleApp.exe' -UiProcess ExampleAppUI
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Exe,
    [string]$Root,
    [string]$UiProcess,
    [string[]]$ArgumentList = @(),
    [int]$Seconds = 120,
    [int]$Interval = 5,
    [int]$Grace = 10,
    [string]$WorkDir,
    [switch]$NoShots
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2

if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { Write-Host "[FAIL] $Exe not found" -ForegroundColor Red; exit 2 }
$Exe = (Resolve-Path -LiteralPath $Exe).ProviderPath
if (-not $Root) { $Root = Split-Path -Parent $Exe }
$Root = ([IO.Path]::GetFullPath($Root)).TrimEnd('\')
if (-not $UiProcess) { $UiProcess = [IO.Path]::GetFileNameWithoutExtension($Exe) }
$UiProcess = $UiProcess -replace '(?i)\.exe$', ''
if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) ("app-debloat-smoke\" + (Get-Date -Format 'yyyyMMdd-HHmmss')) }
New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null

function Get-AppProcs {
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $pp = $null; try { $pp = $p.Path } catch { }
        if ($pp -and $pp.StartsWith($Root + '\', [StringComparison]::OrdinalIgnoreCase)) {
            $st = $null; try { $st = $p.StartTime.ToString('o') } catch { }
            [pscustomobject]@{ Id = $p.Id; Name = $p.ProcessName; Start = $st }
        }
    }
}

Write-Host "Exe       : $Exe"
Write-Host "Root      : $Root"
Write-Host "UI host   : $UiProcess"
Write-Host "Work dir  : $WorkDir"
$before = @(Get-AppProcs | Where-Object { $_.Name -ieq $UiProcess })
if ($before.Count) { Write-Host "[INFO] $UiProcess is already running (PID $(@($before | ForEach-Object { $_.Id }) -join ', ')); launching again hands over to it" }
$sp = @{ FilePath = $Exe; WorkingDirectory = $WorkDir; PassThru = $true }
if ($ArgumentList.Count) { $sp.ArgumentList = $ArgumentList }
$launched = Start-Process @sp
Write-Host "Launched  : PID $($launched.Id) at $(Get-Date -Format s)"

$t0 = Get-Date; $seen = @{}; $everUi = $false; $restarts = 0; $drops = @(); $last = @(); $rows = @()
while (((Get-Date) - $t0).TotalSeconds -le $Seconds) {
    $now = [int]((Get-Date) - $t0).TotalSeconds
    $all = @(Get-AppProcs); $ui = @($all | Where-Object { $_.Name -ieq $UiProcess })
    $ids = @($ui | ForEach-Object { "$($_.Id)|$($_.Start)" })
    if ($ui.Count) { $everUi = $true }
    if ($now -gt $Grace) {
        foreach ($k in $ids) { if (-not $seen.ContainsKey($k) -and $last.Count) { $restarts++; Write-Host "[WARN] t=${now}s: $UiProcess restarted (PID $($k.Split('|')[0]))" -ForegroundColor Magenta } }
        if ($everUi -and -not $ui.Count -and $last.Count) { $drops += $now; Write-Host "[WARN] t=${now}s: no $UiProcess process left" -ForegroundColor Magenta }
    }
    foreach ($k in $ids) { $seen[$k] = 1 }
    $last = $ids
    $rows += ('t={0,4}s  processes under root: {1,3}  {2}: {3}' -f $now, $all.Count, $UiProcess, $ui.Count)
    Write-Host $rows[-1]
    Start-Sleep -Seconds $Interval
}

$shots = 'skipped (-NoShots)'
if (-not $NoShots) {
    $sd = Join-Path $WorkDir 'shots'
    # A separate process: shot_windows.ps1 is not written for this script's strict mode.
    try { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'shot_windows.ps1') -Root $Root -Out $sd | Out-Null
          if ($LASTEXITCODE) { throw "shot_windows.ps1 exit $LASTEXITCODE" }
          $shots = "$(@(Get-ChildItem -LiteralPath $sd -Filter *.png -ErrorAction SilentlyContinue).Count) screenshot(s) in $sd" }
    catch { $shots = "FAILED: $($_.Exception.Message)" }
}
$fails = @()
if (-not $everUi) { $fails += "$UiProcess never appeared under $Root" }
if ($drops.Count) { $fails += "$UiProcess crashed: none left at t=$($drops -join ', ')s" }
if ($restarts -ge 2) { $fails += "$UiProcess crash loop: $restarts restarts after startup" }
Write-Host ''
Write-Host "Screenshots: $shots"
if ($fails.Count) { foreach ($f in $fails) { Write-Host "[FAIL] $f" -ForegroundColor Red }; Write-Host 'FAIL' -ForegroundColor Red; exit 1 }
if ($restarts -eq 1) { Write-Host "[WARN] $UiProcess restarted once after startup; watch it" -ForegroundColor Magenta }
Write-Host "PASS: $UiProcess ran for $Seconds s without a crash loop" -ForegroundColor Green
exit 0
