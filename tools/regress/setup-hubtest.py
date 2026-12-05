# -*- coding: utf-8 -*-
"""Set up an isolated AHK Hub test bed under %TEMP%\\ahk-hub-review\\hubtest.
Nothing here touches the real hub, the real registry Run key or the Startup folder."""
import os, shutil, subprocess, sys

T = os.path.join(os.environ['TEMP'], 'ahk-hub-review', 'hubtest')
REAL = r'C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub'
AHK = r'D:\software\AHK\v2\AutoHotkey64.exe'
AHK2EXE = r'D:\software\AHK\Compiler\Ahk2Exe.exe'

os.makedirs(os.path.join(T, 'tests'), exist_ok=True)
os.makedirs(os.path.join(T, 'icons'), exist_ok=True)
os.makedirs(os.path.join(T, 'logs'), exist_ok=True)
os.makedirs(os.path.join(T, 'backup'), exist_ok=True)
os.makedirs(os.path.join(T, 'sandbox-startup'), exist_ok=True)
shutil.copyfile(os.path.join(REAL, 'icons', 'hub.ico'), os.path.join(T, 'icons', 'hub.ico'))

# main script: always take the CURRENT project script (never trust a copy left in the test bed: a stale one
# would make the whole suite pass against code that is not what gets deployed), then UTF-8 with BOM + CRLF
p = os.path.join(T, 'ahk-hub.ahk')
shutil.copyfile(os.path.join(REAL, 'ahk-hub.ahk'), p)
b = open(p, 'rb').read().replace(b'\r\n', b'\n').replace(b'\n', b'\r\n')
if not b.startswith(b'\xef\xbb\xbf'):
    b = b'\xef\xbb\xbf' + b
open(p, 'wb').write(b)
print('ahk-hub.ahk', len(b), 'bytes', b.count(b'\r\n'), 'lines')

def w(name, text):
    fp = os.path.join(T, 'tests', name)
    open(fp, 'wb').write(b'\xef\xbb\xbf' + text.replace('\n', '\r\n').encode('utf-8'))
    return fp

w('ok.ahk', '''#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent
A_IconTip := "ok-test"
f := A_ScriptDir "\\ok-marker.txt"
if FileExist(f)
    FileDelete(f)
FileAppend("cmdline-has-include=" (InStr(A_LineArgs? "" : "")  = "" ? "" : "") " include=" (InStr(DllCall("GetCommandLine", "Ptr") ? "1" : "1") = "1" ? "1" : "0") "`n", f, "UTF-8")
Sleep(999999)
''')
# simpler marker: ok.ahk just lives; command line is checked from outside via WMI
w('ok.ahk', '''#Requires AutoHotkey v2.0
#SingleInstance Force
Persistent
A_IconTip := "ok-test"
Sleep(999999)
''')
w('crash.ahk', '''#Requires AutoHotkey v2.0
#SingleInstance Force
; dies immediately
ExitApp(3)
''')
# dies at 5s: after the startup grace (3s), before StableSec (6s). With WatchInterval=2 the watchdog ticks land at
# S+2 (still inside the grace -> no verdict), S+4 (grace over, still alive -> Provisional), S+6 (dead -> counted as a
# crash inside the stable period) -- deterministic for scenario S9.
w('slow.ahk', '''#Requires AutoHotkey v2.0
#SingleInstance Force
Sleep(5000)
ExitApp(4)
''')
w('ok-exe.ahk', '''#Requires AutoHotkey v2.0
#SingleInstance Off
Persistent
managed := (EnvGet("AHKMANAGED") = "1")
if managed
    A_IconHidden := true
f := A_ScriptDir "\\ok-exe-marker.txt"
if FileExist(f)
    FileDelete(f)
args := ""
for a in A_Args
    args .= "[" a "]"
FileAppend("AHKMANAGED=[" EnvGet("AHKMANAGED") "] hidden=" (A_IconHidden ? 1 : 0) " args=" args " cwd=" A_WorkingDir "`n", f, "UTF-8")
A_IconTip := "ok-exe-test"
Sleep(999999)
''')

exe = os.path.join(T, 'tests', 'ok-exe.exe')
if os.path.exists(exe):
    os.remove(exe)
r = subprocess.run([AHK2EXE, '/in', os.path.join(T, 'tests', 'ok-exe.ahk'), '/out', exe,
                    '/base', AHK, '/compress', '0', '/silent'], capture_output=True, timeout=120)
print('Ahk2Exe rc', r.returncode, 'exe exists', os.path.exists(exe), os.path.getsize(exe) if os.path.exists(exe) else 0)

ini = f'''[Hub]
Hotkey=^!F24
WatchInterval=2
BreakerCount=3
BreakerWindow=120
StableSec=6
OnHubExit=stop
Bar=1

[Program.ok]
Path={T}\\tests\\ok.ahk
Type=script
Args=
ShowName=OK测试
HideTray=1
SupportsManaged=1
Autostart=1
StartupGraceSec=3
LegacyAutostart=Run:AhkHubTestOk
WorkDir=
Foo=1

[Program.exechild]
Path={T}\\tests\\ok-exe.exe
Type=exe
Args=--config "C:\\有 空格\\x.ini" --flag
ShowName=EXE测试
HideTray=1
SupportsManaged=1
Autostart=0
StartupGraceSec=3
LegacyAutostart=

[Program.slow]
Path={T}\\tests\\slow.ahk
Type=script
Args=
ShowName=慢崩溃测试
HideTray=1
SupportsManaged=1
Autostart=0
StartupGraceSec=3
LegacyAutostart=

[Program.crash]
Path={T}\\tests\\crash.ahk
Type=script
Args=
ShowName=崩溃测试
HideTray=1
SupportsManaged=1
Autostart=0
StartupGraceSec=3
LegacyAutostart=Startup:AhkHubTest.lnk

[Program.bad]
Path={T}\\tests\\missing.ahk
Type=script
Args=
ShowName=坏路径
HideTray=1
SupportsManaged=1
Autostart=1
StartupGraceSec=3
LegacyAutostart=

[Autostart]
Migrated=0
'''
open(os.path.join(T, 'ahk-hub.ini'), 'wb').write(b'\xff\xfe' + ini.encode('utf-16-le'))
print('ini written')
for f in os.listdir(T):
    print(' ', f)
