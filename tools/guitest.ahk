#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
Persistent

f := "C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\guitest.txt"
try FileDelete(f)

try {
    g := Gui("+Resize", "TEST GUI")
    g.SetFont("s10", "Microsoft YaHei UI")
    lv := g.Add("ListView", "w600 h200", ["A", "B"])
    lv.Add(, "x", "y")
    g.Add("Button", "w80", "OK")
    g.Show("w700 h300")
    FileAppend("Show OK, hwnd=" g.Hwnd " visible=" DllCall("IsWindowVisible", "Ptr", g.Hwnd, "Int") "`n", f, "UTF-8")
    Sleep(3000)
    g.Hide()
    FileAppend("hidden`n", f, "UTF-8")
} catch as e {
    FileAppend("ERROR: " e.Message " @ " e.Line "`n", f, "UTF-8")
}
ExitApp()
