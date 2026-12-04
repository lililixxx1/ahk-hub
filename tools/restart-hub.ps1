# Restart the live AHK Hub gracefully.
# Use after editing ahk-hub.ini or ahk-hub.ahk (the running Hub does not reload them by itself).
#   - stop  : WM_CLOSE to the Hub's main window. Children are NOT stopped; managed ones keep running and are adopted again.
#   - start : the same command line as the Run entry, created through WMI so the Hub survives this shell.
#   - verify: the new Hub is resident and its log since startup has no error. Nothing is rolled back automatically:
#             if the new Hub does not come up, the log is printed and the previous script has to be restored by hand.
param([string]$Live = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub',
      [string]$Ahk = 'D:\software\AHK\v2\AutoHotkey64.exe')

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class RH {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  public static List<IntPtr> TopForPid(uint pid) {
    var r = new List<IntPtr>();
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); if (p == pid) r.Add(h); return true; }, IntPtr.Zero);
    return r;
  }
  public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
}
"@

function Get-LiveHub {
    Get-CimInstance Win32_Process -Filter "Name='AutoHotkey64.exe'" |
        Where-Object { $_.CommandLine -match 'ahk-hub\\ahk-hub\.ahk' -and $_.CommandLine -notlike '*ahk-hub-review*' } |
        Select-Object -First 1
}
function Get-LastRunLog {
    $f = Join-Path $Live ('logs\ahk-hub-' + (Get-Date -Format 'yyyyMMdd') + '.log')
    if (-not (Test-Path $f)) { return '' }
    $t = [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8)
    $i = $t.LastIndexOf('===== AHK Hub')
    if ($i -lt 0) { return $t }
    return $t.Substring($i)
}

$old = Get-LiveHub
if ($old) {
    $main = [IntPtr]::Zero
    foreach ($w in [RH]::TopForPid([uint32]$old.ProcessId)) { if ([RH]::Cls($w) -eq 'AutoHotkey') { $main = $w } }
    if ($main -eq [IntPtr]::Zero) { Write-Host 'old Hub found but its main window is missing - nothing done.'; exit 1 }
    [RH]::PostMessage($main, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 12000 -and (Get-LiveHub)) { Start-Sleep -Milliseconds 250 }
    if (Get-LiveHub) { Write-Host 'old Hub did not exit within 12 s - not starting a second one.'; exit 1 }
    Write-Host ('old Hub {0} exited; children left running' -f $old.ProcessId)
    Start-Sleep -Milliseconds 800
} else {
    Write-Host 'no running Hub found - just starting one.'
}

$cmd = '"' + $Ahk + '" "' + (Join-Path $Live 'ahk-hub.ahk') + '" --autostart'
$rv = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $cmd; CurrentDirectory = $Live }
if ($rv.ReturnValue -ne 0) { Write-Host ('could not create the process (WMI rc {0})' -f $rv.ReturnValue); exit 1 }
Write-Host ('started pid {0}: {1}' -f $rv.ProcessId, $cmd)

$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.ElapsedMilliseconds -lt 30000 -and -not ((Get-LiveHub) -and ((Get-LastRunLog) -match 'AHK Hub 常驻中'))) { Start-Sleep -Milliseconds 250 }
Start-Sleep -Seconds 3
$log = Get-LastRunLog
if (-not ($log -match 'AHK Hub 常驻中')) {
    Write-Host '!! the new Hub did not become resident. Log since startup:'
    Write-Host $log
    $fe = Join-Path $Live 'logs\fatal-error.txt'
    if (Test-Path $fe) { Write-Host '!! fatal-error.txt:'; Write-Host ([System.IO.File]::ReadAllText($fe, [System.Text.Encoding]::UTF8)) }
    exit 2
}
if ($log -match '未捕获异常|启动失败|启动异常') { Write-Host '!! the Hub is up but its log has errors:'; exit 3 }
Write-Host 'Hub is up. Log since startup:'
foreach ($l in ($log -split "`n")) { if ($l -notmatch '^\s' -and $l.Trim()) { Write-Host ('  ' + $l.Trim()) } }
Get-CimInstance Win32_Process | Where-Object { $_.Name -like 'AutoHotkey*' -or $_.Name -eq 'BossKey.exe' } |
    ForEach-Object { Write-Host ('  {0,6} {1} | {2}' -f $_.ProcessId, $_.Name, $_.CommandLine) }
exit 0
