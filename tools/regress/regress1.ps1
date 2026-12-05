param([string]$Only = 'S2,S3,S4,S5,S6', [int]$ExpectedChecks = 0)
# Isolated regression for the revised AHK Hub (part 1): single instance, adoption, conversion, exe env, watchdog.
. "$PSScriptRoot\h.ps1"
$T = $script:T
$want = $Only.Split(',')

function Want($n) { $want -contains $n }

# ---------- S2: single instance + --no-start-children really starts nothing ----------
if (Want 'S2') {
  Write-Host "`n=== S2 single instance ==="
  Reset-State
  Set-Ini @{ ok = 0; exechild = 0; slow = 0; crash = 0 }
  $a = Start-Hub -HubArgs @('--no-start-children')
  $null = Wait-Until { Get-HubProc } 8000
  $ha = Get-HubProc
  Check 'S2 hub A running' ($ha -ne $null)
  Start-Sleep 2
  $b = Start-Hub
  $r = Wait-Exit $b 8000
  Check 'S2 second instance exits by itself' $r.done
  Check 'S2 second instance exit code 0' ($r.code -eq 0) ('code=' + $r.code)
  Start-Sleep 1
  Check 'S2 hub A still running' ((Get-HubProc).Pid -eq $ha.Pid)
  $log = Get-LogText
  Check 'S2 log: existing instance detected' ($log -match '已有 Hub 实例在运行')
  $gui = [HubWin]::TopForPid([uint32]$ha.Pid) | Where-Object { [HubWin]::Cls($_) -eq 'AutoHotkeyGUI' }
  Check 'S2 manager page opened in first instance (forwarded)' ($null -ne $gui)
  Check 'S2 --no-start-children: no watchdog, no children' (($log -match '看门狗与自启协调都不启动') -and -not ($log -match '看门狗已启动') -and -not (TestBed-Procs | Where-Object { $_.Pid -ne $ha.Pid }))
  Close-Hub | Out-Null
  Check 'S2 hub closed gracefully' (-not (Get-HubProc))
}

# ---------- S3: a running managed child is adopted after a hub restart, never restarted ----------
if (Want 'S3') {
  Write-Host "`n=== S3 adopt managed child without restart ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0 }
  Start-Hub | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  $c1 = Get-ChildProc 'tests\ok.ahk'
  Check 'S3 ok started by hub with /include' ($c1 -ne $null -and $c1.Cmd -like '*/include*tests\ok.ahk*') ($c1.Cmd)
  Start-Sleep 5
  $c1 = Get-ChildProc 'tests\ok.ahk'
  Close-Hub | Out-Null
  Start-Sleep 1
  Check 'S3 child survives hub exit' ((Get-ChildProc 'tests\ok.ahk').Pid -eq $c1.Pid)
  Start-Hub | Out-Null
  Start-Sleep 6
  $c2 = Get-ChildProc 'tests\ok.ahk'
  $log = Get-LastRunLog
  Check 'S3 managed child adopted, same PID' ($c2 -ne $null -and $c2.Pid -eq $c1.Pid) ('before=' + $c1.Pid + ' after=' + $c2.Pid)
  Check 'S3 log: already running' ($log -match ('\[ok\] 已在运行（PID ' + $c1.Pid + '）'))
  Check 'S3 log: no second start of ok' (-not ($log -match '\[ok\] 已启动'))
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S4: a wild (unmanaged) script instance is converted; config-error program is skipped ----------
if (Want 'S4') {
  Write-Host "`n=== S4 wild instance conversion ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0 }
  $w = Start-Cmd ('"' + (Join-Path $T 'tests\ok.ahk') + '"')
  Start-Sleep 2
  $wp = Get-ChildProc 'tests\ok.ahk'
  Check 'S4 wild instance running without /include' ($wp -ne $null -and $wp.Cmd -notlike '*/include*') ($wp.Cmd)
  Start-Hub | Out-Null
  $null = Wait-Until { (Get-ChildProc 'tests\ok.ahk') -and (Get-ChildProc 'tests\ok.ahk').Pid -ne $wp.Pid } 15000
  Start-Sleep 1
  $mp = Get-ChildProc 'tests\ok.ahk'
  Check 'S4 wild instance converted (new PID, with /include)' ($mp -ne $null -and $mp.Pid -ne $wp.Pid -and $mp.Cmd -like '*/include*tests\ok.ahk*') ($mp.Cmd)
  Check 'S4 old wild PID gone' (-not (TestBed-Procs | Where-Object { $_.Pid -eq $wp.Pid }))
  $log = Get-LastRunLog
  Check 'S4 log: conversion message' ($log -match '转为受管')
  Check 'S4 bad-path program not started' (-not ($log -match '\[bad\] 已启动'))
  Check 'S4 exe child (Autostart=0) not started' (-not (TestBed-Procs | Where-Object { $_.Name -eq 'ok-exe.exe' }))
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S5: exe child receives AHKMANAGED=1; Args with spaces; default work dir ----------
if (Want 'S5') {
  Write-Host "`n=== S5 exe child env + args + cwd ==="
  Reset-State
  Set-Ini @{ ok = 0; exechild = 1; slow = 0; crash = 0 }
  Start-Hub | Out-Null
  $null = Wait-Until { TestBed-Procs | Where-Object { $_.Name -eq 'ok-exe.exe' } } 15000
  Start-Sleep 1
  $m = Read-Marker 'ok-exe-marker.txt'
  Check 'S5 exe child got AHKMANAGED=1' ([string]$m).StartsWith('AHKMANAGED=[1]') ($m)
  Check 'S5 exe child hid its icon' ($m -like '*hidden=1*')
  Check 'S5 Args with spaces tokenized' ([string]$m).Contains('args=[--config][C:\有 空格\x.ini][--flag]')
  Check 'S5 default work dir = child dir' ($m -like '*cwd=*ahk-hub-review\hubtest\tests')
  $ep = TestBed-Procs | Where-Object { $_.Name -eq 'ok-exe.exe' } | Select-Object -First 1
  Close-Hub | Out-Null
  Start-Hub | Out-Null
  Start-Sleep 5
  $ep2 = TestBed-Procs | Where-Object { $_.Name -eq 'ok-exe.exe' } | Select-Object -First 1
  $log = Get-LastRunLog
  Check 'S5 running exe child adopted (not restarted)' ($ep2 -ne $null -and $ep2.Pid -eq $ep.Pid -and $log -match '\[exechild\] 已在运行') ('before=' + $ep.Pid + ' after=' + $ep2.Pid)
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S6: watchdog relaunches a killed stable child and counts the failure ----------
if (Want 'S6') {
  Write-Host "`n=== S6 watchdog relaunch ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0 }
  Start-Hub | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  Start-Sleep 9
  $c1 = Get-ChildProc 'tests\ok.ahk'
  Stop-Process -Id $c1.Pid -Force
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $ok = Wait-Until { (Get-ChildProc 'tests\ok.ahk') -and (Get-ChildProc 'tests\ok.ahk').Pid -ne $c1.Pid } 12000
  $c2 = Get-ChildProc 'tests\ok.ahk'
  Check 'S6 watchdog relaunched within 12s' ($ok -and $c2 -ne $null) ('elapsed=' + $sw.ElapsedMilliseconds)
  $log = Get-LastRunLog
  Check 'S6 log: death counted' ($log -match ('运行中退出或崩溃（PID ' + $c1.Pid))
  Check 'S6 log: relaunch message' ($log -match '看门狗已拉起')
  $sf = Join-Path $T 'ahk-hub-state.ini'
  Check 'S6 state file records 1 failure' ((Test-Path $sf) -and ((Get-Content $sf) -match 'FailLog=\d{14}'))
  Close-Hub | Out-Null
  Stop-TestBed
}

Write-Host ("`n==== part 1 result: " + $(if ($script:FAIL -eq 0) { 'ALL PASS' } else { $script:FAIL.ToString() + ' FAILED' }) + ' (' + $script:CHECKS + ' checks) ====')
if ($ExpectedChecks -gt 0 -and $script:CHECKS -ne $ExpectedChecks) {
    Write-Host ("!! only {0} of the expected {1} checks gave a verdict: a Check call did not run (look for an error above)" -f $script:CHECKS, $ExpectedChecks)
    if ($script:FAIL -eq 0) { exit 99 }      # not a FAIL count: run-all.ps1 reports it separately
}
exit $script:FAIL
