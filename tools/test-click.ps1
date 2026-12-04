# 用真实鼠标点击托盘图标验证管理页（最可靠的端到端验证）
$ErrorActionPreference = 'Continue'

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class TK {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string w);
  [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr c, string cls, string w);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint c);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindowThreadProcessId(IntPtr h, out uint p);
  public static string Cls(IntPtr h){var s=new StringBuilder(256);GetClassName(h,s,256);return s.ToString();}
  public static string Txt(IntPtr h){var s=new StringBuilder(512);GetWindowText(h,s,512);return s.ToString();}
}
"@

$hubPid = (Get-CimInstance Win32_Process | Where-Object {
    $_.Name -eq 'AutoHotkey64.exe' -and $_.CommandLine -match 'ahk-hub\.ahk'
} | Select-Object -First 1).ProcessId
if (-not $hubPid) { Write-Output 'FAIL: 宿主没在跑'; exit 1 }
Write-Output "hub pid = $hubPid"

# 读托盘按钮位置（用 TB_GETITEMRECT 太复杂，这里直接读通知区域 toolbar 的窗口矩形，
# 然后从头开始逐个点——不精确但可用于探测）
$tray = [TK]::FindWindow('Shell_TrayWnd', $null)
$notify = [TK]::FindWindowEx($tray, [IntPtr]::Zero, 'TrayNotifyWnd', $null)
$pager = [TK]::FindWindowEx($notify, [IntPtr]::Zero, 'SysPager', $null)
$tb = [TK]::FindWindowEx($pager, [IntPtr]::Zero, 'ToolbarWindow32', $null)

$r = New-Object TK+RECT
[TK]::GetWindowRect($tb, [ref]$r) | Out-Null
Write-Output "tray toolbar rect = $($r.L),$($r.T) -> $($r.R),$($r.B)"
$w = $r.R - $r.L
$h = $r.B - $r.T
Write-Output "tray area ${w}x${h}"

# 依次点击托盘区域内的每个 24px 槽位，找出能打开管理页的那个
$found = $false
for ($i = $w - 20; $i -ge 10; $i -= 24) {
    $x = $r.L + $i
    $y = $r.T + [int]($h / 2)
    [TK]::SetCursorPos($x, $y) | Out-Null
    Start-Sleep -Milliseconds 120
    [TK]::mouse_event(0x0002, 0, 0, 0, [UIntPtr]::Zero)   # LEFTDOWN
    Start-Sleep -Milliseconds 60
    [TK]::mouse_event(0x0004, 0, 0, 0, [UIntPtr]::Zero)   # LEFTUP
    Start-Sleep -Milliseconds 900

    # 检查是否出现管理页
    $h2 = [TK]::GetTopWindow([IntPtr]::Zero)
    while ($h2 -ne [IntPtr]::Zero) {
        if ([TK]::Cls($h2) -eq 'AutoHotkeyGUI' -and [TK]::IsWindowVisible($h2)) {
            $p2 = 0
            [TK]::GetWindowThreadProcessId($h2, [ref]$p2) | Out-Null
            if ($p2 -eq $hubPid) {
                $t = [TK]::Txt($h2)
                if ($t -like '*AHK Hub*') {
                    Write-Output "HIT at x=$x : GUI visible, title='$t'"
                    $found = $true
                }
            }
        }
        $h2 = [TK]::GetWindow($h2, 2)
    }
    if ($found) { break }

    # 关掉可能弹出的右键菜单
    $menu = [TK]::FindWindow('#32768', $null)
    if ($menu -ne [IntPtr]::Zero) {
        [TK]::SetCursorPos($x, $y - 200) | Out-Null
        Start-Sleep -Milliseconds 150
    }
}

if ($found) { Write-Output 'RESULT: 左键点击已打开管理页 OK' }
else { Write-Output 'RESULT: 遍历托盘未命中（可能图标在溢出区）' }
