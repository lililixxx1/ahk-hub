Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class EN {
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint c);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  public static string C(IntPtr h){var s=new StringBuilder(256);GetClassName(h,s,256);return s.ToString();}
  public static string T(IntPtr h){var s=new StringBuilder(512);GetWindowText(h,s,512);return s.ToString();}
  public static List<string> Children(IntPtr parent) {
    var list = new List<string>();
    IntPtr c = IntPtr.Zero;
    while (true) {
      c = FindWindowEx(parent, c, null, null);
      if (c == IntPtr.Zero) break;
      RECT r; GetWindowRect(c, out r);
      list.Add("  " + C(c) + " | '" + T(c) + "' | vis=" + IsWindowVisible(c)
        + " | rect=" + r.L + "," + r.T + " " + (r.R-r.L) + "x" + (r.B-r.T));
    }
    return list;
  }
}
"@

$h = [EN]::GetTopWindow([IntPtr]::Zero)
$target = [IntPtr]::Zero
while ($h -ne [IntPtr]::Zero) {
    if ([EN]::C($h) -eq 'AutoHotkeyGUI' -and [EN]::T($h) -like '*AHK Hub*') { $target = $h; break }
    $h = [EN]::GetWindow($h, 2)
}
if ($target -eq [IntPtr]::Zero) { Write-Output 'no manager window'; exit 1 }

$r = New-Object EN+RECT
[EN]::GetWindowRect($target, [ref]$r) | Out-Null
Write-Output "manager hwnd=$target rect=$($r.L),$($r.T) $($r.R-$r.L)x$($r.B-$r.T) vis=$([EN]::IsWindowVisible($target))"
Write-Output "children:"
[EN]::Children($target) | ForEach-Object { Write-Output $_ }
