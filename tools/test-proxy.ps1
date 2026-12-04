# 阶段2 代理测试（PowerShell 版：不受 AHK 菜单模态阻塞影响）
# 验证：对三个程序发 0x404 → 菜单是否弹出 → ESC 是否关闭
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
using System.Collections.Generic;
public class MP {
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string w);
  [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr p, IntPtr c, string cls, string w);
  [DllImport("user32.dll", CharSet=CharSet.Auto)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
  public static List<IntPtr> TopLevel() {
    var list = new List<IntPtr>();
    IntPtr h = GetTopWindow(IntPtr.Zero);
    while (h != IntPtr.Zero) { list.Add(h); h = GetWindow(h, 2 /*GW_HWNDNEXT*/); }
    return list;
  }
  public static string Text(IntPtr h) {
    var sb = new StringBuilder(512);
    GetWindowText(h, sb, 512);
    return sb.ToString();
  }
}
"@

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
public class PS2 {
  [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string w);
}
"@ -ReferencedAssemblies System.Windows.Forms -ErrorAction SilentlyContinue

# 找三目标的 hwnd：用 AHK 版探针输出，这里改用枚举顶层窗口 + 标题匹配
function Find-AhkWindow([string]$needle) {
    foreach ($h in [MP]::TopLevel()) {
        $cls = ''
        # 通过 GetClassName 取类名
        $sb = New-Object System.Text.StringBuilder 256
        $null = [PS2]::FindWindow('#32768', $null)  # 占位调用，保持类型加载
        $cls = Get-Cls $h
        if ($cls -eq 'AutoHotkey') {
            $t = [MP]::Text($h)
            if ($t -match [regex]::Escape($needle)) { return $h }
        }
    }
    return [IntPtr]::Zero
}

Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class GC2 {
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
}
"@

function Get-Cls($h) {
    $sb = New-Object System.Text.StringBuilder 256
    [GC2]::GetClassName($h, $sb, 256) | Out-Null
    return $sb.ToString()
}

$results = @()
$targets = @(
    @{ Needle = 'BossKey.exe';       Label = 'BossKey(新exe)' },
    @{ Needle = 'dsh-web-tray.ahk';  Label = 'dsh-web-tray' },
    @{ Needle = 'web-monitor.ahk';   Label = 'web-monitor' }
)

foreach ($t in $targets) {
    $hwnd = [IntPtr]::Zero
    foreach ($h in [MP]::TopLevel()) {
        if ((Get-Cls $h) -eq 'AutoHotkey') {
            $title = [MP]::Text($h)
            if ($title -match [regex]::Escape($t.Needle)) { $hwnd = $h; break }
        }
    }

    $label = $t.Label
    if ($hwnd -eq [IntPtr]::Zero) {
        $results += "$label : 未找到窗口"
        continue
    }

    $before = [MP]::FindWindow('#32768', $null)
    [MP]::PostMessage($hwnd, 0x404, [IntPtr]::Zero, [IntPtr]0x204) | Out-Null
    Start-Sleep -Milliseconds 40
    [MP]::PostMessage($hwnd, 0x404, [IntPtr]::Zero, [IntPtr]0x205) | Out-Null
    Start-Sleep -Milliseconds 400

    $after = [MP]::FindWindow('#32768', $null)
    $okMenu = ($after -ne [IntPtr]::Zero)
    $results += "$label (hwnd=$hwnd) : 菜单 " + $(if ($okMenu) { '已弹出 OK' } else { '未弹出 FAIL' })

    if ($okMenu) {
        [MP]::PostMessage($after, 0x100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
        Start-Sleep -Milliseconds 100
        [MP]::PostMessage($after, 0x101, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
        Start-Sleep -Milliseconds 300
        $closed = ([MP]::FindWindow('#32768', $null) -eq [IntPtr]::Zero)
        $results += "   ESC 关闭 : " + $(if ($closed) { 'OK' } else { 'FAIL 菜单残留' })
        if (-not $closed) {
            # 兜底：强制关掉，别留残留
            [MP]::PostMessage([MP]::FindWindow('#32768', $null), 0x100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
        }
    }
}

$results | ForEach-Object { Write-Output $_ }
