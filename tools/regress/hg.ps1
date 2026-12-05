# GUI / menu / dialog helpers for the isolated AHK Hub test copy (dot-source after h.ps1).
Add-Type -TypeDefinition @"
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
public class LvRead {
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l);
  [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
  [DllImport("kernel32.dll")] public static extern IntPtr VirtualAllocEx(IntPtr hp, IntPtr addr, IntPtr size, uint type, uint protect);
  [DllImport("kernel32.dll")] public static extern bool VirtualFreeEx(IntPtr hp, IntPtr addr, IntPtr size, uint type);
  [DllImport("kernel32.dll")] public static extern bool WriteProcessMemory(IntPtr hp, IntPtr addr, byte[] buf, IntPtr size, out IntPtr written);
  [DllImport("kernel32.dll")] public static extern bool ReadProcessMemory(IntPtr hp, IntPtr addr, byte[] buf, IntPtr size, out IntPtr read);
  [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetMenuStringW(IntPtr hmenu, int id, StringBuilder s, int nmax, uint flags);
  [DllImport("user32.dll")] public static extern int GetMenuItemCount(IntPtr hmenu);
  [DllImport("user32.dll")] public static extern uint GetMenuItemID(IntPtr hmenu, int pos);
  [DllImport("user32.dll")] public static extern uint GetMenuState(IntPtr hmenu, int id, uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern uint GetLongPathNameW(string shortPath, StringBuilder longPath, uint bufLen);

  // y of the first row in ListView client coordinates (rows start below the column header)
  public static int RowsTop(IntPtr lv) {
    IntPtr hd = SendMessage(lv, 0x101F, IntPtr.Zero, IntPtr.Zero);           // LVM_GETHEADER
    RECT a, b;
    GetWindowRect(lv, out a);
    GetWindowRect(hd, out b);
    return b.B - a.T;
  }

  public static string LongPath(string p) {
    var sb = new StringBuilder(1024);
    uint n = GetLongPathNameW(p, sb, 1024);
    return n > 0 ? sb.ToString() : p;
  }

  // rows of a SysListView32 in another process (first 6 columns), joined with " | "
  public static string[] Rows(IntPtr lv) {
    int n = (int)SendMessage(lv, 0x1004, IntPtr.Zero, IntPtr.Zero);            // LVM_GETITEMCOUNT
    if (n <= 0) return new string[0];
    uint pid; GetWindowThreadProcessId(lv, out pid);
    IntPtr hp = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, pid);
    if (hp == IntPtr.Zero) return new string[] { "OpenProcess failed " + Marshal.GetLastWin32Error() };
    int bufSize = 8192;
    IntPtr remote = VirtualAllocEx(hp, IntPtr.Zero, (IntPtr)bufSize, 0x3000, 0x04);
    if (remote == IntPtr.Zero) { CloseHandle(hp); return new string[] { "VirtualAllocEx failed " + Marshal.GetLastWin32Error() }; }
    IntPtr pText = new IntPtr(remote.ToInt64() + 256);                       // LVITEMW occupies the first 256 bytes
    byte[] item = new byte[64];
    byte[] local = new byte[bufSize];
    var rows = new List<string>();
    for (int i = 0; i < n; i++) {
      var cells = new List<string>();
      for (int col = 0; col < 6; col++) {
        Array.Clear(item, 0, item.Length);
        BitConverter.GetBytes(0x0001).CopyTo(item, 0);                         // mask = LVIF_TEXT
        BitConverter.GetBytes(i).CopyTo(item, 4);
        BitConverter.GetBytes(col).CopyTo(item, 8);
        BitConverter.GetBytes(pText.ToInt64()).CopyTo(item, 24);
        BitConverter.GetBytes(2048).CopyTo(item, 32);                         // cchTextMax
        IntPtr wr; WriteProcessMemory(hp, remote, item, (IntPtr)item.Length, out wr);
        int len = (int)SendMessage(lv, 0x1073, (IntPtr)i, remote);            // LVM_GETITEMTEXTW
        string s = "";
        if (len > 0) {
          Array.Clear(local, 0, local.Length);
          IntPtr rd; ReadProcessMemory(hp, pText, local, (IntPtr)(len * 2 + 2), out rd);
          s = Encoding.Unicode.GetString(local, 0, len * 2);
        }
        cells.Add(s);
      }
      rows.Add(string.Join(" | ", cells));
    }
    VirtualFreeEx(hp, remote, IntPtr.Zero, 0x8000);
    CloseHandle(hp);
    return rows.ToArray();
  }

  // focused row index (0-based) or -1
  public static int FocusedRow(IntPtr lv) {
    return (int)SendMessage(lv, 0x100C, (IntPtr)(-1), (IntPtr)0x0001);        // LVM_GETNEXTITEM, LVNI_FOCUSED
  }

  // select + focus one row via LVM_SETITEMSTATE in the target's address space (no coordinates, works while hidden)
  public static bool FocusRow(IntPtr lv, int i) {
    uint pid; GetWindowThreadProcessId(lv, out pid);
    IntPtr hp = OpenProcess(0x0008 | 0x0010 | 0x0020 | 0x0400, false, pid);
    if (hp == IntPtr.Zero) return false;
    IntPtr remote = VirtualAllocEx(hp, IntPtr.Zero, (IntPtr)256, 0x3000, 0x04);
    if (remote == IntPtr.Zero) { CloseHandle(hp); return false; }
    byte[] item = new byte[64];
    IntPtr wr;
    for (int pass = 0; pass < 2; pass++) {
      Array.Clear(item, 0, item.Length);
      BitConverter.GetBytes(0x0008).CopyTo(item, 0);                           // mask = LVIF_STATE
      BitConverter.GetBytes(pass == 0 ? -1 : i).CopyTo(item, 4);               // iItem (-1 = all items: clear first)
      BitConverter.GetBytes(pass == 0 ? 0x0000 : 0x0003).CopyTo(item, 12);     // state = LVIS_FOCUSED|LVIS_SELECTED
      BitConverter.GetBytes(0x0003).CopyTo(item, 16);                          // stateMask
      WriteProcessMemory(hp, remote, item, (IntPtr)item.Length, out wr);
      SendMessage(lv, 0x102B, (IntPtr)(pass == 0 ? -1 : i), remote);          // LVM_SETITEMSTATE
    }
    VirtualFreeEx(hp, remote, IntPtr.Zero, 0x8000);
    CloseHandle(hp);
    return true;
  }

  // item texts of a popup menu window (#32768)
  public static string[] MenuItems(IntPtr menuWnd) {
    IntPtr hm = SendMessage(menuWnd, 0x01E1, IntPtr.Zero, IntPtr.Zero);      // MN_GETHMENU
    int n = GetMenuItemCount(hm);
    var r = new List<string>();
    for (int i = 0; i < n; i++) {
      var sb = new StringBuilder(256);
      GetMenuStringW(hm, i, sb, 256, 0x400);                                  // MF_BYPOSITION
      r.Add(sb.ToString());
    }
    return r.ToArray();
  }

  // command id of the menu item whose text (after the status dot) matches, or -1
  public static uint MenuItemId(IntPtr menuWnd, string text) {
    IntPtr hm = SendMessage(menuWnd, 0x01E1, IntPtr.Zero, IntPtr.Zero);
    int n = GetMenuItemCount(hm);
    for (int i = 0; i < n; i++) {
      var sb = new StringBuilder(256);
      GetMenuStringW(hm, i, sb, 256, 0x400);
      string t = sb.ToString().Trim();
      if (t == text || t.EndsWith("  " + text)) return GetMenuItemID(hm, i);
    }
    return 0xFFFFFFFF;
  }

  // is the item with this text check-marked (MF_CHECKED = 0x0008)?
  public static bool MenuChecked(IntPtr menuWnd, string text) {
    IntPtr hm = SendMessage(menuWnd, 0x01E1, IntPtr.Zero, IntPtr.Zero);
    int n = GetMenuItemCount(hm);
    for (int i = 0; i < n; i++) {
      var sb = new StringBuilder(256);
      GetMenuStringW(hm, i, sb, 256, 0x400);
      string t = sb.ToString().Trim();
      if (t == text || t.EndsWith("  " + text)) return (GetMenuState(hm, i, 0x400) & 0x0008) != 0;
    }
    return false;
  }
}
"@

function Get-GuiHwnd([int]$ProcPid) {
    [HubWin]::TopForPid([uint32]$ProcPid) | Where-Object { [HubWin]::Cls($_) -eq 'AutoHotkeyGUI' } | Select-Object -First 1
}

# ask the hub (HUB_MSG 0x8001, wParam=1) to open its manager page; the test hides the page at once
function Open-Manager([int]$ProcPid, [bool]$Hide = $true) {
    $main = Get-HubMainHwnd $ProcPid
    [HubWin]::PostMessage($main, 0x8001, [IntPtr]1, [IntPtr]::Zero) | Out-Null
    $null = Wait-Until { Get-GuiHwnd $ProcPid } 8000
    $g = Get-GuiHwnd $ProcPid
    if ($g -and $Hide) { Start-Sleep -Milliseconds 150; [HubWin]::ShowWindow($g, 0) | Out-Null }
    return $g
}

function Get-Ctrl([IntPtr]$Gui, [string]$Class, [string]$Text = '') {
    foreach ($c in [HubWin]::Children($Gui)) {
        if ([HubWin]::Cls($c) -eq $Class -and (-not $Text -or [HubWin]::Txt($c) -eq $Text)) { return $c }
    }
    return [IntPtr]::Zero
}

# real mouse-click messages to the button control (BM_CLICK misbehaves when the owner is not an active dialog)
function Click-Button([IntPtr]$Gui, [string]$Text) {
    $b = Get-Ctrl $Gui 'Button' $Text
    if ($b -eq [IntPtr]::Zero) { return $false }
    $lp = [IntPtr]((6 -shl 16) -bor 6)
    [HubWin]::PostMessage($b, 0x0201, [IntPtr]1, $lp) | Out-Null
    [HubWin]::PostMessage($b, 0x0202, [IntPtr]::Zero, $lp) | Out-Null
    return $true
}

function Select-Row([IntPtr]$Gui, [int]$Row) {
    $lv = Get-Ctrl $Gui 'SysListView32'
    if ($lv -eq [IntPtr]::Zero) { return $false }
    return [LvRead]::FocusRow($lv, $Row - 1)
}

function Get-MenuForPid([int]$ProcPid) {
    [HubWin]::TopForPid([uint32]$ProcPid) | Where-Object { [HubWin]::Cls($_) -eq '#32768' } | Select-Object -First 1
}

function Close-Menu([IntPtr]$Menu) {
    [HubWin]::PostMessage($Menu, 0x0100, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
    [HubWin]::PostMessage($Menu, 0x0101, [IntPtr]0x1B, [IntPtr]::Zero) | Out-Null
}

# ---- popup menus versus the person at the keyboard ----
# Every menu the tests open pops up AT THE CURSOR, and a click or key press by whoever is using the computer
# closes it at once. 2026-12-05, with someone clicking every couple of seconds: polling every 250 ms (Wait-Until)
# missed 2 of 12 menus in S14 although the Hub was fine, and a missed menu in S15/S16 means the click on the row is
# never sent. So menus are polled fast, an attempt during which real user input arrived is not a verdict about the
# Hub (it is retried and only counted), and only an attempt with NO input at all that shows no menu is a real miss.
$script:TRAY_DISTURBED = 0
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class HubIn {
  [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
  public static uint LastInputTick() { var l = new LASTINPUTINFO(); l.cbSize = (uint)Marshal.SizeOf(l); GetLastInputInfo(ref l); return l.dwTime; }
}
"@

function Wait-MenuWin([int]$ProcPid, [int]$TimeoutMs = 5000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        $m = Get-MenuForPid $ProcPid
        if ($m) { return $m }
        Start-Sleep -Milliseconds 15
    }
    return $null
}

# right-click the hub's tray icon by message and return @{ Menu = hwnd or $null; Retries = n }
function Open-TrayMenu([int]$HubPid, [IntPtr]$Main, [int]$Attempts = 3) {
    for ($i = 1; $i -le $Attempts; $i++) {
        $last = [HubIn]::LastInputTick()
        [HubWin]::PostMessage($Main, 0x404, [IntPtr]::Zero, [IntPtr]0x204) | Out-Null
        [HubWin]::PostMessage($Main, 0x404, [IntPtr]::Zero, [IntPtr]0x205) | Out-Null
        $m = Wait-MenuWin $HubPid 5000
        $inputDuring = ([HubIn]::LastInputTick() -ne $last)
        if (-not $m -and $inputDuring) { $m = Get-MenuForPid $HubPid }     # shown late: take it rather than queue a second right-click
        if ($m) { return @{ Menu = $m; Retries = ($i - 1) } }
        if (-not $inputDuring) { return @{ Menu = $null; Retries = ($i - 1) } }
        $script:TRAY_DISTURBED++
        Start-Sleep -Milliseconds 800
    }
    return @{ Menu = $null; Retries = $Attempts }
}

function Get-DialogForPid([int]$ProcPid) {
    [HubWin]::TopForPid([uint32]$ProcPid) | Where-Object { [HubWin]::Cls($_) -eq '#32770' } | Select-Object -First 1
}

# press a button of a #32770 owned by the process: WM_COMMAND with the control id (IDYES=6, IDOK=1)
function Answer-Dialog([int]$ProcPid, [int]$CmdId, [int]$TimeoutMs = 6000) {
    $null = Wait-Until { Get-DialogForPid $ProcPid } $TimeoutMs
    $d = Get-DialogForPid $ProcPid
    if (-not $d) { return $false }
    [HubWin]::PostMessage($d, 0x0111, [IntPtr]$CmdId, [IntPtr]::Zero) | Out-Null
    return $true
}

function Get-DialogText([int]$ProcPid) {
    $d = Get-DialogForPid $ProcPid
    if (-not $d) { return '' }
    $out = @()
    foreach ($c in [HubWin]::Children($d)) { $t = [HubWin]::Txt($c); if ($t) { $out += $t } }
    return ($out -join ' | ')
}

# click a button of a #32770 owned by the process by its caption
# (AHK's MsgBox "OK" button has control id 2, not IDOK, so a bare WM_COMMAND IDOK does nothing)
function Click-DialogButton([int]$ProcPid, [string]$Text, [int]$TimeoutMs = 6000) {
    $null = Wait-Until { Get-DialogForPid $ProcPid } $TimeoutMs
    $d = Get-DialogForPid $ProcPid
    if (-not $d) { return $false }
    foreach ($c in [HubWin]::Children($d)) {
        if ([HubWin]::Cls($c) -eq 'Button' -and [HubWin]::Txt($c) -eq $Text) {
            $lp = [IntPtr]((6 -shl 16) -bor 6)
            [HubWin]::PostMessage($c, 0x0201, [IntPtr]1, $lp) | Out-Null
            [HubWin]::PostMessage($c, 0x0202, [IntPtr]::Zero, $lp) | Out-Null
            return $true
        }
    }
    return $false
}
