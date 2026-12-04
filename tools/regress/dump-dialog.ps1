param([string[]]$HubArgs = @('--dry-run'), [int]$WaitMs = 3000)
# Start the test hub WITHOUT hiding, then dump any dialog it shows (load-time warnings are dialogs) and kill it.
. "$PSScriptRoot\h.ps1"
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class DlgDump {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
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
$argList = '/ErrorStdOut "' + (Join-Path $script:T 'ahk-hub.ahk') + '"' + $(if ($HubArgs.Count) { ' ' + ($HubArgs -join ' ') } else { '' })
$p = Start-Process -FilePath $script:AHK -ArgumentList $argList -PassThru
$exited = $p.WaitForExit($WaitMs)
if ($exited) { 'exit=' + $p.ExitCode } else {
  'still running pid=' + $p.Id + ' -> dumping windows'
  foreach ($w in [DlgDump]::TopForPid([uint32]$p.Id)) {
    'TOP hwnd=' + $w + ' class=' + [DlgDump]::Cls($w) + ' visible=' + [DlgDump]::IsWindowVisible($w) + " title='" + [DlgDump]::Txt($w) + "'"
    foreach ($c in [DlgDump]::Children($w)) {
      $t = [DlgDump]::Txt($c)
      if ($t) { '    child class=' + [DlgDump]::Cls($c) + " text='" + $t + "'" }
    }
    try {
      Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
      $root = [System.Windows.Automation.AutomationElement]::FromHandle($w)
      $all = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
      foreach ($e in $all) {
        if ($e.Current.ControlType.ProgrammaticName -eq 'ControlType.Document') {
          $tp = $e.GetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern)
          '    ---- dialog text ----'
          $tp.DocumentRange.GetText(-1)
          '    ---------------------'
        }
      }
    } catch { '    uia failed: ' + $_.Exception.Message }
  }
  Stop-Process -Id $p.Id -Force
  'killed'
}
