# 阶段3 测试：启动宿主（不拉子程序），验证管理页能打开、看门狗不误伤
$exe = 'D:\software\AHK\v2\AutoHotkey64.exe'
$script = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\ahk-hub.ahk'

# 先清掉旧的 hub
Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'AutoHotkey64.exe' -and $_.CommandLine -match 'ahk-hub\.ahk' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Milliseconds 500

$p = Start-Process -FilePath $exe -ArgumentList $script, '--no-start-children' -PassThru
Write-Output "hub pid=$($p.Id)"
Start-Sleep -Seconds 4

# 检查进程
$hub = Get-CimInstance Win32_Process | Where-Object { $_.Name -eq 'AutoHotkey64.exe' -and $_.CommandLine -match 'ahk-hub\.ahk' }
Write-Output "--- hub running: $($hub.ProcessId) ---"

# 检查三个子程序没被动
Get-Process AutoHotkey64, BossKey -ErrorAction SilentlyContinue |
    Select-Object Id, ProcessName | ForEach-Object { Write-Output "  child $($_.Id) $($_.ProcessName)" }

# 检查日志
$log = Get-ChildItem 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\ahk-hub-*.log' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($log) { Write-Output "--- log tail ---"; Get-Content $log.FullName -Encoding UTF8 -Tail 15 }

$fatal = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\fatal-error.txt'
if (Test-Path $fatal) { Write-Output '--- FATAL ---'; Get-Content $fatal -Encoding UTF8 }
