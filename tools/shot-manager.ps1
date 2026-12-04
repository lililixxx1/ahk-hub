Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class MG {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint c);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  public static string C(IntPtr h){var s=new StringBuilder(256);GetClassName(h,s,256);return s.ToString();}
  public static string T(IntPtr h){var s=new StringBuilder(512);GetWindowText(h,s,512);return s.ToString();}
}
"@

$target = [IntPtr]::Zero
$h = [MG]::GetTopWindow([IntPtr]::Zero)
while ($h -ne [IntPtr]::Zero) {
    if ([MG]::C($h) -eq 'AutoHotkeyGUI' -and [MG]::T($h) -like '*AHK Hub*' -and [MG]::IsWindowVisible($h)) {
        $target = $h; break
    }
    $h = [MG]::GetWindow($h, 2)
}
if ($target -eq [IntPtr]::Zero) { Write-Output 'no visible manager window'; exit 1 }

[MG]::SetForegroundWindow($target) | Out-Null
Start-Sleep -Milliseconds 250
$r = New-Object MG+RECT
[MG]::GetWindowRect($target, [ref]$r) | Out-Null
$w = $r.R - $r.L
$hh = $r.B - $r.T
Write-Output "manager rect = $($r.L),$($r.T) ${w}x${hh}"

$bmp = New-Object System.Drawing.Bitmap $w, $hh
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size)
$out = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\manager-shot.png'
$bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Write-Output "saved $out"
