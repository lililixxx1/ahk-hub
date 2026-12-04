#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
Persistent
; 阶段2 验证：调用宿主里的 ProxyMenu 逻辑，测试三个程序的菜单能否弹出
; 不与宿主抢进程：直接枚举 ahk_class AutoHotkey，对每个目标发 0x404

out := A_ScriptDir "\logs\stage2-proxy.log"
try FileDelete(out)

DetectHiddenWindows(true)

targets := Map(
    "BossKey.exe", "BossKey",
    "dsh-web-tray.ahk", "dsh-web-tray",
    "web-monitor.ahk", "web-monitor"
)

for needle, label in targets {
    hwnd := 0
    for hw in WinGetList("ahk_class AutoHotkey") {
        t := ""
        try t := WinGetTitle(hw)
        if InStr(t, needle) {
            hwnd := hw
            break
        }
    }
    if !hwnd {
        FileAppend(label ": 未找到窗口`n", out, "UTF-8")
        continue
    }

    before := WinExist("ahk_class #32768") ? 1 : 0
    PostMessage(0x404, 0, 0x204, , "ahk_id " hwnd)
    Sleep(40)
    PostMessage(0x404, 0, 0x205, , "ahk_id " hwnd)
    Sleep(350)
    after := WinExist("ahk_class #32768") ? 1 : 0

    FileAppend(label " hwnd=" hwnd ": 菜单 " (before ? "已存在" : "无") " -> " (after ? "已弹出 ✅" : "未弹出 ❌") "`n", out, "UTF-8")

    ; 立即关闭，别留在屏幕上
    if after {
        PostMessage(0x100, 0x1B, 0, , "ahk_id " hwnd)
        Sleep(80)
        PostMessage(0x101, 0x1B, 0, , "ahk_id " hwnd)
        Sleep(200)
        closed := WinExist("ahk_class #32768") ? 0 : 1
        FileAppend("   ESC 关闭: " (closed ? "✅" : "❌ 菜单仍在") "`n", out, "UTF-8")
    }
}

FileAppend("`n--- 完成 ---`n", out, "UTF-8")
ExitApp()
