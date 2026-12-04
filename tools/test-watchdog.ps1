# 看门狗受控测试：杀掉 web-monitor，观察宿主是否自动拉起（且只拉一个）
$ErrorActionPreference = 'Continue'
$log = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\ahk-hub-*.log'

# 1) 记录原始状态
$orig = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'web-monitor\.ahk' -and $_.Name -eq 'AutoHotkey64.exe' }
Write-Output "=== BEFORE: web-monitor pid = $($orig.ProcessId) ==="

if (-not $orig) { Write-Output 'FAIL: web-monitor 没在跑，无法测试'; exit 1 }
$origPid = $orig.ProcessId

# 2) 杀掉它
Stop-Process -Id $origPid -Force
Write-Output "killed pid=$origPid"
$t0 = Get-Date

# 3) 等待看门狗拉起（间隔 5s + 宽限，最多等 20s）
$found = $null
for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Seconds 1
    $now = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'web-monitor\.ahk' -and $_.Name -eq 'AutoHotkey64.exe' }
    if ($now) {
        $found = $now
        Write-Output "=== AFTER $($i+1)s: new pid = $($now.ProcessId) ==="
        Write-Output "    cmd = $($now.CommandLine)"
        break
    }
}
if (-not $found) { Write-Output "=== 20s 内未拉起（可能熔断或逻辑未生效）===" }

# 4) 再等 10s，确认没有重复拉起（#SingleInstance Force 应保证只有一个）
Start-Sleep -Seconds 10
$final = Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'web-monitor\.ahk' -and $_.Name -eq 'AutoHotkey64.exe' }
Write-Output "=== 10s later: count = $($final.Count) ==="
if ($final) { $final | ForEach-Object { Write-Output "    pid=$($_.ProcessId) cmd=$($_.CommandLine)" } }

# 5) 看日志
Write-Output "=== watchdog log ==="
$f = Get-ChildItem 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\ahk-hub-*.log' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($f) { Get-Content $f.FullName -Encoding UTF8 | Select-String -Pattern '看门狗|web-monitor|熔断|拉起|稳定期' | Select-Object -Last 12 }
