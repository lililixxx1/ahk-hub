# Full isolated regression for AHK Hub (measured 2026-12-05: about 6 minutes).
# It never touches the live hub, the real Run key or the real Startup folder:
#   - the hub under test is a copy under %TEMP%\ahk-hub-review\hubtest (single instance is per script path)
#   - registry / Startup-folder operations are redirected by the AHKHUB_* test hooks to a sandbox
#     (HKCU\Software\AHKHubTest and hubtest\sandbox-startup)
# Every check that is meant to run must give a verdict: each part is told how many checks to expect and exits
# with 99 if fewer verdicts were given. (2026-12-05: a Check call whose argument could not be bound was skipped
# silently, the failure counter stayed 0 and the run said ALL PASS with one check missing.)
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot

python "$here\setup-hubtest.py"
if ($LASTEXITCODE -ne 0) { Write-Host 'setup failed'; exit 1 }

# load check: a load-time warning is a modal dialog, so the dry-run must exit by itself
$o = & powershell -NoProfile -ExecutionPolicy Bypass -File "$here\dump-dialog.ps1" -HubArgs '--dry-run' 2>&1
Write-Host ('load check: ' + ($o -join ' '))
if (-not (($o -join ' ') -match 'exit=0')) { Write-Host '==== load check failed ===='; exit 1 }

& powershell -NoProfile -ExecutionPolicy Bypass -File "$here\regress1.ps1" -ExpectedChecks 28 | Out-Host
$f1 = $LASTEXITCODE
if ($f1 -eq 99) { Write-Host '==== part 1: NOT every check gave a verdict (see the !! line above) ====' }
& powershell -NoProfile -ExecutionPolicy Bypass -File "$here\regress2.ps1" -ExpectedChecks 127 | Out-Host
$f2 = $LASTEXITCODE
if ($f2 -eq 99) { Write-Host '==== part 2: NOT every check gave a verdict (see the !! line above) ====' }
Write-Host ("`n#### total failed: part1={0} part2={1}" -f $f1, $f2)
exit ($f1 + $f2)
