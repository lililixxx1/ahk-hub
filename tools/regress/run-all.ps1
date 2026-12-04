# Full isolated regression for AHK Hub (about 12 minutes).
# It never touches the live hub, the real Run key or the real Startup folder:
#   - the hub under test is a copy under %TEMP%\ahk-hub-review\hubtest (single instance is per script path)
#   - registry / Startup-folder operations are redirected by the AHKHUB_* test hooks to a sandbox
#     (HKCU\Software\AHKHubTest and hubtest\sandbox-startup)
$ErrorActionPreference = 'Continue'
$here = $PSScriptRoot

python "$here\setup-hubtest.py"
if ($LASTEXITCODE -ne 0) { Write-Host 'setup failed'; exit 1 }

# load check: a load-time warning is a modal dialog, so the dry-run must exit by itself
$o = & powershell -NoProfile -ExecutionPolicy Bypass -File "$here\dump-dialog.ps1" -HubArgs '--dry-run' 2>&1
Write-Host ('load check: ' + ($o -join ' '))
if (-not (($o -join ' ') -match 'exit=0')) { Write-Host '==== load check failed ===='; exit 1 }

& powershell -NoProfile -ExecutionPolicy Bypass -File "$here\regress1.ps1" | Out-Host
$f1 = $LASTEXITCODE
& powershell -NoProfile -ExecutionPolicy Bypass -File "$here\regress2.ps1" | Out-Host
$f2 = $LASTEXITCODE
Write-Host ("`n#### total failed: part1={0} part2={1}" -f $f1, $f2)
exit ($f1 + $f2)
