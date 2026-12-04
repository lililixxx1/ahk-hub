#Requires AutoHotkey v2.0
#SingleInstance Force
#NoTrayIcon
Persistent
f := "C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\logs\memtest.txt"
try FileDelete(f)

pid := 6912   ; BossKey
FileAppend("pid=" pid "`n", f, "UTF-8")

h := DllCall("OpenProcess", "UInt", 0x1000 | 0x0400, "Int", 0, "Ptr", pid, "Ptr")
FileAppend("OpenProcess h=" h " err=" A_LastError "`n", f, "UTF-8")
if h {
    ; PROCESS_MEMORY_COUNTERS_EX 结构（64位）：
    ; DWORD cb; DWORD PageFaultCount; SIZE_T PeakWorkingSetSize;
    ; SIZE_T WorkingSetSize; SIZE_T QuotaPeakPagedPoolUsage; ...
    ; 大小 = 4+4+8*10 = 88? 实际 PROCESS_MEMORY_COUNTERS_EX 是 40+8*... 让我用 88
    size := 88
    buf := Buffer(size, 0)
    NumPut("UInt", size, buf, 0)   ; cb 必须先设
    ok := DllCall("psapi.dll\GetProcessMemoryInfo", "Ptr", h, "Ptr", buf, "UInt", size, "Int")
    FileAppend("GetProcessMemoryInfo ok=" ok " err=" A_LastError "`n", f, "UTF-8")
    if ok {
        ; 逐个偏移打印，找出合理值
        loop 10 {
            off := A_Index * 8
            if off + 8 <= size {
                v := NumGet(buf, off, "Int64")
                FileAppend("  offset " off ": " v " (" Round(v / 1048576, 1) " MB)`n", f, "UTF-8")
            }
        }
    }
    DllCall("CloseHandle", "Ptr", h)
}
ExitApp()
