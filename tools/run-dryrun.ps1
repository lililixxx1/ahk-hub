# 直接跑 dry-run，不走 /Validate（本机 /Validate 会被加载期 Warning 挂死）
$ErrorActionPreference = 'Continue'
$exe = 'D:\software\AHK\v2\AutoHotkey64.exe'
$script = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\ahk-hub.ahk'
$errFile = 'C:\Users\Administrator\AppData\Local\Temp\hub-run.err'
$outFile = 'C:\Users\Administrator\AppData\Local\Temp\hub-run.out'
Remove-Item $errFile, $outFile -ErrorAction SilentlyContinue

$p = Start-Process -FilePath $exe -ArgumentList '/ErrorStdOut', $script, '--dry-run' -PassThru -NoNewWindow -Wait `
    -RedirectStandardError $errFile -RedirectStandardOutput $outFile -ErrorAction SilentlyContinue

Write-Output ('exit=' + $p.ExitCode)
Write-Output '--- stderr ---'
if (Test-Path $errFile) { Get-Content $errFile -Encoding UTF8 } else { Write-Output '(empty)' }
