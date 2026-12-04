Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class TZ {
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern IntPtr FindWindow(string c, string w);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr after, string cls, string title);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageW(IntPtr h, int m, IntPtr w, StringBuilder l);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);

  public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
  public static string Txt(IntPtr h) { var s = new StringBuilder(512); GetWindowText(h, s, 512); return s.ToString(); }

  public static List<IntPtr> FindAll(IntPtr parent, string cls) {
    var list = new List<IntPtr>();
    IntPtr c = IntPtr.Zero;
    while (true) {
      c = FindWindowEx(parent, c, cls, null);
      if (c == IntPtr.Zero) break;
      list.Add(c);
    }
    return list;
  }
  public static int Count(IntPtr tb) { return (int)SendMessage(tb, 0x0418, IntPtr.Zero, IntPtr.Zero); }
  public static string Text(IntPtr tb, int i) {
    var sb = new StringBuilder(2048);
    SendMessageW(tb, 0x042B, (IntPtr)i, sb);
    return sb.ToString();
  }
}
"@

$tray = [TZ]::FindWindow('Shell_TrayWnd', $null)
Write-Output "Shell_TrayWnd = $tray"

# 递归找所有 ToolbarWindow32
function Walk([IntPtr]$parent, [int]$depth) {
    if ($depth -gt 4) { return }
    $children = [TZ]::FindAll($parent, $null)
    foreach ($c in $children) {
        $cls = [TZ]::Cls($c)
        $txt = [TZ]::Txt($c)
        if ($cls -eq 'ToolbarWindow32') {
            $n = [TZ]::Count($c)
            Write-Output ""
            Write-Output "FOUND ToolbarWindow32 hwnd=$c title='$txt' buttons=$n"
            for ($i = 0; $i -lt $n; $i++) {
                Write-Output "    [$i] '$([TZ]::Text($c, $i))'"
            }
        }
        Walk $c ($depth + 1)
    }
}

Walk $tray 0

Write-Output ""
Write-Output "=== 溢出区 ==="
$ov = [TZ]::FindWindow('NotifyIconOverflowWindow', $null)
Write-Output "NotifyIconOverflowWindow = $ov"
if ($ov -ne [IntPtr]::Zero) {
    Walk $ov 0
}
