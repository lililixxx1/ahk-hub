Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class TT {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string w);
  [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr c, string cls, string w);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
}
"@

$tray = [TT]::FindWindow('Shell_TrayWnd', $null)
$notify = [TT]::FindWindowEx($tray, [IntPtr]::Zero, 'TrayNotifyWnd', $null)
$r = New-Object TT+RECT
[TT]::GetWindowRect($notify, [ref]$r) | Out-Null
Write-Output "notify area rect = $($r.L),$($r.T) -> $($r.R),$($r.B)"

$w = $r.R - $r.L
$h = $r.B - $r.T
if ($w -lt 50 -or $h -lt 20) { Write-Output 'rect too small, abort'; exit 1 }

$pad = 40
$bmp = New-Object System.Drawing.Bitmap ($w + $pad), $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.R - $w, $r.T, 0, 0, $bmp.Size)
# 放大 3 倍便于辨认
$big = New-Object System.Drawing.Bitmap ($bmp.Width * 3), ($bmp.Height * 3)
$g2 = [System.Drawing.Graphics]::FromImage($big)
$g2.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$g2.DrawImage($bmp, 0, 0, $big.Width, $big.Height)
$out = 'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\tray-icons-3x.png'
$big.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $g2.Dispose(); $bmp.Dispose(); $big.Dispose()
Write-Output "saved $out ($($big.Width)x$($big.Height))"
