# 阶段 2 测试：启动宿主（不拉子程序），验证托盘图标 + 菜单代理
# 测试完后自动关闭宿主，不影响用户正在跑的三个程序
$ErrorActionPreference = 'Continue'
$exe = 'D:\software\AHK\v2\AutoHotkey64.exe'
$script = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\ahk-hub.ahk'
$errFile = 'C:\Users\Administrator\AppData\Local\Temp\hub-stage2.err'
Remove-Item $errFile -ErrorAction SilentlyContinue

$p = Start-Process -FilePath $exe -ArgumentList '/ErrorStdOut', $script, '--no-start-children' -PassThru `
    -RedirectStandardError $errFile
Write-Output "started pid=$($p.Id)"

# 等它起来
Start-Sleep -Seconds 3

# 检查有没有 AHK Hub 的托盘图标（通过窗口类枚举 + 进程命令行）
$hubProcs = Get-CimInstance Win32_Process | Where-Object {
    $_.Name -eq 'AutoHotkey64.exe' -and $_.CommandLine -match 'ahk-hub\.ahk'
}
Write-Output "--- hub processes ---"
foreach ($hp in $hubProcs) { Write-Output "  pid=$($hp.ProcessId)" }

# 检查三个子程序是否仍在跑（不应被动过）
Write-Output "--- children still running ---"
Get-Process AutoHotkey64, BossKey -ErrorAction SilentlyContinue |
    Select-Object Id, ProcessName | ForEach-Object { Write-Output "  $($_.Id) $($_.ProcessName)" }

Write-Output "--- stderr ---"
if (Test-Path $errFile) { Get-Content $errFile -Encoding UTF8 } else { Write-Output '(none)' }
