# 验证管理页：给宿主发左键托盘消息，检查 GUI 窗口是否出现
$ErrorActionPreference = 'Continue'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class HUB {
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string w);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindowThreadProcessId(IntPtr h, out uint pid);
  public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  public static string Txt(IntPtr h) { var s = new StringBuilder(512); GetWindowText(h, s, 512); return s.ToString(); }
}
"@

# 找宿主进程的 AHK 主窗口
$hubPid = (Get-CimInstance Win32_Process | Where-Object {
    $_.Name -eq 'AutoHotkey64.exe' -and $_.CommandLine -match 'ahk-hub\.ahk'
} | Select-Object -First 1).ProcessId

if (-not $hubPid) { Write-Output 'FAIL: 宿主没在跑'; exit 1 }
Write-Output "hub pid = $hubPid"

# 枚举顶层窗口找宿主主窗口（class=AutoHotkey，pid=hubPid）
$hwnd = [IntPtr]::Zero
$h = [HUB]::GetTopWindow([IntPtr]::Zero)
while ($h -ne [IntPtr]::Zero) {
    if ([HUB]::Cls($h) -eq 'AutoHotkey') {
        $p = 0
        [HUB]::GetWindowThreadProcessId($h, [ref]$p) | Out-Null
        if ($p -eq $hubPid) { $hwnd = $h; break }
    }
    $h = [HUB]::GetWindow($h, 2)
}
if ($hwnd -eq [IntPtr]::Zero) { Write-Output 'FAIL: 找不到宿主主窗口'; exit 1 }
Write-Output "hub hwnd = $hwnd"

# 发完整的左键序列（Default 项 + ClickCount=1 需要 up 事件）
[HUB]::PostMessage($hwnd, 0x404, [IntPtr]::Zero, [IntPtr]0x201) | Out-Null
Start-Sleep -Milliseconds 60
[HUB]::PostMessage($hwnd, 0x404, [IntPtr]::Zero, [IntPtr]0x202) | Out-Null
Write-Output 'posted LBUTTON sequence'
Start-Sleep -Milliseconds 1500

# 检查是不是有 AHK Hub 的管理窗口出现（class=AutoHotkeyGUI）
$found = $false
$h2 = [HUB]::GetTopWindow([IntPtr]::Zero)
while ($h2 -ne [IntPtr]::Zero) {
    $cls = [HUB]::Cls($h2)
    if ($cls -eq 'AutoHotkeyGUI') {
        $title = [HUB]::Txt($h2)
        $vis = [HUB]::IsWindowVisible($h2)
        $p2 = 0
        [HUB]::GetWindowThreadProcessId($h2, [ref]$p2) | Out-Null
        if ($p2 -eq $hubPid) {
            Write-Output "GUI: hwnd=$h2 title='$title' visible=$vis"
            if ($title -like '*AHK Hub*') { $found = $true }
        }
    }
    $h2 = [HUB]::GetWindow($h2, 2)
}

if ($found) { Write-Output 'RESULT: 管理页已打开 OK' } else { Write-Output 'RESULT: 管理页未出现 FAIL' }
