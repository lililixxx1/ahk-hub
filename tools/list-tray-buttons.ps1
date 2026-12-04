Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class TRAY {
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string w);
  [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr c, string cls, string w);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, StringBuilder l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindowThreadProcessId(IntPtr h, out uint pid);

  // TB_BUTTONCOUNT = 0x0418 ; TB_GETBUTTONTEXTW = 0x042B ; TB_GETBUTTON = 0x0417
  public static int ButtonCount(IntPtr toolbar) {
    return (int)SendMessage(toolbar, 0x0418, IntPtr.Zero, IntPtr.Zero);
  }
  public static string ButtonText(IntPtr toolbar, int index) {
    var sb = new StringBuilder(1024);
    var ret = SendMessage(toolbar, 0x042B, (IntPtr)index, sb);
    return sb.ToString();
  }
}
"@

function Get-TrayToolbar([string]$parentClass) {
    $parent = [TRAY]::FindWindow($parentClass, $null)
    if ($parent -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    $notify = [TRAY]::FindWindowEx($parent, [IntPtr]::Zero, 'TrayNotifyWnd', $null)
    if ($notify -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    $pager = [TRAY]::FindWindowEx($notify, [IntPtr]::Zero, 'SysPager', $null)
    if ($pager -ne [IntPtr]::Zero) {
        $tb = [TRAY]::FindWindowEx($pager, [IntPtr]::Zero, 'ToolbarWindow32', $null)
        if ($tb -ne [IntPtr]::Zero) { return $tb }
    }
    return [TRAY]::FindWindowEx($notify, [IntPtr]::Zero, 'ToolbarWindow32', $null)
}

Write-Output '=== 主托盘 ==='
$tb = Get-TrayToolbar 'Shell_TrayWnd'
Write-Output "toolbar = $tb"
if ($tb -ne [IntPtr]::Zero) {
    $n = [TRAY]::ButtonCount($tb)
    Write-Output "buttons = $n"
    for ($i = 0; $i -lt $n; $i++) {
        $txt = [TRAY]::ButtonText($tb, $i)
        Write-Output "  [$i] '$txt'"
    }
}

Write-Output ''
Write-Output '=== 溢出区 ==='
$ov = [TRAY]::FindWindow('NotifyIconOverflowWindow', $null)
$tb2 = [TRAY]::FindWindowEx($ov, [IntPtr]::Zero, 'ToolbarWindow32', $null)
Write-Output "toolbar = $tb2"
if ($tb2 -ne [IntPtr]::Zero) {
    $n2 = [TRAY]::ButtonCount($tb2)
    Write-Output "buttons = $n2"
    for ($i = 0; $i -lt $n2; $i++) {
        $txt = [TRAY]::ButtonText($tb2, $i)
        Write-Output "  [$i] '$txt'"
    }
}
