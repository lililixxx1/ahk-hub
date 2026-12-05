# Helper functions for driving the isolated AHK Hub test copy (dot-source it).
# SAFETY: process matching is restricted to AHK.exe / exes inside the test bed, so the shell
# that happens to mention the test path in its own command line is never touched.
$ErrorActionPreference = 'Continue'
$script:T = Join-Path $env:TEMP 'ahk-hub-review\hubtest'
$script:AHK = 'D:\software\AHK\v2\AutoHotkey64.exe'
$script:FAIL = 0
$script:CHECKS = 0       # verdicts actually given; run-all.ps1 compares it with the expected total

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class HubWin {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  public static List<IntPtr> TopForPid(uint pid) {
    var r = new List<IntPtr>();
    EnumWindows((h, l) => { uint p; GetWindowThreadProcessId(h, out p); if (p == pid) r.Add(h); return true; }, IntPtr.Zero);
    return r;
  }
  public static List<IntPtr> Children(IntPtr p) {
    var r = new List<IntPtr>();
    EnumChildWindows(p, (h, l) => { r.Add(h); return true; }, IntPtr.Zero);
    return r;
  }
  public static string Txt(IntPtr h) { var s = new StringBuilder(2048); GetWindowText(h, s, 2048); return s.ToString(); }
  public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
}
"@

function Start-Hub([string[]]$HubArgs = @(), [hashtable]$ExtraEnv = $null, [string]$Script = 'ahk-hub.ahk') {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:AHK
    $psi.Arguments = '/ErrorStdOut "' + (Join-Path $script:T $Script) + '"' + $(if ($HubArgs.Count) { ' ' + ($HubArgs -join ' ') } else { '' })
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    if ($ExtraEnv) { foreach ($k in $ExtraEnv.Keys) { $psi.EnvironmentVariables[$k] = $ExtraEnv[$k] } }
    return [System.Diagnostics.Process]::Start($psi)
}

# start AutoHotkey with an arbitrary argument string
function Start-Cmd([string]$Arguments) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:AHK
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    return [System.Diagnostics.Process]::Start($psi)
}

function Wait-Exit($p, [int]$ms = 10000) {
    if ($p -eq $null) { return @{ done = $true; code = -1 } }
    if ($p.WaitForExit($ms)) { $p.WaitForExit(); return @{ done = $true; code = $p.ExitCode } }
    return @{ done = $false; code = $null }
}

# every process that belongs to the test bed (hub, script children, test exe)
function TestBed-Procs {
    Get-CimInstance Win32_Process | Where-Object {
        (($_.Name -eq 'AutoHotkey64.exe' -or $_.Name -eq 'AutoHotkey32.exe') -and $_.CommandLine -like '*ahk-hub-review\hubtest\*') -or
        ($_.ExecutablePath -and $_.ExecutablePath -like '*ahk-hub-review\hubtest\tests\*')
    } | ForEach-Object { [pscustomobject]@{ Pid = [int]$_.ProcessId; Name = $_.Name; Cmd = $_.CommandLine; Created = $_.CreationDate } }
}

function Get-HubProc {
    TestBed-Procs | Where-Object { $_.Name -eq 'AutoHotkey64.exe' -and $_.Cmd -like '*hubtest\ahk-hub.ahk*' } | Select-Object -First 1
}

function Get-ChildProc([string]$ScriptName) {
    TestBed-Procs | Where-Object { $_.Name -eq 'AutoHotkey64.exe' -and $_.Cmd -like ('*' + $ScriptName + '*') } | Select-Object -First 1
}

function Get-HubMainHwnd([int]$HubPid) {
    foreach ($w in [HubWin]::TopForPid([uint32]$HubPid)) {
        if ([HubWin]::Cls($w) -eq 'AutoHotkey') { return $w }
    }
    return [IntPtr]::Zero
}

# graceful exit: WM_CLOSE to the hidden main window (children are left running by design)
function Close-Hub([int]$TimeoutMs = 8000) {
    $h = Get-HubProc
    if (-not $h) { return $true }
    $hwnd = Get-HubMainHwnd $h.Pid
    if ($hwnd -ne [IntPtr]::Zero) { [HubWin]::PostMessage($hwnd, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        Start-Sleep -Milliseconds 200
        if (-not (Get-HubProc)) { return $true }
    }
    return $false
}

function Stop-TestBed {
    Close-Hub 3000 | Out-Null      # hub goes gracefully first (no zombie tray icon)
    TestBed-Procs | ForEach-Object { try { Stop-Process -Id $_.Pid -Force -ErrorAction SilentlyContinue } catch {} }
    Start-Sleep -Milliseconds 600
}

function Reset-State {
    Stop-TestBed
    Remove-Item (Join-Path $script:T 'logs\*') -Force -Recurse -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $script:T 'ahk-hub-state.ini*') -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $script:T 'backup\*') -Force -Recurse -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $script:T 'tests\*-marker.txt') -Force -ErrorAction SilentlyContinue
}

function Set-Ini([hashtable]$Autostart, [int]$Migrated = 0) {
    $ini = Join-Path $script:T 'ahk-hub.ini'
    $text = [System.IO.File]::ReadAllText($ini, [System.Text.Encoding]::Unicode)
    $text = [regex]::Replace($text, '(?m)^Migrated=.*$', ('Migrated=' + $Migrated))
    foreach ($k in $Autostart.Keys) {
        $sec = [regex]::Match($text, '(?ms)^\[Program\.' + [regex]::Escape($k) + '\].*?(?=^\[|\z)')
        if (-not $sec.Success) { throw "no section $k" }
        $new = [regex]::Replace($sec.Value, '(?m)^Autostart=.*$', ('Autostart=' + $Autostart[$k]))
        $text = $text.Replace($sec.Value, $new)
    }
    [System.IO.File]::WriteAllText($ini, $text, [System.Text.Encoding]::Unicode)
}

function Get-LogText {
    $f = Get-ChildItem (Join-Path $script:T 'logs') -Filter 'ahk-hub-*.log' | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($f) { return [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) }
    return ''
}

function Get-LastRunLog {
    $t = Get-LogText
    $i = $t.LastIndexOf('===== AHK Hub')
    if ($i -lt 0) { return $t }
    return $t.Substring($i)
}

function Read-Marker([string]$Name) {
    $f = Join-Path $script:T ('tests\' + $Name)
    if (Test-Path $f) { return [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8).Trim() }
    return $null
}

# The condition is NOT declared [bool] on purpose: an argument that PowerShell cannot convert (e.g. a window handle)
# makes the whole call fail to bind, the check is then skipped without being counted, and the run still ends with
# "ALL PASS" (2026-12-05: S12's first check vanished exactly like that). $null / $false / 0 / a zero handle = false.
function Check([string]$Name, $Cond, [string]$Detail = '') {
    if ($null -eq $Cond) { $ok = $false }
    elseif ($Cond -is [bool]) { $ok = $Cond }
    elseif ($Cond -is [IntPtr]) { $ok = ($Cond -ne [IntPtr]::Zero) }
    else { $ok = [bool]$Cond }
    $script:CHECKS++
    if ($ok) { Write-Host ('PASS  ' + $Name) } else { $script:FAIL++; Write-Host ('FAIL  ' + $Name + $(if ($Detail) { '  <<< ' + $Detail } else { '' })) }
}

function Wait-Until([scriptblock]$Cond, [int]$TimeoutMs = 10000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (& $Cond) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}
