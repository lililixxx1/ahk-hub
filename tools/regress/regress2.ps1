param([string]$Only = 'S7,S8,S9,S10,S11,S12,S13,S14')
# Isolated regression for the revised AHK Hub (part 2): manager page, breaker, autostart migration/rollback (sandbox), menus.
. "$PSScriptRoot\h.ps1"
. "$PSScriptRoot\hg.ps1"
$T = $script:T
$want = $Only.Split(',')

function Want($n) { $want -contains $n }

# ---- sandbox: every registry / Startup-folder operation is redirected here by the test hooks ----
$RKEY = 'HKCU:\Software\AHKHubTest\Run'
$ENVS = @{ AHKHUB_RUN_KEY = 'HKCU\Software\AHKHubTest\Run'; AHKHUB_RUN_VALUE = 'TestHub'; AHKHUB_STARTUP_DIR = (Join-Path $T 'sandbox-startup') }
$LNK = Join-Path $T 'sandbox-startup\AhkHubTest.lnk'
$INI = Join-Path $T 'ahk-hub.ini'
$SF = Join-Path $T 'ahk-hub-state.ini'
$HUBCMD = '"' + $script:AHK + '" "' + [LvRead]::LongPath((Join-Path $T 'ahk-hub.ahk')) + '" --autostart'     # AHK reports A_ScriptFullPath with 8.3 names expanded

function Set-Legacy([string]$Prog, [string]$Value) {
    $text = [System.IO.File]::ReadAllText($INI, [System.Text.Encoding]::Unicode)
    $sec = [regex]::Match($text, '(?ms)^\[Program\.' + [regex]::Escape($Prog) + '\].*?(?=^\[|\z)')
    if (-not $sec.Success) { throw "no section $Prog" }
    $new = [regex]::Replace($sec.Value, '(?m)^LegacyAutostart=.*$', ('LegacyAutostart=' + $Value + "`r`n"))
    $text = $text.Replace($sec.Value, $new)
    [System.IO.File]::WriteAllText($INI, $text, [System.Text.Encoding]::Unicode)
}
function Seed-Legacy {
    Remove-Item 'HKCU:\Software\AHKHubTest' -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -Path $RKEY -Force | Out-Null
    Set-ItemProperty -Path $RKEY -Name 'AhkHubTestOk' -Value '"C:\old\ok.ahk" /autostart' -Type String
    Set-ItemProperty -Path $RKEY -Name 'ExpandOne' -Value '"C:\old\%USERNAME%\x.ahk"' -Type ExpandString
    Remove-Item (Join-Path $T 'sandbox-startup\*') -Force -ErrorAction SilentlyContinue
    [System.IO.File]::WriteAllText($LNK, 'dummy-lnk-bytes')
}
function BackupDirs { @(Get-ChildItem (Join-Path $T 'backup') -Directory -Filter 'autostart-*' -ErrorAction SilentlyContinue) }
function RegVal([string]$Name) { (Get-Item $RKEY).GetValue($Name, $null, 'DoNotExpandEnvironmentNames') }
function RegHas([string]$Name) { (Get-Item $RKEY).GetValueNames() -contains $Name }
function IniText { [System.IO.File]::ReadAllText($INI, [System.Text.Encoding]::Unicode) }
function Count-Of([string]$Text, [string]$Pattern) { ([regex]::Matches($Text, $Pattern)).Count }
function Close-ChildGracefully($Proc) {
    if ($Proc) {
        foreach ($w in [HubWin]::TopForPid([uint32]$Proc.Pid)) {
            if ([HubWin]::Cls($w) -eq 'AutoHotkey') { [HubWin]::PostMessage($w, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }
        }
        Start-Sleep -Milliseconds 800
    }
}
function Close-Page([IntPtr]$Gui) {
    if ($Gui -and $Gui -ne [IntPtr]::Zero) { [HubWin]::PostMessage($Gui, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }
}

# ---------- S7: manager page. 停止 must stay stopped; 启动 / 重启 work; grid is updated in place ----------
if (Want 'S7') {
  Write-Host "`n=== S7 manager page: stop stays stopped / start / restart ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0; bad = 1 }
  Start-Hub | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  Start-Sleep 9
  $hp = Get-HubProc
  $c1 = Get-ChildProc 'tests\ok.ahk'
  Check 'S7 ok running before manager actions' ($c1 -ne $null)
  $g = Open-Manager $hp.Pid
  Check 'S7 manager page opened (hidden again by the test)' ($null -ne $g -and $g -ne [IntPtr]::Zero)
  $lv = Get-Ctrl $g 'SysListView32'
  $null = Wait-Until { ([LvRead]::Rows($lv)).Count -eq 5 } 6000      # the page may still be building
  $rows = [LvRead]::Rows($lv)
  Write-Host ('      grid: ' + ($rows -join '  ##  '))
  Check 'S7 grid: 5 rows in config order' ($rows.Count -eq 5 -and $rows[0].StartsWith('OK测试 |') -and $rows[4].StartsWith('坏路径 |')) ($rows.Count)
  Check 'S7 grid: running row shows ● + PID, bad row shows config error' ($rows[0] -match ('● 运行 \| ' + $c1.Pid + ' \|') -and $rows[4] -match '✖ 配置错误 \| .*不存在') ($rows[0] + ' / ' + $rows[4])
  $lvHwnd0 = $lv
  $t0 = (Get-LogText).Length
  Select-Row $g 1 | Out-Null
  Start-Sleep -Milliseconds 400
  Check 'S7 row 1 gets focus from a click message' ([LvRead]::FocusedRow($lv) -eq 0) ([LvRead]::FocusedRow($lv))
  Click-Button $g '停止' | Out-Null
  $stopped = Wait-Until { -not (TestBed-Procs | Where-Object { $_.Pid -eq $c1.Pid }) } 8000
  Check 'S7 停止: child exited' $stopped
  Start-Sleep 12
  Check 'S7 停止: NOT relaunched by the watchdog within 12s' (-not (Get-ChildProc 'tests\ok.ahk'))
  $log = (Get-LogText).Substring($t0)
  Check 'S7 log: WM_CLOSE then clean exit' ($log -match '\[ok\] 已发送 WM_CLOSE' -and $log -match '\[ok\] 已正常退出')
  Check 'S7 log: no watchdog relaunch after the stop' (-not ($log -match '\[ok\] 看门狗已拉起'))
  $rows = [LvRead]::Rows($lv)
  Check 'S7 grid after stop: ○ 已停（不自动拉起）' ($rows[0] -match '^OK测试 \| ○ 已停（不自动拉起） \|  \| ') ($rows[0])
  Click-Button $g '启动' | Out-Null
  $null = Wait-Until { (Get-ChildProc 'tests\ok.ahk') -and (Get-ChildProc 'tests\ok.ahk').Pid -ne $c1.Pid } 10000
  $c2 = Get-ChildProc 'tests\ok.ahk'
  Check 'S7 启动: started again as managed (/include)' ($c2 -ne $null -and $c2.Cmd -like '*/include*') ($c2.Cmd)
  Start-Sleep 7
  Click-Button $g '重启' | Out-Null
  $null = Wait-Until { (Get-ChildProc 'tests\ok.ahk') -and (Get-ChildProc 'tests\ok.ahk').Pid -ne $c2.Pid } 12000
  $c3 = Get-ChildProc 'tests\ok.ahk'
  Check 'S7 重启: old PID gone, new PID up' ($c3 -ne $null -and $c3.Pid -ne $c2.Pid -and -not (TestBed-Procs | Where-Object { $_.Pid -eq $c2.Pid }))
  Check 'S7 exactly one ok instance' (@(TestBed-Procs | Where-Object { $_.Name -eq 'AutoHotkey64.exe' -and $_.Cmd -like '*tests\ok.ahk*' }).Count -eq 1)
  Check 'S7 ListView control not recreated during all this' ((Get-Ctrl $g 'SysListView32') -eq $lvHwnd0)
  $log = (Get-LogText).Substring($t0)
  Check 'S7 log: no runtime error during manager actions' (-not ($log -match '未捕获异常'))
  Close-Page $g
  Start-Sleep -Milliseconds 700
  Check 'S7 closing the page does not kill the hub' ((Get-HubProc).Pid -eq $hp.Pid)
  Check 'S7 page is hidden, not destroyed' ((-not [HubWin]::IsWindowVisible($g)) -and ($g -ne [IntPtr]::Zero))
  $g2 = Open-Manager $hp.Pid
  Check 'S7 page reopens (same window)' ($g2 -eq $g)
  Close-Page $g
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S8: crash loop trips; trip survives a hub restart; auto-release after the window; manual reset ----------
if (Want 'S8') {
  Write-Host "`n=== S8 crash loop -> trip -> survives hub restart -> auto-release / manual reset ==="
  Reset-State
  Set-Ini @{ ok = 0; exechild = 0; slow = 0; crash = 1; bad = 1 }
  Start-Hub | Out-Null
  $trip = Wait-Until { (Get-LastRunLog) -match '\[crash\] 熔断触发' } 45000
  Check 'S8 crash loop trips the breaker' $trip
  $n1 = Count-Of (Get-LastRunLog) '\[crash\] 已启动 PID='
  Check 'S8 exactly BreakerCount starts before the trip (3)' ($n1 -eq 3) ('starts=' + $n1)
  Start-Sleep 8
  $log = Get-LastRunLog
  Check 'S8 no further attempts while tripped' ((Count-Of $log '\[crash\] 已启动 PID=') -eq 3)
  Check 'S8 every death was counted' ((Count-Of $log '\[crash\] .+，\d+s 窗口内第 \d+ 次失败') -eq 3)
  Check 'S8 state file: Tripped=1' ((Test-Path $SF) -and ([System.IO.File]::ReadAllText($SF) -match '(?s)\[Breaker\.crash\].*?Tripped=1'))
  Close-Hub | Out-Null
  Start-Hub | Out-Null
  Start-Sleep 10
  $log = Get-LastRunLog
  Check 'S8 after hub restart: trip restored from the state file' ($log -match '\[crash\] 从状态文件恢复熔断标记')
  Check 'S8 after hub restart: not started, not running' (-not ($log -match '\[crash\] 已启动') -and -not (Get-ChildProc 'tests\crash.ahk'))
  Close-Hub | Out-Null
  # the window has passed (state file doctored): the breaker must release itself and try again
  $gbk = [System.Text.Encoding]::GetEncoding(936)
  $st = [System.IO.File]::ReadAllText($SF, $gbk)
  $st = [regex]::Replace($st, '(?m)^FailLog=.*$', 'FailLog=20200101000000|20200101000001|20200101000002')
  [System.IO.File]::WriteAllText($SF, $st, $gbk)
  Start-Hub | Out-Null
  $rel = Wait-Until { (Get-LastRunLog) -match '熔断窗口已过' } 20000
  Check 'S8 expired window auto-releases the breaker' $rel
  $null = Wait-Until { (Get-LastRunLog) -match '\[crash\] 已启动 PID=' } 6000
  Check 'S8 after release: started again' ((Get-LastRunLog) -match '\[crash\] 已启动 PID=')
  $t1 = (Get-LogText).Length
  $trip2 = Wait-Until { ((Get-LogText).Substring($t1)) -match '\[crash\] 熔断触发' } 45000
  Check 'S8 second episode trips again (still bounded to 3 starts)' ($trip2 -and (Count-Of (Get-LastRunLog) '\[crash\] 已启动 PID=') -eq 3)
  $hp = Get-HubProc
  $g = Open-Manager $hp.Pid
  $lv = Get-Ctrl $g 'SysListView32'
  $rows = [LvRead]::Rows($lv)
  Write-Host ('      grid: ' + ($rows[3]))
  Check 'S8 grid: crash row shows ⚠ 熔断 + reason' ($rows[3] -match '^崩溃测试 \| ⚠ 熔断 \|  \| .*熔断原因：') ($rows[3])
  Select-Row $g 4 | Out-Null
  Start-Sleep -Milliseconds 400
  Check 'S8 crash row selected' ([LvRead]::FocusedRow($lv) -eq 3) ([LvRead]::FocusedRow($lv))
  Click-Button $g '重置熔断' | Out-Null
  $reset = Wait-Until { (Get-LastRunLog) -match '\[crash\] 熔断已重置' } 5000
  Check 'S8 manager 重置熔断 clears the trip' $reset
  $again = Wait-Until { (Count-Of (Get-LastRunLog) '\[crash\] 已启动 PID=') -ge 4 } 12000
  Check 'S8 after reset the watchdog resumes relaunching' $again
  Close-Page $g
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S9: dies after the startup grace but before StableSec -> must still trip ----------
if (Want 'S9') {
  Write-Host "`n=== S9 slow crash (dies at 5s; grace 3s, stable 6s) still trips ==="
  Reset-State
  Set-Ini @{ ok = 0; exechild = 0; slow = 1; crash = 0; bad = 1 }
  Start-Hub | Out-Null
  $trip = Wait-Until { (Get-LastRunLog) -match '\[slow\] 熔断触发' } 60000
  Check 'S9 slow crash loop trips the breaker' $trip
  $log = Get-LastRunLog
  Check 'S9 a death inside the stable period was counted' ($log -match '\[slow\] 稳定期内崩溃（未满 6s）（PID \d+），\d+s 窗口内第 \d+ 次失败')
  Check 'S9 exactly 3 starts (no unbounded crash loop)' ((Count-Of $log '\[slow\] 已启动 PID=') -eq 3)
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S10: migration / rollback transaction in a sandbox Run key + Startup folder ----------
if (Want 'S10') {
  Write-Host "`n=== S10 autostart migration / rollback (sandbox registry) ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 1; crash = 1; bad = 1 } -Migrated 0
  Set-Legacy 'slow' 'Run:ExpandOne'
  Seed-Legacy
  # (a) first migration
  Start-Hub -HubArgs @('--autostart','--no-start-children') -ExtraEnv $ENVS | Out-Null
  Start-Sleep 4
  Check 'S10a Run legacy (REG_SZ) removed' (-not (RegHas 'AhkHubTestOk'))
  Check 'S10a Run legacy (REG_EXPAND_SZ) removed' (-not (RegHas 'ExpandOne'))
  Check 'S10a Startup-folder legacy removed' (-not (Test-Path $LNK))
  Check 'S10a Hub autostart written with --autostart' ((RegVal 'TestHub') -eq $HUBCMD) (RegVal 'TestHub')
  $dirs = BackupDirs
  Check 'S10a exactly one backup dir' ($dirs.Count -eq 1) ($dirs.Count)
  $b1 = ($dirs | Sort-Object Name | Select-Object -Last 1).FullName
  $t1 = [System.IO.File]::ReadAllText((Join-Path $b1 'run-AhkHubTestOk.json'))
  Check 'S10a backup records kind + value' ($t1 -match 'Kind=REG_SZ' -and $t1.Contains('Value="C:\old\ok.ahk" /autostart')) ($t1)
  $t2 = [System.IO.File]::ReadAllText((Join-Path $b1 'run-ExpandOne.json'))
  Check 'S10a backup keeps REG_EXPAND_SZ raw (unexpanded)' ($t2 -match 'Kind=REG_EXPAND_SZ' -and $t2.Contains('%USERNAME%')) ($t2)
  Check 'S10a lnk backed up byte-for-byte' ([System.IO.File]::ReadAllText((Join-Path $b1 'startup-AhkHubTest.lnk')) -eq 'dummy-lnk-bytes')
  Check 'S10a Migrated=1 written' ((IniText) -match 'Migrated=1')
  $log = Get-LastRunLog
  Check 'S10a log: migration done' ($log -match '自启迁移完成')
  Check 'S10a children not started (--no-start-children)' (-not (TestBed-Procs | Where-Object { $_.Cmd -like '*tests\*' }))
  Close-Hub | Out-Null
  # (b) second --autostart start is a no-op
  Start-Hub -HubArgs @('--autostart','--no-start-children') -ExtraEnv $ENVS | Out-Null
  Start-Sleep 3
  $log = Get-LastRunLog
  Check 'S10b second --autostart start: migration skipped' ($log -match '自启迁移：已完成')
  Check 'S10b no extra backup dir' ((BackupDirs).Count -eq 1)
  # (c) CLI restore refused while the hub runs
  $r0 = Start-Hub -HubArgs @('--restore-autostart') -ExtraEnv $ENVS
  $answered = Click-DialogButton $r0.Id '确定'
  $rr = Wait-Exit $r0 8000
  Check 'S10c CLI --restore-autostart refused while hub running (exit 2)' ($answered -and $rr.done -and $rr.code -eq 2) ('answered=' + $answered + ' code=' + $rr.code)
  Check 'S10c nothing changed by the refused call' ((RegHas 'TestHub') -and -not (RegHas 'AhkHubTestOk'))
  Check 'S10c refusal is logged' ((Get-LogText) -match '--restore-autostart 被拒绝：Hub 正在运行')
  Close-Hub | Out-Null
  # (d) CLI restore with the hub stopped
  $r1 = Start-Hub -HubArgs @('--restore-autostart') -ExtraEnv $ENVS
  $r1r = Wait-Exit $r1 12000
  Check 'S10d restore exit code 0' ($r1r.done -and $r1r.code -eq 0) ('code=' + $r1r.code)
  Check 'S10d REG_SZ legacy restored' ((RegVal 'AhkHubTestOk') -eq '"C:\old\ok.ahk" /autostart') (RegVal 'AhkHubTestOk')
  $kind = (Get-Item $RKEY).GetValueKind('ExpandOne')
  Check 'S10d REG_EXPAND_SZ legacy restored with its type' ((RegVal 'ExpandOne') -eq '"C:\old\%USERNAME%\x.ahk"' -and $kind -eq 'ExpandString') ($kind)
  Check 'S10d Hub autostart removed' (-not (RegHas 'TestHub'))
  Check 'S10d lnk restored' ([System.IO.File]::ReadAllText($LNK) -eq 'dummy-lnk-bytes')
  Check 'S10d Migrated reset to 0' ((IniText) -match 'Migrated=0')
  # (e) migration works again after a rollback
  Start-Hub -HubArgs @('--autostart','--no-start-children') -ExtraEnv $ENVS | Out-Null
  Start-Sleep 3
  Check 'S10e re-migration after rollback' ((RegHas 'TestHub') -and -not (RegHas 'AhkHubTestOk') -and (BackupDirs).Count -eq 2 -and (IniText) -match 'Migrated=1')
  Close-Hub | Out-Null
  # (f) fresh machine: no legacy entries at all
  Remove-ItemProperty -Path $RKEY -Name 'AhkHubTestOk','ExpandOne' -ErrorAction SilentlyContinue
  Remove-Item $LNK -Force -ErrorAction SilentlyContinue
  Remove-ItemProperty -Path $RKEY -Name 'TestHub' -ErrorAction SilentlyContinue
  Set-Ini @{ ok = 1 } -Migrated 0
  Start-Hub -HubArgs @('--autostart','--no-start-children') -ExtraEnv $ENVS | Out-Null
  Start-Sleep 3
  Check 'S10f fresh machine: Hub autostart still written' (RegHas 'TestHub')
  Check 'S10f no empty backup dir created' ((BackupDirs).Count -eq 2)
  Close-Hub | Out-Null
  # (g) newest backup dir has a gap; an older one is in the legacy JSON format; one program has no backup at all
  $sorted = @(BackupDirs | Sort-Object Name)
  $newest = $sorted[-1].FullName
  Remove-Item (Join-Path $newest 'run-AhkHubTestOk.json') -Force
  Get-ChildItem (Join-Path $T 'backup') -Recurse -Filter 'startup-AhkHubTest.lnk' | Remove-Item -Force
  $old = Join-Path $T 'backup\autostart-20000101-000000'
  New-Item -ItemType Directory -Path $old -Force | Out-Null
  $json = @'
{
    "Name":  "AhkHubTestOk",
    "Kind":  "String",
    "Value":  "\"C:\\old\\ok.ahk\" /autostart"
}
'@
  [System.IO.File]::WriteAllText((Join-Path $old 'run-AhkHubTestOk.json'), $json, (New-Object System.Text.UTF8Encoding $true))
  $r2 = Start-Hub -HubArgs @('--restore-autostart') -ExtraEnv $ENVS
  $r2r = Wait-Exit $r2 12000
  Check 'S10g restore exit 0 despite the gap' ($r2r.done -and $r2r.code -eq 0) ('code=' + $r2r.code)
  Check 'S10g value read from an older, JSON-format backup' ((RegVal 'AhkHubTestOk') -eq '"C:\old\ok.ahk" /autostart') (RegVal 'AhkHubTestOk')
  Check 'S10g program without any backup: reported, not fatal' ((Get-LogText) -match '恢复自启：crash 没有可用备份')
  Check 'S10g Hub autostart removed' (-not (RegHas 'TestHub'))
  Remove-Item 'HKCU:\Software\AHKHubTest' -Recurse -Force -ErrorAction SilentlyContinue
  Stop-TestBed
}

# ---------- S11: one-click rollback from the manager page ----------
if (Want 'S11') {
  Write-Host "`n=== S11 manager one-click rollback ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0; bad = 1 } -Migrated 0
  Seed-Legacy
  Start-Hub -HubArgs @('--autostart','--no-start-children') -ExtraEnv $ENVS | Out-Null
  Start-Sleep 3
  Close-Hub | Out-Null
  Check 'S11 precondition: migrated' ((RegHas 'TestHub') -and (IniText) -match 'Migrated=1')
  Start-Hub -ExtraEnv $ENVS | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  Start-Sleep 7
  $hp = Get-HubProc
  $g = Open-Manager $hp.Pid
  Select-Row $g 1 | Out-Null
  Start-Sleep -Milliseconds 400
  Click-Button $g '恢复原自启' | Out-Null
  $null = Wait-Until { Get-DialogForPid $hp.Pid } 6000
  $dt = Get-DialogText $hp.Pid
  Check 'S11 confirmation dialog shown' ($dt -match '恢复 Hub 接管前的开机自启') ($dt)
  Check 'S11 answer No keeps everything as is' $(if ($dt) { Answer-Dialog $hp.Pid 7 | Out-Null; Start-Sleep -Milliseconds 800; (Get-HubProc).Pid -eq $hp.Pid -and (RegHas 'TestHub') } else { $false })
  Click-Button $g '恢复原自启' | Out-Null
  $null = Wait-Until { Get-DialogForPid $hp.Pid } 6000
  Answer-Dialog $hp.Pid 6 | Out-Null
  $gone = Wait-Until { -not (Get-HubProc) } 15000
  Check 'S11 hub exited after rollback (Yes)' $gone
  Start-Sleep 2
  $ok = Get-ChildProc 'tests\ok.ahk'
  Check 'S11 child relaunched the original way (no /include)' ($ok -ne $null -and $ok.Cmd -notlike '*/include*') ($ok.Cmd)
  Check 'S11 exactly one child instance' (@(TestBed-Procs).Count -eq 1)
  Check 'S11 legacy autostart restored' ((RegVal 'AhkHubTestOk') -eq '"C:\old\ok.ahk" /autostart')
  Check 'S11 lnk restored' ([System.IO.File]::ReadAllText($LNK) -eq 'dummy-lnk-bytes')
  Check 'S11 Hub autostart removed' (-not (RegHas 'TestHub'))
  Check 'S11 Migrated=0' ((IniText) -match 'Migrated=0')
  Check 'S11 log: rollback done' ((Get-LastRunLog) -match '回滚完成，Hub 退出')
  Close-ChildGracefully $ok
  Remove-Item 'HKCU:\Software\AHKHubTest' -Recurse -Force -ErrorAction SilentlyContinue
  Stop-TestBed
}

# ---------- S12: proxied native menu; autostart reconcile fires right after the menu closes ----------
if (Want 'S12') {
  Write-Host "`n=== S12 proxied menu, then autostart reconcile right after it closes ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0; bad = 1 } -Migrated 0
  Seed-Legacy
  Start-Hub -HubArgs @('--autostart','--no-start-children') -ExtraEnv $ENVS | Out-Null
  Start-Sleep 3
  Close-Hub | Out-Null
  Start-Hub -ExtraEnv $ENVS | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  Start-Sleep 7
  Set-ItemProperty -Path $RKEY -Name 'AhkHubTestOk' -Value '"C:\new\ok.ahk" --newer' -Type String     # pretend the child re-created it, with a NEWER value than the first migration backed up
  $hp = Get-HubProc
  $okc = Get-ChildProc 'tests\ok.ahk'
  $g = Open-Manager $hp.Pid
  Select-Row $g 1 | Out-Null
  Start-Sleep -Milliseconds 400
  $t0 = (Get-LogText).Length
  Click-Button $g '弹它的菜单' | Out-Null
  $appeared = Wait-Until { Get-MenuForPid $okc.Pid } 5000
  Check 'S12 proxied native menu appeared (owned by the child)' $appeared
  $m = Get-MenuForPid $okc.Pid
  if ($m) { Write-Host ('      child menu items: ' + (([LvRead]::MenuItems($m)) -join ' / ')) }
  Start-Sleep -Milliseconds 1200
  Check 'S12 legacy entry untouched while the menu is open' (RegHas 'AhkHubTestOk')
  if ($m) { Close-Menu $m }
  $rel = Wait-Until { ((Get-LogText).Substring($t0)) -match '协调：检测到 ok 重建了自己的自启项' } 8000
  Check 'S12 reconcile ran right after the menu closed' $rel
  Check 'S12 re-created legacy entry removed' (-not (RegHas 'AhkHubTestOk'))
  $bk = @(Get-ChildItem (Join-Path $T 'backup') -Recurse -Filter 'run-AhkHubTestOk.json' | Sort-Object FullName)
  $newestTxt = [System.IO.File]::ReadAllText($bk[-1].FullName)
  Check 'S12 reconcile backed up the re-created value before removing it' ($bk.Count -eq 2 -and $newestTxt.Contains('Value="C:\new\ok.ahk" --newer')) ($bk.Count.ToString() + ' backups; newest: ' + $newestTxt)
  $log = (Get-LogText).Substring($t0)
  Check 'S12 no runtime error' (-not ($log -match '未捕获异常'))
  Check 'S12 hub still alive, menu closed' (((Get-HubProc).Pid -eq $hp.Pid) -and -not (Get-MenuForPid $okc.Pid))
  Close-Page $g
  Close-Hub | Out-Null
  # rollback gives back the value that was actually taken away (the newer one), not the one from the first migration
  $r3 = Start-Hub -HubArgs @('--restore-autostart') -ExtraEnv $ENVS
  $null = Wait-Exit $r3 12000
  Check 'S12 rollback restores the value the reconcile took away' ((RegVal 'AhkHubTestOk') -eq '"C:\new\ok.ahk" --newer') (RegVal 'AhkHubTestOk')
  Remove-Item 'HKCU:\Software\AHKHubTest' -Recurse -Force -ErrorAction SilentlyContinue
  Stop-TestBed
}

# ---------- S13: tray right-click rebuilds the menu with live dots; 全部停止 keeps everything stopped ----------
if (Want 'S13') {
  Write-Host "`n=== S13 tray menu: rebuilt on right-click; 全部停止 / 全部启动 ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0 }
  Start-Hub | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  Start-Sleep 9
  $hp = Get-HubProc
  $main = Get-HubMainHwnd $hp.Pid
  [HubWin]::PostMessage($main, 0x404, [IntPtr]::Zero, [IntPtr]0x204) | Out-Null
  [HubWin]::PostMessage($main, 0x404, [IntPtr]::Zero, [IntPtr]0x205) | Out-Null
  $null = Wait-Until { Get-MenuForPid $hp.Pid } 5000
  $m = Get-MenuForPid $hp.Pid
  Check 'S13 tray menu opened after right-click' ($null -ne $m)
  $items = @()
  if ($m) { $items = [LvRead]::MenuItems($m); $idStop = [LvRead]::MenuItemId($m, '全部停止'); $idStart = [LvRead]::MenuItemId($m, '全部启动') }
  Write-Host ('      tray menu: ' + ($items -join ' / '))
  Check 'S13 menu lists programs with live dots' (($items -contains '●  OK测试') -and ($items -contains '○  EXE测试') -and ($items -contains '✖  坏路径')) 
  Check 'S13 menu lists the commands' (($items -contains '全部停止') -and ($items -contains '全部启动') -and ($items -contains '管理页面') -and ($items -contains '退出'))
  if ($m) { Close-Menu $m }
  $null = Wait-Until { -not (Get-MenuForPid $hp.Pid) } 4000
  Check 'S13 menu closed again, hub alive' (((Get-HubProc).Pid -eq $hp.Pid) -and -not (Get-MenuForPid $hp.Pid))
  Check 'S13 log: no menu refresh error' (-not ((Get-LastRunLog) -match '刷新托盘菜单失败|未捕获异常'))
  $t0 = (Get-LogText).Length
  [HubWin]::PostMessage($main, 0x0111, [IntPtr]([int]$idStop), [IntPtr]::Zero) | Out-Null
  $stopped = Wait-Until { -not (Get-ChildProc 'tests\ok.ahk') } 8000
  Check 'S13 全部停止 stops the child' $stopped
  Start-Sleep 12
  Check 'S13 全部停止: nothing relaunched within 12s' (-not (TestBed-Procs | Where-Object { $_.Pid -ne $hp.Pid }))
  # the menu is rebuilt on every right-click, so item ids must be read again; this also checks the live dots
  [HubWin]::PostMessage($main, 0x404, [IntPtr]::Zero, [IntPtr]0x204) | Out-Null
  [HubWin]::PostMessage($main, 0x404, [IntPtr]::Zero, [IntPtr]0x205) | Out-Null
  $null = Wait-Until { Get-MenuForPid $hp.Pid } 5000
  $m2 = Get-MenuForPid $hp.Pid
  $items2 = @()
  if ($m2) { $items2 = [LvRead]::MenuItems($m2); $idStart = [LvRead]::MenuItemId($m2, '全部启动') }
  Write-Host ('      tray menu after 全部停止: ' + (($items2 | Select-Object -First 5) -join ' / '))
  Check 'S13 tray menu rebuilt with live dots (ok is ○ now)' ($items2 -contains '○  OK测试')
  if ($m2) { Close-Menu $m2 }
  $null = Wait-Until { -not (Get-MenuForPid $hp.Pid) } 4000
  [HubWin]::PostMessage($main, 0x0111, [IntPtr]([int]$idStart), [IntPtr]::Zero) | Out-Null
  $started = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 10000
  Check 'S13 全部启动 starts it again (managed)' ($started -and (Get-ChildProc 'tests\ok.ahk').Cmd -like '*/include*')
  $log = (Get-LogText).Substring($t0)
  Check 'S13 log: no runtime error during menu commands' (-not ($log -match '未捕获异常'))
  Close-Hub | Out-Null
  Stop-TestBed
}

# ---------- S14: real right-click sequence (down + up) never shows a half-built menu ----------
if (Want 'S14') {
  Write-Host "`n=== S14 tray menu opened by a real right-click sequence, 12 times ==="
  Reset-State
  Set-Ini @{ ok = 1; exechild = 0; slow = 0; crash = 0 }
  Start-Hub | Out-Null
  $null = Wait-Until { Get-ChildProc 'tests\ok.ahk' } 15000
  Start-Sleep 9
  $hp = Get-HubProc
  $main = Get-HubMainHwnd $hp.Pid
  $full = 0; $opened = 0; $counts = @()
  for ($round = 1; $round -le 12; $round++) {
    [HubWin]::PostMessage($main, 0x404, [IntPtr]::Zero, [IntPtr]0x204) | Out-Null
    [HubWin]::PostMessage($main, 0x404, [IntPtr]::Zero, [IntPtr]0x205) | Out-Null
    $null = Wait-Until { Get-MenuForPid $hp.Pid } 5000
    $m = Get-MenuForPid $hp.Pid
    if ($m) {
      $opened++
      $items = @([LvRead]::MenuItems($m))
      $counts += $items.Count
      if ($items.Count -eq 19 -and ($items -contains '●  OK测试')) { $full++ }
      Close-Menu $m
      $null = Wait-Until { -not (Get-MenuForPid $hp.Pid) } 4000
    }
    Start-Sleep -Milliseconds 1200
  }
  Write-Host ('      item counts per round: ' + ($counts -join ','))
  Check 'S14 menu appeared every time' ($opened -eq 12) ('opened=' + $opened)
  Check 'S14 menu was complete every time (19 items)' ($full -eq 12) ('full=' + $full)
  Check 'S14 hub alive, no menu left open' (((Get-HubProc).Pid -eq $hp.Pid) -and -not (Get-MenuForPid $hp.Pid))
  Check 'S14 log: no menu refresh error' (-not ((Get-LogText) -match '刷新托盘菜单失败|未捕获异常'))
  Close-Hub | Out-Null
  Stop-TestBed
}

Write-Host ("`n==== part 2 result: " + $(if ($script:FAIL -eq 0) { 'ALL PASS' } else { $script:FAIL.ToString() + ' FAILED' }) + ' ====')
exit $script:FAIL
