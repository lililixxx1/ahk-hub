#Requires AutoHotkey v2.0
#SingleInstance Off
; 注意：绝对不能用 #NoTrayIcon —— 实测（2026-12-04）该指令是永久的，
; 之后 A_IconHidden := false 也无法恢复图标（官方文档的说法在本机 Win10 上不成立），
; 而宿主必须显示托盘图标（它是唯一入口）。要隐藏请用 A_IconHidden := true。
Persistent

; ============================================================
; AHK Hub —— AHK v2 小软件托盘聚合管理器
; 设计文档见同目录 PLAN.md（审核轮的发现与修法见附录 D）
;
; 段 A：入口 / 参数 / 日志 / 单实例
; 段 B：配置加载与校验
; 段 C：进程身份判定（三态）
; 段 D：注入 / 启动 / 停止
; 段 E：菜单代理
; 段 F：托盘
; 段 G：管理页
; 段 H：看门狗与熔断
; 段 I：自启迁移 / 回滚 / 协调
; ============================================================

APP_TITLE := "AHK Hub"
VERSION := "0.1.4"

; 第二实例 → 首实例 的转发消息号（WM_APP+1）：wParam=1 表示"打开管理页"
HUB_MSG := 0x8001

; ---- 全局状态（顶层赋值即为全局，不要加 global 关键字：AHK v2 顶层用 global 会触发加载期 Warning）----
gCfgPath := ""
gCfgExplicit := false       ; 是否由 --config 指定（影响状态文件 / 日志名 / 自启命令）
gProgs := []
gStatePath := ""
gLogFile := ""
gUnknownArgs := []
gDryRun := false
gNoStartChildren := false
gAutostartMode := false
gNoMigrate := false
gKeepChildren := false
gHubCfg := Map()
gMigrated := false
gForceShowManager := false
gRestoreAutostart := false
gHubMutex := 0

; 进程身份表：key = 程序名（INI section 后缀）→ {Pid, CreateTime, Hwnd, Managed}
gIdentity := Map()

; 段 F/G/H 的容器变量必须在 Main() 之前初始化（Main 在文件前部就执行）
gGui := ""
gLv := ""
gNotice := ""
gKeepWarn := ""
gLastReconcileNotice := ""
gRefreshTimer := false
gLastMemRefresh := 0
gMemCache := Map()
gWatchTimer := false
gBreaker := Map()
gReconcileWatch := {Pid: 0, StartedAt: 0, Until: 0, SeenOpen: false}

; ---- 段 A：入口 ----

try {
    Main()
} catch as e {
    ; 启动期任何未捕获错误都落盘 + 弹框：启动失败用户必须知道
    errFile := A_ScriptDir "\logs\fatal-error.txt"
    try DirCreate(A_ScriptDir "\logs")
    try FileDelete(errFile)
    try FileAppend(
        "时间: " FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss") "`n"
        . "消息: " e.Message "`n"
        . "代码: " e.What "`n"
        . "位置: " e.File " 第 " e.Line " 行`n"
        . "额外: " e.Extra "`n"
        . "堆栈:`n" e.Stack "`n",
        errFile, "UTF-8")
    MsgBox("AHK Hub 启动失败：`n`n" e.Message "`n`n详情已写入 logs\fatal-error.txt", "AHK Hub 致命错误", "Iconx")
    ExitApp(1)
}

; 运行期未捕获错误：落盘 + 托盘提示，不弹模态框。
; （2026-12-04 审核实测：AHK 的运行期错误弹的是模态框，会把出错线程卡住，无人值守时就像"假死"）
OnError(OnRuntimeError)

Main() {
    global gCfgPath, gCfgExplicit, gStatePath, gLogFile, gUnknownArgs
    global gDryRun, gNoStartChildren, gAutostartMode, gNoMigrate, gKeepChildren
    global gProgs, gHubCfg, gMigrated, gForceShowManager, gRestoreAutostart
    global APP_TITLE, VERSION

    logDir := A_ScriptDir "\logs"
    if !DirExist(logDir)
        try DirCreate(logDir)

    ParseArgs()
    if gCfgPath = ""
        gCfgPath := A_ScriptDir "\ahk-hub.ini"

    ; 显式 --config 时，状态文件跟着配置走（两份配置不能共用一个熔断状态文件）
    SplitPath(gCfgPath, &cfgFile, &cfgDir, , &cfgBase)
    gLogFile := logDir "\" (gCfgExplicit ? cfgBase : "ahk-hub") "-" A_YYYY A_MM A_DD ".log"
    gStatePath := gCfgExplicit ? cfgDir "\" cfgBase "-state.ini" : A_ScriptDir "\ahk-hub-state.ini"

    Log("===== " APP_TITLE " " VERSION " 启动 =====")
    Log("模式: dryRun=" (gDryRun ? 1 : 0) " autostart=" (gAutostartMode ? 1 : 0)
        . " noStartChildren=" (gNoStartChildren ? 1 : 0) " noMigrate=" (gNoMigrate ? 1 : 0)
        . " keepChildren=" (gKeepChildren ? 1 : 0) " AHK=" A_AhkVersion)
    Log("配置文件: " gCfgPath)
    for a in gUnknownArgs
        Log("忽略未知参数: " a)

    if !LoadConfig() {
        Log("配置加载失败，进入安全模式：不启动任何子程序")
        SafeModeAlert()
        ExitApp(1)
    }

    cfgErr := 0
    for p in gProgs
        if p.HasProp("ConfigError")
            cfgErr += 1
    Log("配置加载成功，纳管 " gProgs.Length " 个程序"
        . (cfgErr ? "（其中 " cfgErr " 个配置错误，已跳过）" : ""))

    ; 维护模式：恢复原自启项后退出
    if gRestoreAutostart {
        if (other := FindOtherHubHwnd()) {
            Log("--restore-autostart 被拒绝：Hub 正在运行（hwnd=" other "）")
            MsgBox("Hub 正在运行，不能直接恢复原自启项。`n`n请先右键托盘图标选「退出」，或直接在管理页点「恢复原自启」（会连退出一起做）。",
                APP_TITLE, "Icon!")
            ExitApp(2)
        }
        Log("--restore-autostart: 恢复原自启项")
        ok := RestoreLegacyAutostart()
        Log(ok ? "恢复完成，退出" : "恢复未完全成功，详见上面的日志")
        ExitApp(ok ? 0 : 3)
    }

    ; ---- 阶段 1：只做发现与打印（dry-run 到此为止，真正的只读）----
    DiscoverAll()
    PrintStatus()

    if gDryRun {
        Log("dry-run 结束（未做任何实际动作）")
        ExitApp(0)
    }

    ; ---- 常驻模式：同一份脚本只允许一个实例 ----
    EnsureSingleInstance()

    ; ---- 阶段 2：托盘图标 + 总菜单 ----
    if !EnsurePreFile()
        Log("警告：注入文件不可用，脚本版子程序将无法隐藏图标")

    icoPath := A_ScriptDir "\icons\hub.ico"
    if FileExist(icoPath) {
        try {
            TraySetIcon(icoPath)
            Log("TraySetIcon 成功: " icoPath)
        } catch as e {
            Log("TraySetIcon 失败: " e.Message)
        }
    } else {
        Log("警告：找不到图标文件 " icoPath "，使用 AHK 默认图标")
    }
    A_IconTip := HubTip()
    A_IconHidden := false

    BuildTrayMenu()
    Log("BuildTrayMenu 完成")

    hk := gHubCfg["Hotkey"]
    try Hotkey(hk, ShowHubMenu)
    catch as e
        Log("热键注册失败（" hk "）: " e.Message)

    ; 首实例：接收第二实例的转发（打开管理页）
    OnMessage(HUB_MSG, OnHubMsg)
    ; 子程序的通知（0.1.4）：它们被 #NoTrayIcon 隐藏了图标，内置 TrayTip 静默，
    ; 注入文件里的桩把内容经 WM_COPYDATA 发到这里，由 Hub 的托盘图标统一显示。
    OnMessage(0x4A, OnChildNotify)
    ; 托盘消息：右键抬起时重建菜单，让状态圆点是实时的
    OnMessage(0x404, OnTrayMsg)
    OnExit(OnHubExit)

    ; explorer 崩溃/重启后 Windows 广播 "TaskbarCreated"：监听它并重新注册图标
    OnMessage(0x052C, OnTaskbarCreated)

    ; ---- 阶段 3：熔断状态 + 自启迁移 ----
    InitBreakerState()
    LoadBreakerState()

    if gAutostartMode {
        if !MigrateLegacy()
            Log("警告：自启迁移未完成（见上），继续运行；下次 --autostart 启动会重试")
    } else {
        Log("非 --autostart 模式：跳过自启迁移（旧自启项保持原样）")
    }

    Log("阶段 2 就绪：托盘图标已显示，右键可弹总菜单")

    ; ---- 启动 / 收养子程序 ----
    if gNoStartChildren {
        Log("--no-start-children：只起宿主，不拉子程序；看门狗与自启协调都不启动")
    } else {
        StartChildren()
        ReconcileLegacy()
        StartReconcileTimer()

        ; 看门狗：给每个程序各自的宽限期后才开始看守
        maxGrace := 0
        for p in gProgs {
            if p.AutostartOnBoot && !p.HasProp("ConfigError") && p.StartupGraceSec > maxGrace
                maxGrace := p.StartupGraceSec
        }
        Log("看门狗将在 " maxGrace "s 后启动（等子程序站稳）")
        SetTimer(StartWatchdog, -(maxGrace + 2) * 1000)
    }

    if gForceShowManager {
        Log("--show-manager: 直接调用 ShowManager")
        ShowManager()
        Log("--show-manager: ShowManager 返回")
    }

    Log("AHK Hub 常驻中")
}

; 运行期未捕获错误统一到这里：记日志 + 托盘提示，返回 1 = 不弹模态框
OnRuntimeError(err, mode) {
    Log("!! 未捕获异常: " err.Message " @ " err.File ":" err.Line " (" err.What ") " err.Extra)
    try TrayTip("内部错误已记入日志（第 " err.Line " 行）：" SubStr(err.Message, 1, 60), APP_TITLE, 2)
    return 1
}

ParseArgs() {
    global gCfgPath, gCfgExplicit, gDryRun, gNoStartChildren, gAutostartMode, gNoMigrate
    global gKeepChildren, gForceShowManager, gRestoreAutostart, gUnknownArgs

    i := 1
    while i <= A_Args.Length {
        a := A_Args[i]
        switch a, false {
            case "--dry-run":
                gDryRun := true
            case "--autostart":
                gAutostartMode := true
            case "--no-start-children":
                gNoStartChildren := true
            case "--no-migrate":
                gNoMigrate := true
            case "--keep-children-on-exit":
                gKeepChildren := true
            case "--show-manager":
                ; 调试用：启动后直接打开管理页（不影响生产逻辑）
                gForceShowManager := true
            case "--restore-autostart":
                ; 维护用：恢复原自启项并退出
                gRestoreAutostart := true
            case "--config":
                if i < A_Args.Length {
                    gCfgPath := A_Args[i + 1]
                    gCfgExplicit := true
                    i += 2
                    continue
                }
            default:
                ; 未知参数：记日志但不中止
                gUnknownArgs.Push(a)
        }
        i += 1
    }
}

; ---- 单实例（PLAN §3.3.1）----
; #SingleInstance Off 是为了让 --dry-run / --restore-autostart 这类维护模式能在宿主运行时执行；
; 常驻模式靠"找同类主窗口 + 命名互斥量"保证同一份脚本只有一个实例。
; 2026-12-04 审核实测：没有这层保护时，两个 Hub 会互相把对方拉起的 #SingleInstance Force 子程序换掉，无限拉锯。

HubTitlePrefix() => A_ScriptFullPath " - AutoHotkey v"

FindOtherHubHwnd() {
    DetectHiddenWindows(true)
    prefix := HubTitlePrefix()
    for hw in WinGetList(A_ScriptFullPath " ahk_class AutoHotkey") {
        if hw = A_ScriptHwnd
            continue
        ; 标题必须精确是 <本脚本全路径> - AutoHotkey v…，排除只是前缀相同的别的脚本
        if SubStr(WinGetTitle(hw), 1, StrLen(prefix)) = prefix
            return hw
    }
    return 0
}

HubMutexName() {
    ; 按脚本全路径区分：同一份脚本只允许一个实例；临时副本 / 测试副本互不影响
    return "Local\AHKHub.SingleInstance." RegExReplace(StrLower(A_ScriptFullPath), "[^a-z0-9]", "_")
}

EnsureSingleInstance() {
    global gHubMutex

    ; 另一个实例还在（含它刚被 Reload、窗口还没销毁的瞬间）→ 最多等 2 秒
    other := 0
    loop 20 {
        other := FindOtherHubHwnd()
        if !other
            break
        Sleep(100)
    }
    if other {
        ; 转发给首实例：等价于"无参数启动"= 打开管理页
        try PostMessage(HUB_MSG, 1, 0, , "ahk_id " other)
        Log("已有 Hub 实例在运行（hwnd=" other "），已请它打开管理页；本实例退出")
        ExitApp(0)
    }

    h := DllCall("CreateMutexW", "Ptr", 0, "Int", 0, "Str", HubMutexName(), "Ptr")
    if !h {
        Log("警告：无法创建单实例互斥量，仅靠窗口检测兜底")
        return
    }
    gHubMutex := h
    if A_LastError = 183 {       ; ERROR_ALREADY_EXISTS：互斥量在但窗口没找到（对方刚启动）
        Log("已有 Hub 实例持有互斥量，本实例退出")
        ExitApp(0)
    }
}

OnHubMsg(wParam, lParam, msg, hwnd) {
    if wParam = 1
        ShowManager()
}

; 子程序通知的接收端（0.1.4）。数据由注入文件里的 TrayTip 桩发出，格式：
;   <脚本名> ␁ 标题 ␁ 选项 ␁ 正文      （Chr(1) 作分隔符；正文放最后，含 Chr(1) 也不会拆错）
; 为什么要绕这一道：被 Hub 拉起的脚本都带 #NoTrayIcon，A_IconHidden=1，而官方文档
; lib/TrayTip.md 明写「脚本没有托盘图标时 TrayTip 无效」——子程序自己的通知全部静默。
; 改由宿主显示，气泡归属 Hub 图标（内容里带脚本名，用户仍知道是谁在说话）。
; WM_COPYDATA 的 lpData 指向调用进程的缓冲区，只在处理期间有效，必须先拷出来再用。
;
; ⚠️ cbData / lpData 都是【发送方】填的，不可信（WM_COPYDATA 无鉴权，任何同用户进程都能发）。
; 若照着对方自报的长度去 StrGet，伪造一个巨大的 cbData 就能让本进程访问违例直接消失
; （官方 StrGet.htm：「Specifying an incorrect length may ... cause an access violation」；
; try/catch 挡不住访问违例）。审核实测：伪造 cbData=4MB 配 4KB 缓冲区，接收端进程直接没了。
; 因此必须先夹上界再读：本功能的载荷是「脚本名+标题+选项+正文」，正常远小于 8KB（正文上限
; 255 字 + 63 字标题），给到 64KB 已有充足余量；UTF-16 还必须是偶数字节。
OnChildNotify(wParam, lParam, msg, hwnd) {
    try {
        cbData := NumGet(lParam, A_PtrSize, "UInt")      ; 发送方自报的字节数（不可信）
        ptr := NumGet(lParam, A_PtrSize * 2, "Ptr")      ; 发送方给的缓冲区指针（不可信）
        if !cbData || !ptr
            return true                                  ; 收到就必须应答，否则发送方可能报错
        if (cbData > 65536) || (cbData & 1)
            return true                                  ; 超界或非偶数（畸形/伪造）：直接丢弃
        payload := StrGet(ptr, cbData // 2, "UTF-16")
        parts := StrSplit(payload, Chr(1), , 4)
        if parts.Length < 4
            return true
        srcName := parts[1], tipTitle := parts[2], tipOpts := parts[3], tipText := parts[4]

        ; 选项透传。官方 TrayTip 的 Options 既可能是整数（位组合）也可能是字符串
        ; （"Iconi Mute" 这类空格分隔的关键字）。两个来源都要认：
        ;   - 图标档位（低 2 位）：0 无 / 1 信息 / 2 警告 / 3 错误
        ;   - Mute(0x10)=不发声：转发时保留，子程序的静音意图不该被宿主改掉
        ; web-monitor 真实传的就是 0x10（TrayTip(msg, title, 0x10)），丢掉会让它的
        ; 每条告警都突然出声——这是行为回归，不是小事。
        ; 注意 Integer() 遇字符串会抛异常（实测 requires a Number），两条路径要分开。
        wantMute := false
        iconLvl := 0
        try {
            if (tipOpts ~= "^\s*\d+\s*$") {           ; 纯数字：按位拆
                n := Integer(tipOpts)
                iconLvl := n & 3
                wantMute := (n & 0x10) != 0
            } else {                                   ; 字符串：按关键字认
                if InStr(tipOpts, "Iconx")
                    iconLvl := 3
                else if InStr(tipOpts, "Icon!")
                    iconLvl := 2
                else if InStr(tipOpts, "Iconi")
                    iconLvl := 1
                wantMute := InStr(tipOpts, "Mute") ? true : false
            }
        } catch {
            iconLvl := 0, wantMute := false
        }
        if (iconLvl < 0) || (iconLvl > 3)
            iconLvl := 0
        opts := iconLvl + (wantMute ? 16 : 0)

        Notify(tipText, opts, tipTitle = "" ? srcName : srcName " — " tipTitle)
        Log("[通知] " srcName " → " (tipTitle = "" ? "（无标题）" : tipTitle) " / " SubStr(tipText, 1, 120))
    } catch as e {
        ; 通知本身出错绝不能弹框（会在子程序的 SendMessage 上卡住，还可能连环失败）
        try Log("子程序通知处理失败: " e.Message)
    }
    return true
}

; ---- 日志 ----

Log(msg) {
    global gLogFile
    line := FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss") " " msg
    if gLogFile != ""
        try FileAppend(line "`r`n", gLogFile, "UTF-8")
}

HubTip() {
    global gProgs
    return APP_TITLE " — " gProgs.Length " 个程序"
}

; 托盘气泡（AHK v2 的签名是 Text, Title, Options）
; title 留空 = 用 APP_TITLE（Hub 自己的通知）；子程序转发来的通知带脚本名前缀，见 OnChildNotify
Notify(msg, opts := 0, title := "") {
    try TrayTip(msg, title = "" ? APP_TITLE : title, opts)
}

SafeModeAlert() {
    MsgBox("AHK Hub 配置加载失败。`n`n已进入安全模式：不会启动、停止或迁移任何子程序。`n`n请查看 logs\ 目录下的日志了解具体原因。",
        APP_TITLE " — 安全模式", "Iconx")
}

; ---- 段 B：配置加载与校验 ----

LoadConfig() {
    global gCfgPath, gProgs, gMigrated

    if !FileExist(gCfgPath) {
        Log("配置文件不存在: " gCfgPath)
        return false
    }

    ; 逐段解析（不用 IniRead，因为要枚举所有 [Program.*] 段）
    text := ReadIniText(gCfgPath)
    if text = "" {
        Log("配置文件读取为空")
        return false
    }

    parsed := ParseIniSections(text)
    sections := parsed.Sections
    if !sections.Has("Hub") {
        Log("缺少 [Hub] 段")
        return false
    }

    if !ValidateHub(sections["Hub"])
        return false

    gProgs := []
    paths := Map()
    names := Map()
    ; 按配置文件里的出现顺序纳管（AHK 的 Map 按键名排序，直接 for Map 会变成字母序：
    ; 管理页 / 托盘的行序会跟配置对不上，"按依赖逆序停止"也就无从谈起）
    for secName in parsed.Order {
        if !RegExMatch(secName, "^Program\.(.+)$", &m)
            continue
        progName := m[1]
        raw := sections[secName]
        p := BuildProgram(progName, raw)
        if p = "" {
            Log("程序段 [" secName "] 校验失败")
            return false
        }
        ; 路径重复检查（Path 缺失的另有 ConfigError，不参与比较）
        key := (p.Path = "") ? "missing:" progName : StrLower(p.Path)
        if paths.Has(key) {
            Log("路径重复: " p.Path "（同时出现在 " paths[key] " 和 " progName "）")
            return false
        }
        paths[key] := progName
        if names.Has(p.ShowName)
            Log("警告：ShowName 重复（" p.ShowName "），管理页按行区分，不影响功能")
        names[p.ShowName] := 1
        gProgs.Push(p)
    }

    if gProgs.Length = 0 {
        Log("没有任何 [Program.*] 段")
        return false
    }

    ; ---- [Autostart] ----
    gMigrated := false
    if sections.Has("Autostart") {
        a := sections["Autostart"]
        if a.Has("Migrated")
            gMigrated := (Trim(a["Migrated"]) = "1")
    }

    return true
}

ValidateHub(hub) {
    global gHubCfg

    known := Map("Hotkey", 1, "WatchInterval", 1, "BreakerCount", 1, "BreakerWindow", 1, "StableSec", 1, "OnHubExit", 1, "Autostart", 1)
    for k in hub
        if !known.Has(k)
            Log("[Hub] 忽略未知配置项: " k)

    ; 数值字段：必须存在且 > 0
    defs := Map(
        "WatchInterval", 5,
        "BreakerCount", 3,
        "BreakerWindow", 600,
        "StableSec", 30
    )
    gHubCfg := Map()
    for k, def in defs {
        v := hub.Has(k) ? Trim(hub[k]) : ""
        if v = "" {
            Log("[Hub] " k " 缺失，使用默认 " def)
            gHubCfg[k] := def
            continue
        }
        if !IsInteger(v) || Integer(v) <= 0 {
            Log("[Hub] " k " 非法（必须是正整数）: " v)
            return false
        }
        gHubCfg[k] := Integer(v)
    }

    gHubCfg["Hotkey"] := hub.Has("Hotkey") ? Trim(hub["Hotkey"]) : "^!s"

    exitMode := hub.Has("OnHubExit") ? StrLower(Trim(hub["OnHubExit"])) : "stop"
    if exitMode != "stop" && exitMode != "keep" {
        Log("[Hub] OnHubExit 非法（只能是 stop 或 keep）: " exitMode)
        return false
    }
    gHubCfg["OnHubExit"] := exitMode

    ; Hub 自己要不要开机自启。缺省 = 开；只有明确写 0 才算"用户关掉了"（托盘菜单的「Hub 开机自启」改写的就是这一项）。
    ; 2026-12-04 用户反馈加上：原来 Hub 只会在迁移时写一次自启项，没有任何开关，被卫士类软件删掉后也没处看、没处开。
    gHubCfg["Autostart"] := !(hub.Has("Autostart") && Trim(hub["Autostart"]) = "0")

    return true
}

BuildProgram(name, raw) {
    known := Map("Path", 1, "Type", 1, "Args", 1, "ShowName", 1, "HideTray", 1, "SupportsManaged", 1
        , "Autostart", 1, "StartupGraceSec", 1, "LegacyAutostart", 1, "WorkDir", 1)
    for k in raw
        if !known.Has(k)
            Log("[" name "] 忽略未知配置项: " k)

    p := {Name: name}

    ; Path（必填）。缺失 / 不存在 → 只把这一个程序标成配置错误，不拖垮其它程序（PLAN §3.2.1）。
    ; 2026-12-04 审核修正：原来会拒绝加载整个配置，挪一次目录所有程序都不启动。
    path := raw.Has("Path") ? Trim(raw["Path"]) : ""
    p.Path := path
    if path = ""
        p.ConfigError := "缺少 Path"
    else if !FileExist(path)
        p.ConfigError := "Path 不存在: " path

    ; Type
    typ := raw.Has("Type") ? StrLower(Trim(raw["Type"])) : "script"
    if typ != "script" && typ != "exe" {
        Log("[" name "] Type 非法（只能是 script 或 exe）: " typ)
        return ""
    }
    p.Type := typ

    ; 布尔字段
    v := ReadBool(raw, "HideTray", 1, name)
    if v = ""
        return ""
    p.HideTray := v

    v := ReadBool(raw, "SupportsManaged", typ = "script" ? 1 : 0, name)
    if v = ""
        return ""
    p.SupportsManaged := v

    v := ReadBool(raw, "Autostart", 0, name)
    if v = ""
        return ""
    p.AutostartOnBoot := v

    ; Args（双引号必须成对；带空格的参数用双引号包起来）
    p.Args := raw.Has("Args") ? Trim(raw["Args"]) : ""
    nq := StrLen(p.Args) - StrLen(StrReplace(p.Args, '"'))
    if Mod(nq, 2) {
        Log("[" name "] Args 双引号不成对: " p.Args)
        return ""
    }

    ; ShowName
    p.ShowName := raw.Has("ShowName") && Trim(raw["ShowName"]) != "" ? Trim(raw["ShowName"]) : name

    ; StartupGraceSec
    grace := raw.Has("StartupGraceSec") ? Trim(raw["StartupGraceSec"]) : "8"
    if !IsInteger(grace) || Integer(grace) <= 0 {
        Log("[" name "] StartupGraceSec 非法: " grace)
        return ""
    }
    p.StartupGraceSec := Integer(grace)

    ; LegacyAutostart：Run:xxx / Startup:xxx / 空
    legacy := raw.Has("LegacyAutostart") ? Trim(raw["LegacyAutostart"]) : ""
    if legacy != "" {
        if !RegExMatch(legacy, "i)^(Run|Startup):(.+)$", &lm) {
            Log("[" name "] LegacyAutostart 格式非法（应为 Run:值名 或 Startup:文件名）: " legacy)
            return ""
        }
        p.LegacyKind := lm[1]
        p.LegacyName := lm[2]
    } else {
        p.LegacyKind := ""
        p.LegacyName := ""
    }

    ; WorkDir（留空 = 子程序自己所在目录）
    p.WorkDir := raw.Has("WorkDir") ? Trim(raw["WorkDir"]) : ""

    ; 运行态（不持久化）
    p.Phase := "Stopped"
    p.Pid := 0
    p.CreateTime := ""
    p.Hwnd := 0
    p.StartedAt := 0
    p.DeadlineAt := 0
    p.StableAt := 0
    p.UserStopped := false      ; 用户明确要它停：看门狗不再拉起，直到再点启动 / 重启 Hub
    p.Busy := false             ; 生命周期操作进行中（启停串行化，PLAN §3.4.4）
    p.StartedByHub := false
    p.LastForceKill := false
    p.LastNote := ""

    return p
}

ReadBool(raw, key, def, name) {
    if !raw.Has(key)
        return def
    v := StrLower(Trim(raw[key]))
    if v = "1" || v = "true" || v = "yes" || v = "on"
        return 1
    if v = "0" || v = "false" || v = "no" || v = "off"
        return 0
    Log("[" name "] " key " 非法（应为 0/1）: " v)
    return ""
}

; ---- INI 解析（自己实现，因为要枚举所有段名）----

ReadIniText(path) {
    ; 自动识别 UTF-16LE / UTF-8
    f := FileOpen(path, "r", "UTF-8")
    if !f
        return ""
    raw := f.Read()
    f.Close()
    ; 若是 UTF-16LE BOM，FileOpen 用 UTF-8 读会得到乱码；改用宽字符读
    if SubStr(raw, 1, 3) = "ï»¿" || InStr(raw, Chr(0xFFFD))
        return ReadTextFileW(path)
    return raw
}

ReadTextFileW(path) {
    f := FileOpen(path, "r", "UTF-16")
    if !f
        return ""
    t := f.Read()
    f.Close()
    return t
}

ParseIniSections(text) {
    sections := Map()
    order := []
    cur := ""
    loop parse, text, "`n", "`r" {
        line := A_LoopField
        ; 去掉 BOM 残留
        if A_Index = 1
            line := RegExReplace(line, "^\x{FEFF}")
        t := Trim(line)
        if t = "" || SubStr(t, 1, 1) = ";"
            continue
        if RegExMatch(t, "^\[(.+)\]$", &m) {
            cur := Trim(m[1])
            if !sections.Has(cur) {
                sections[cur] := Map()
                order.Push(cur)
            }
            continue
        }
        if cur = ""
            continue
        if RegExMatch(t, "^([^=]+)=(.*)$", &m) {
            key := Trim(m[1])
            val := Trim(m[2])
            sections[cur][key] := val
        }
    }
    return {Sections: sections, Order: order}
}

IsInteger(s) {
    return RegExMatch(s, "^-?\d+$") ? true : false
}

; ---- 段 C：进程身份判定 ----

DiscoverAll() {
    global gProgs
    for p in gProgs {
        st := FindProc(p)
        Log("[" p.Name "] 状态=" st.Phase " pid=" st.Pid " hwnd=" st.Hwnd
            . (st.Phase = "Running" && !st.Managed ? " 未受管" : "")
            . (st.Note != "" ? " 备注=" st.Note : ""))
    }
}

; 返回 {Phase, Pid, Hwnd, CreateTime, Managed, Note}
; Phase ∈ Running / Stopped / Unknown
; Managed：脚本版 = 命令行带没带 /include 注入文件；exe 版没法从外部判断，恒按 true
;
; 匹配顺序（PLAN §3.4.3）：
;   1) PID 记忆 + 创建时间 + hwnd 归属（热路径，纯 Win32，不碰 WMI）
;   2) exe 精确路径
;   3) 命令行按参数位置解析出脚本路径
;   4) 窗口标题 <脚本全路径> - AutoHotkey v<版本>
; ⚠️ 2026-12-04 审核实测：旧实现的第 3 级取"第一个 .ahk 参数"，对受管实例
;    （AutoHotkey64.exe /include "hub-pre.ahk" "x.ahk"）取到的是注入文件 → Hub 重启后
;    认不出自己在管的脚本子程序，把它们当"已停止"再拉一份。现在跳过 /include 的参数。
FindProc(p) {
    global gIdentity

    if p.HasProp("ConfigError")
        return {Phase: "Unknown", Pid: 0, Hwnd: 0, CreateTime: "", Managed: true, Note: "配置错误"}

    ident := gIdentity.Has(p.Name) ? gIdentity[p.Name] : {Pid: 0, CreateTime: "", Hwnd: 0, Managed: true}

    ; --- 第 1 级：PID 记忆 + 创建时间 + hwnd 归属 ---
    if ident.Pid > 0 {
        if ProcessExist(ident.Pid) {
            ct := GetProcessCreateTime(ident.Pid)
            if ct = ""
                return {Phase: "Unknown", Pid: 0, Hwnd: 0, CreateTime: "", Managed: ident.Managed, Note: "无法读取进程创建时间"}
            if ct = ident.CreateTime {
                owned := false
                if ident.Hwnd && DllCall("IsWindow", "Ptr", ident.Hwnd, "Int") {
                    ; wpid 必须先声明：DllCall 的 UInt* 输出参数要求变量已存在
                    wpid := 0
                    if DllCall("GetWindowThreadProcessId", "Ptr", ident.Hwnd, "UInt*", &wpid, "UInt")
                        owned := (wpid = ident.Pid)
                }
                if owned
                    return {Phase: "Running", Pid: ident.Pid, Hwnd: ident.Hwnd, CreateTime: ct, Managed: ident.Managed, Note: "PID 记忆命中"}
                ; hwnd 不在了但进程还在（刚启动 / 它自己 Reload 过）：再找一次
                h := FindHwndByPid(ident.Pid)
                if h {
                    ident.Hwnd := h
                    return {Phase: "Running", Pid: ident.Pid, Hwnd: h, CreateTime: ct, Managed: ident.Managed, Note: "PID 命中，hwnd 重取"}
                }
                return {Phase: "Unknown", Pid: ident.Pid, Hwnd: 0, CreateTime: ct, Managed: ident.Managed, Note: "进程在但主窗口找不到"}
            }
            ; PID 还在但创建时间不符 → PID 被系统回收复用给了别的进程
            Log("[" p.Name "] PID " ident.Pid " 创建时间不符，判定 PID 复用，改走枚举")
        }
        ident.Pid := 0
        ident.CreateTime := ""
        ident.Hwnd := 0
    }

    ; --- 第 2~4 级：枚举所有 AHK 主窗口（仅 PID 记忆失效时才会走到）---
    DetectHiddenWindows(true)
    myPath := StrLower(p.Path)
    titlePrefix := p.Path " - AutoHotkey v"
    candidates := []
    for hw in WinGetList("ahk_class AutoHotkey") {
        if hw = A_ScriptHwnd
            continue
        pid := 0
        try pid := WinGetPID(hw)
        if !pid
            continue

        title := ""
        try title := WinGetTitle(hw)

        matched := false
        ; 2) exe 精确路径（编译版的主窗口标题也是 exe 全路径）
        exePath := GetProcessImagePath(pid)
        if exePath != "" && StrLower(exePath) = myPath
            matched := true
        ; 4) 窗口标题（AHK 自己的 #SingleInstance 就是靠这个标题认同类实例的；实测 v2.0.30 格式如此）
        if !matched && SubStr(title, 1, StrLen(titlePrefix)) = titlePrefix
            matched := true
        ; 3) 命令行按参数位置解析
        cmdLine := ""
        if !matched && p.Type = "script" {
            cmdLine := GetProcessCmdLine(pid)
            sp := ExtractScriptPathFromCmd(cmdLine)
            if sp != "" && StrLower(sp) = myPath
                matched := true
        }
        if !matched
            continue

        ; 受管判定（脚本版：命令行里带 /include <注入文件>）
        if p.Type = "script" && cmdLine = ""
            cmdLine := GetProcessCmdLine(pid)
        managed := p.Type = "script" ? IsManagedCmdLine(cmdLine) : true
        candidates.Push({Pid: pid, Hwnd: hw, CreateTime: GetProcessCreateTime(pid), Managed: managed})
    }

    if candidates.Length = 0
        return {Phase: "Stopped", Pid: 0, Hwnd: 0, CreateTime: "", Managed: true, Note: "枚举无候选"}
    if candidates.Length > 1
        return {Phase: "Unknown", Pid: 0, Hwnd: 0, CreateTime: "", Managed: true
            , Note: "发现 " candidates.Length " 个候选，拒绝自动判断"}

    c := candidates[1]
    if c.CreateTime = ""
        return {Phase: "Unknown", Pid: c.Pid, Hwnd: 0, CreateTime: "", Managed: c.Managed, Note: "候选唯一但创建时间读取失败"}

    gIdentity[p.Name] := {Pid: c.Pid, CreateTime: c.CreateTime, Hwnd: c.Hwnd, Managed: c.Managed}
    return {Phase: "Running", Pid: c.Pid, Hwnd: c.Hwnd, CreateTime: c.CreateTime, Managed: c.Managed, Note: "枚举匹配"}
}

FindHwndByPid(pid) {
    DetectHiddenWindows(true)
    for hw in WinGetList("ahk_class AutoHotkey") {
        p := 0
        try p := WinGetPID(hw)
        if p = pid
            return hw
    }
    return 0
}

; 进程创建时间（GetProcessTimes 的 FILETIME）。失败返回 ""（调用方必须当作 Unknown，不能当作"不存在"）。
; 2026-12-04 审核实测：原实现走 WMI（Win32_Process.CreationDate）每次 94ms，看门狗和管理页刷新都在热路径上；
; 换成纯 Win32 后 0ms，而且不再依赖 WMI 服务。
GetProcessCreateTime(pid) {
    h := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "Ptr", pid, "Ptr")
    if !h
        return ""
    buf := Buffer(32, 0)
    ok := DllCall("GetProcessTimes", "Ptr", h, "Ptr", buf.Ptr, "Ptr", buf.Ptr + 8, "Ptr", buf.Ptr + 16, "Ptr", buf.Ptr + 24, "Int")
    DllCall("CloseHandle", "Ptr", h)
    return ok ? String(NumGet(buf, 0, "Int64")) : ""
}

GetProcessImagePath(pid) {
    ; QueryFullProcessImageNameW（长度参数按"字符数"计，别和字节数弄混）
    h := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "Ptr", pid, "Ptr")
    if !h
        return ""
    buf := Buffer(2048, 0)
    chars := 1024
    ok := DllCall("QueryFullProcessImageNameW", "Ptr", h, "UInt", 0, "Ptr", buf.Ptr, "UInt*", &chars, "Int")
    DllCall("CloseHandle", "Ptr", h)
    return ok ? StrGet(buf, "UTF-16") : ""
}

GetProcessCmdLine(pid) {
    ; 2026-12-04 审核修正：原来走 WMI（Win32_Process.CommandLine，实测约 100ms/次）。管理页每 2 秒刷新一轮，
    ; 每个"没被 PID 记忆命中"的脚本程序都要枚举所有 AHK 窗口逐个取命令行，界面线程被 WMI 占满
    ; （实测管理页首次构建要 1 秒以上）。改用 NtQueryInformationProcess(ProcessCommandLineInformation)：
    ; 纯本地调用，毫秒级，也不依赖 WMI 服务。
    h := DllCall("OpenProcess", "UInt", 0x0400 | 0x0010, "Int", 0, "Ptr", pid, "Ptr")   ; QUERY_LIMITED_INFORMATION | VM_READ
    if !h
        return ""
    cmd := ""
    ; 输出缓冲区 = UNICODE_STRING 头 + 命令行正文（Buffer 指向这同一块缓冲区的内部，不用再 ReadProcessMemory）。
    ; 缓冲区给小了返回 STATUS_INFO_LENGTH_MISMATCH；64KB 能装下命令行上限（32767 字符）。
    size := 65536
    buf := Buffer(size, 0)
    retLen := 0
    status := DllCall("ntdll\NtQueryInformationProcess", "Ptr", h, "Int", 60, "Ptr", buf.Ptr, "UInt", size, "UInt*", &retLen, "UInt")
    if status = 0 {
        len := NumGet(buf, 0, "UShort")        ; 字节数
        pBuf := NumGet(buf, A_PtrSize = 8 ? 8 : 4, "Ptr")
        if len > 0 && pBuf
            cmd := StrGet(pBuf, len // 2, "UTF-16")
    }
    DllCall("CloseHandle", "Ptr", h)
    if cmd != "" || status != 0xC0000003      ; STATUS_INVALID_INFO_CLASS：老系统不认这个信息类，才退回 WMI
        return cmd
    try {
        wmi := ComObjGet("winmgmts:\\.\root\cimv2")
        q := wmi.ExecQuery("SELECT CommandLine FROM Win32_Process WHERE ProcessId=" pid)
        for item in q
            return item.CommandLine
    }
    return ""
}

IsManagedCmdLine(cmdLine) {
    if cmdLine = ""
        return false
    low := StrLower(cmdLine)
    return InStr(low, "/include") && InStr(low, StrLower(PreFile())) ? true : false
}

; 从命令行里按"参数位置"取出脚本路径：跳过开关，以及 /include、/iLib 后面跟的文件（它们也以 .ahk 结尾）
ExtractScriptPathFromCmd(cmd) {
    skipNext := false
    for tok in TokenizeCmdLine(cmd) {
        if skipNext {
            skipNext := false
            continue
        }
        c := SubStr(tok, 1, 1)
        if c = "/" || c = "-" {
            low := StrLower(tok)
            if low = "/include" || low = "/ilib"
                skipNext := true
            continue
        }
        if RegExMatch(tok, "i)\.ahk$")
            return tok
    }
    return ""
}

; 把命令行切成参数（处理双引号；够用即可，不是完整的 CommandLineToArgvW）
TokenizeCmdLine(cmd) {
    toks := []
    cur := ""
    started := false
    inQ := false
    len := StrLen(cmd)
    Loop len {
        ch := SubStr(cmd, A_Index, 1)
        if inQ {
            if ch = '"'
                inQ := false
            else
                cur .= ch
        } else if ch = '"' {
            inQ := true
            started := true
        } else if ch = " " || ch = "`t" {
            if started {
                toks.Push(cur)
                cur := ""
                started := false
            }
        } else {
            cur .= ch
            started := true
        }
    }
    if started
        toks.Push(cur)
    return toks
}

PrintStatus() {
    global gProgs, gHubCfg
    out := "纳管程序清单：`n"
    for p in gProgs {
        st := FindProc(p)
        out .= "  " p.ShowName "`n"
        out .= "    路径: " p.Path "`n"
        out .= "    类型: " p.Type "  HideTray=" p.HideTray "  SupportsManaged=" p.SupportsManaged "`n"
        out .= "    自启: " (p.AutostartOnBoot ? "是" : "否") "  宽限=" p.StartupGraceSec "s`n"
        out .= "    旧自启: " (p.LegacyKind != "" ? p.LegacyKind ":" p.LegacyName : "（无）") "`n"
        if p.HasProp("ConfigError")
            out .= "    ✖ 配置错误: " p.ConfigError "`n"
        out .= "    状态: " st.Phase "  PID=" st.Pid "  HWND=" st.Hwnd
            . (st.Phase = "Running" ? (st.Managed ? "  受管" : "  未受管") : "")
            . (st.Note != "" ? "  （" st.Note "）" : "") "`n"
    }
    out .= "Hub 自启项: " (HubAutostartExists() ? "有" : "无") "  （配置 [Hub] Autostart=" (gHubCfg["Autostart"] ? "1" : "0") "）`n"
    Log(out)
    ; 没有任何 GUI 时让用户能看到结果：写一个状态文件
    try FileDelete(A_ScriptDir "\logs\last-status.txt")
    try FileAppend(out, A_ScriptDir "\logs\last-status.txt", "UTF-8")
}

; ============================================================
; 段 D：注入 / 启动 / 停止
; ============================================================

PreFile() => A_ScriptDir "\hub-pre.ahk"

; 注入前置文件的内容（硬编码，自愈用；不要在 hub-pre.ahk 里放其它东西，见 PLAN §2.2 边界约束）
; AHK v2 字符串里双引号用 "" 转义，不是 \"
;
; 为什么必须有 TrayTip 转发桩（0.1.4）：
; #NoTrayIcon 让子脚本 A_IconHidden=1，而官方文档 lib/TrayTip.md 明写「脚本没有托盘图标时
; TrayTip 无效」——于是 Hub 拉起的脚本（dsh-web-tray 的一键更新结果、web-monitor 的告警）
; 一律静默，用户以为程序卡住了。实测（2026-12-14）：同一个脚本不带 /include 时能收到
; Shell_NotifyIcon 的 NIN_BALLOONSHOW(1026)，带 /include 时一条都没有。
; 修法：在注入文件里把内置 TrayTip 换成同名桩（v2 允许脚本函数覆盖内置函数），
; 参数签名保持一致，内容打包成 WM_COPYDATA 发给宿主，由宿主的托盘图标显示。
; ⚠️ 由此新增一条边界约束：子脚本自己不得再定义名为 TrayTip 的函数（会报
; "This function declaration conflicts with an existing Func"，实测）。
PreFileContent() {
    q := Chr(34)
    return "#NoTrayIcon`r`n"
        . "EnvSet(" q "AHKMANAGED" q ", " q "1" q ")`r`n"
        . "`r`n"
        . "; ---- 通知转发桩：子脚本没有托盘图标，TrayTip 必然静默；改由宿主统一显示 ----`r`n"
        . "; 参数与内置函数一致（Text, Title, Options）；内容经 WM_COPYDATA 交宿主，`r`n"
        . "; 宿主不在（AHK_HUB_PATH 为空 / 找不到窗口）时静默丢弃，行为与原来一致。`r`n"
        . "TrayTip(Text := " q q ", Title := " q q ", Options := 0) {`r`n"
        . "    try {`r`n"
        . "        if (Text = " q q " && Title = " q q ")`r`n"
        . "            return                  `; 空调用 = 要求本地隐藏，本进程无图标可隐藏`r`n"
        . "        hub := EnvGet(" q "AHK_HUB_PATH" q ")`r`n"
        . "        if (hub = " q q ")`r`n"
        . "            return`r`n"
        . "        prefix := hub " q " - AutoHotkey v" q "`r`n"
        . "        target := 0`r`n"
        . "        prevDHW := DetectHiddenWindows(true)   `; 宿主主窗口是隐藏窗口：查找+发送都要开着`r`n"
        . "        try {`r`n"
        . "            for h in WinGetList(" q "ahk_class AutoHotkey" q ") {`r`n"
        . "                t := " q q "`r`n"
        . "                try t := WinGetTitle(h)`r`n"
        . "                if (SubStr(t, 1, StrLen(prefix)) = prefix) {`r`n"
        . "                    target := h`r`n"
        . "                    break`r`n"
        . "                }`r`n"
        . "            }`r`n"
        . "            if !target`r`n"
        . "                return`r`n"
        . "            `; 顺序 = 名字 ␁ 标题 ␁ 选项 ␁ 正文：正文放最后，里面就算有 Chr(1) 也不会拆错`r`n"
        . "            payload := A_ScriptName Chr(1) Title Chr(1) String(Options) Chr(1) Text`r`n"
        . "            cd := Buffer(A_PtrSize * 3, 0)`r`n"
        . "            NumPut(" q "Ptr" q ", 0, cd, 0)`r`n"
        . "            NumPut(" q "UInt" q ", (StrLen(payload) + 1) * 2, cd, A_PtrSize)`r`n"
        . "            NumPut(" q "Ptr" q ", StrPtr(payload), cd, A_PtrSize * 2)`r`n"
        . "            `; WM_COPYDATA：必须 SendMessage（PostMessage 时缓冲区可能先被释放）`r`n"
        . "            `; 超时 500ms：宿主被长时间 Sleep 时宁可丢一条通知，也别把调用方卡太久`r`n"
        . "            SendMessage(0x4A, 0, cd, , " q "ahk_id " q " target, , , , 500)`r`n"
        . "        } finally {`r`n"
        . "            DetectHiddenWindows(prevDHW)   `; 还原成调用方原来的设置，别污染子脚本`r`n"
        . "        }`r`n"
        . "    } catch {`r`n"
        . "        `; 通知失败绝不能拦住调用方（更新收尾等关键路径就在调用点之后）`r`n"
        . "    }`r`n"
        . "}`r`n"
}

; 原子写入：先写 .tmp 再 FileMove 覆盖，避免子进程读到半写入文件（PLAN Q3）
EnsurePreFile() {
    pf := PreFile()
    want := PreFileContent()

    ; 读现有内容比对（避免无谓写盘）
    have := ""
    if FileExist(pf) {
        try {
            fh := FileOpen(pf, "r", "UTF-8")
            if fh {
                have := fh.Read()
                fh.Close()
            }
        }
    }
    if have = want
        return true

    tmp := pf ".tmp"
    try FileDelete(tmp)
    ok := false
    try {
        FileAppend(want, tmp, "UTF-8")
        FileMove(tmp, pf, 1)      ; 1 = 覆盖
        ok := true
    } catch as e {
        Log("注入文件写入失败: " e.Message)
        try FileDelete(tmp)
    }
    if ok
        Log("注入文件已重建: " pf)
    return ok
}

; 构造启动命令行。managed=false 时不注入（只用于回滚后按原方式拉起）。
BuildCmdLine(p, managed := true) {
    parts := []
    if p.Type = "script" {
        parts.Push(Quote(A_AhkPath))
        if managed {
            parts.Push("/include")
            parts.Push(Quote(PreFile()))
        }
        parts.Push(Quote(p.Path))
    } else {
        parts.Push(Quote(p.Path))
    }
    for a in TokenizeCmdLine(p.Args)
        parts.Push(QuoteArg(a))
    return Join(parts, " ")
}

Quote(s) => Chr(34) s Chr(34)

; 含空白或引号的参数要整体加引号；内部引号按 Windows 命令行规则写成 \"
QuoteArg(a) {
    if !RegExMatch(a, '[ \t"]')
        return a
    return '"' StrReplace(a, '"', '\"') '"'
}

Join(arr, sep) {
    out := ""
    for i, v in arr {
        if i > 1
            out .= sep
        out .= v
    }
    return out
}

DirOf(path) {
    dir := ""
    SplitPath(path, , &dir)
    return dir
}

; 启动一个程序。返回 {ok: bool, msg: str}
; 所有启动路径（开机 / 看门狗 / 管理页）的统一入口（PLAN §3.4.4、§3.4.5）：
;   ① 正在被别的线程启停 → 不并发；② 自己先查一遍，绝不盲启
;   （#SingleInstance Force 的程序被重复启动会换掉健康实例；Ignore 的会静默退出并被误判为启动失败）
StartOne(p) {
    if p.HasProp("ConfigError")
        return {ok: false, msg: "配置错误：" p.ConfigError}
    if p.Busy
        return {ok: false, msg: "操作进行中，请稍后再试"}
    st := FindProc(p)
    if st.Phase = "Running"
        return {ok: false, msg: "已在运行（PID " st.Pid "），复用现有实例"}
    if st.Phase = "Unknown"
        return {ok: false, msg: "状态未知（" st.Note "），拒绝启动"}

    p.Busy := true
    try r := StartOneInner(p)
    catch as e {
        Log("[" p.Name "] 启动异常: " e.Message " @ " e.Line)
        r := {ok: false, msg: "启动异常: " e.Message}
    }
    p.Busy := false
    return r
}

StartOneInner(p) {
    global gIdentity, gHubCfg

    ; 注入文件必须存在（每次启动前都检查，不只宿主启动时）
    if p.Type = "script" && !EnsurePreFile()
        return {ok: false, msg: "注入文件不可用，拒绝启动（避免图标复活）"}

    cmd := BuildCmdLine(p)
    workDir := p.WorkDir != "" ? p.WorkDir : DirOf(p.Path)

    ; exe 类子程序靠环境变量 AHKMANAGED=1 自己隐藏图标；脚本类靠 /include 的 hub-pre.ahk 在自己进程里设。
    ; 子进程继承 Hub 的环境，所以启动前设、启动后立刻清掉（不让"按原方式启动"误继承）。
    ; 2026-12-04 审核修正：原来 Hub 从没设过这个变量，由 Hub 拉起的 exe 图标根本不会隐藏。
    ;
    ; AHK_HUB_PATH（0.1.4）：注入文件里的 TrayTip 转发桩靠它定位宿主主窗口。
    ; 子脚本没有托盘图标 → 内置 TrayTip 静默（官方 lib/TrayTip.md），通知必须转给 Hub 才看得见。
    EnvSet("AHKMANAGED", "1")
    EnvSet("AHK_HUB_PATH", A_ScriptFullPath)
    pid := 0
    try {
        ; AHK v2 Run 支持输出 pid；不经过 shell，所以 /include 不会被 MSYS 改写
        Run(cmd, workDir, , &pid)
    } catch as e {
        EnvSet("AHKMANAGED", "")
        EnvSet("AHK_HUB_PATH", "")
        Log("[" p.Name "] 启动失败: " e.Message " | 命令: " cmd)
        return {ok: false, msg: "Run 失败: " e.Message}
    }
    EnvSet("AHKMANAGED", "")
    EnvSet("AHK_HUB_PATH", "")

    if !pid
        return {ok: false, msg: "Run 未返回 PID"}

    ; 记录身份：创建时间必须立刻取到，否则下次 FindProc 会误判 PID 复用并重复拉起
    ; （2026-12-04 实测踩中：留空导致每轮都拉起新实例，3 个并存）
    ct := ""
    loop 10 {
        ct := GetProcessCreateTime(pid)
        if ct != ""
            break
        Sleep(100)
    }
    if ct = "" {
        Log("[" p.Name "] 警告：无法读取新进程创建时间，本次不登记身份（下次将走完整枚举）")
        if gIdentity.Has(p.Name)
            gIdentity.Delete(p.Name)
    } else {
        gIdentity[p.Name] := {Pid: pid, CreateTime: ct, Hwnd: 0, Managed: true}
    }
    p.Phase := "Starting"
    p.Pid := pid
    p.StartedAt := A_TickCount
    p.DeadlineAt := A_TickCount + p.StartupGraceSec * 1000
    p.StableAt := A_TickCount + gHubCfg["StableSec"] * 1000
    p.UserStopped := false
    p.StartedByHub := true

    Log("[" p.Name "] 已启动 PID=" pid " 宽限=" p.StartupGraceSec "s")
    Log("[" p.Name "] 命令: " cmd)
    return {ok: true, msg: "已启动 PID=" pid}
}

; 停止一个程序。返回值四态可区分：已停止 / 已强杀 / 未运行 / （拒绝原因）
; byUser=true 表示这是用户在管理页点的停止：先立意图再动手，看门狗此后不再拉起它
; （2026-12-04 审核修正：原来看门狗 5 秒内就把它拉回来，"停止"形同虚设）
StopOne(p, byUser := false) {
    if byUser
        p.UserStopped := true
    if p.HasProp("ConfigError")
        return "配置错误，拒绝停止"
    if p.Busy
        return "操作进行中，拒绝停止"
    p.Busy := true
    try r := StopOneInner(p)
    catch as e {
        Log("[" p.Name "] 停止异常: " e.Message " @ " e.Line)
        r := "停止异常: " e.Message
    }
    p.Busy := false
    return r
}

StopOneInner(p) {
    global gIdentity

    st := FindProc(p)
    if st.Phase = "Stopped" {
        MarkStopped(p)
        return "未运行"
    }
    if st.Phase = "Unknown"
        return "状态未知（" st.Note "），拒绝停止"

    hwnd := st.Hwnd
    pid := st.Pid
    if !hwnd
        return "状态未知（无主窗口），拒绝停止"

    ; 归属校验，防 PID 回收误杀
    wpid := 0
    DllCall("GetWindowThreadProcessId", "Ptr", hwnd, "UInt*", &wpid, "UInt")
    if wpid != pid
        return "身份不符，拒绝停止"

    ; 发 WM_CLOSE（目标收到后走 OnExit reason=Close，能做自己的清理）
    try PostMessage(0x10, 0, 0, , "ahk_id " hwnd)
    Log("[" p.Name "] 已发送 WM_CLOSE pid=" pid " hwnd=" hwnd)

    ; 最多等 3 秒
    deadline := A_TickCount + 3000
    while A_TickCount < deadline {
        Sleep(100)
        if !ProcessExist(pid) {
            MarkStopped(p)
            p.LastForceKill := false
            Log("[" p.Name "] 已正常退出")
            return "已停止"
        }
    }

    ; 强杀前再确认同一进程
    ct1 := GetProcessCreateTime(pid)
    if ct1 = "" || ct1 != st.CreateTime
        return "进程已变化，放弃强杀"

    try ProcessClose(pid)
    Sleep(200)
    if !ProcessExist(pid) {
        MarkStopped(p)
        p.LastForceKill := true       ; 强杀可能在目标里留下孤儿（如 dsh 的 node 服务），管理页标出来
        Log("[" p.Name "] 已强杀（WM_CLOSE 超时）pid=" pid)
        return "已强杀"
    }
    return "强杀失败"
}

MarkStopped(p) {
    global gIdentity
    p.Phase := "Stopped"
    p.Pid := 0
    p.Hwnd := 0
    p.StartedByHub := false
    if gIdentity.Has(p.Name)
        gIdentity.Delete(p.Name)
}

; 宿主启动时按配置拉起 / 收养 Autostart=1 的程序
StartChildren() {
    global gProgs, gBreaker
    for p in gProgs {
        if !p.AutostartOnBoot || p.HasProp("ConfigError")
            continue
        p.UserStopped := false
        if gBreaker.Has(p.Name) && gBreaker[p.Name].Tripped {
            ; 熔断中（状态文件恢复的）：启动时不拉起，等失败窗口过期由看门狗自动再试
            Log("[" p.Name "] 熔断中，本次启动不拉起（失败窗口过期后看门狗自动再试，或管理页『重置熔断』）")
            continue
        }
        st := FindProc(p)
        if st.Phase = "Running" {
            ; 已在跑：受管的直接收养（不重启）。
            ; 未受管（图标露着）的脚本实例 → 转成受管：停掉再由 Hub 拉起。
            ; exe 类没法从外部判断受管与否，一律收养（强停 BossKey 这类程序会把它藏着的窗口放出来）。
            if !st.Managed && p.HideTray && p.SupportsManaged && p.Type = "script" {
                Log("[" p.Name "] 发现在跑但未受管的实例（PID " st.Pid "，图标可见），转为受管")
                r := StopOne(p)
                if InStr(r, "已停止") || InStr(r, "已强杀") || r = "未运行" {
                    StartOne(p)
                    Sleep(1000)
                } else {
                    Log("[" p.Name "] 未受管实例停不掉（" r "），保持原样，不重复启动")
                }
                continue
            }
            Log("[" p.Name "] 已在运行（PID " st.Pid "），不重复启动")
            continue
        }
        if st.Phase = "Unknown" {
            Log("[" p.Name "] 状态未知（" st.Note "），不启动")
            continue
        }
        StartOne(p)
        Sleep(2000)
    }
}

; 以"原方式"启动（不注入、不带 AHKMANAGED）：只在回滚时用
StartStandalone(p) {
    cmd := BuildCmdLine(p, false)
    workDir := p.WorkDir != "" ? p.WorkDir : DirOf(p.Path)
    pid := 0
    ; 与 StartOneInner 对称地把两个注入标记都清掉：这里是"按原方式启动"（回滚用），
    ; 子进程不该继承任何一个，否则它的 TrayTip 桩会把通知发回宿主，行为就不再是"原方式"。
    EnvSet("AHKMANAGED", "")
    EnvSet("AHK_HUB_PATH", "")
    try Run(cmd, workDir, , &pid)
    catch as e {
        Log("[" p.Name "] 按原方式启动失败: " e.Message)
        return 0
    }
    Log("[" p.Name "] 已按原方式启动（图标可见）PID=" pid)
    return pid
}

; ============================================================
; 段 E：菜单代理
; ============================================================

; 让目标程序弹出它自己的原生菜单
ProxyMenu(p) {
    global gReconcileWatch

    if p.HasProp("ConfigError") {
        Notify(p.ShowName " 配置错误，无法操作：" p.ConfigError)
        return
    }
    st := FindProc(p)
    if st.Phase != "Running" {
        Notify(p.ShowName " 当前状态：" StateText(p, st) "，无法弹出菜单")
        return
    }

    hwnd := st.Hwnd
    Log("[" p.Name "] 代理弹出菜单 hwnd=" hwnd)

    ; 关键（阶段 2 实测）：目标的菜单是模态的。发完消息后本线程不能再 Sleep/等待，
    ; 否则会卡在菜单的消息循环里；若宿主此时被关闭，菜单会永久残留在屏幕上。
    PostMessage(0x404, 0, 0x204, , "ahk_id " hwnd)   ; WM_RBUTTONDOWN
    PostMessage(0x404, 0, 0x205, , "ahk_id " hwnd)   ; WM_RBUTTONUP

    ; 菜单关闭后立刻协调一次旧自启项（用户可能刚点了它自己的"开机自启"，PLAN §3.8.4 第 2 时机）。
    ; 不用固定延时：每秒看一次该进程的菜单窗口在不在，一消失就协调。
    gReconcileWatch.Pid := st.Pid
    gReconcileWatch.StartedAt := A_TickCount
    gReconcileWatch.Until := A_TickCount + 120000
    gReconcileWatch.SeenOpen := false
    SetTimer(ReconcileWatchTick, 1000)
}

ReconcileWatchTick() {
    global gReconcileWatch, gMigrated

    w := gReconcileWatch
    now := A_TickCount
    if MenuOpenForPid(w.Pid) {
        w.SeenOpen := true
        if now < w.Until
            return
    } else if !w.SeenOpen && now < w.StartedAt + 4000 {
        return      ; 菜单可能还没弹出来，再等等
    }
    SetTimer(ReconcileWatchTick, 0)
    if gMigrated
        ReconcileLegacy()
}

; 数组里有没有这个值（v2.0 没有 HasValue，那是 v2.1 才加的）
InArray(arr, val) {
    for v in arr
        if v = val
            return true
    return false
}

; 该进程有没有"正在显示"的弹出菜单（只认可见的，不受 DetectHiddenWindows 当前状态影响）
MenuOpenForPid(pid) {
    if !pid
        return false
    for h in WinGetList("ahk_class #32768") {
        if !DllCall("IsWindowVisible", "Ptr", h, "Int")
            continue
        p := 0
        try p := WinGetPID(h)
        if p = pid
            return true
    }
    return false
}

; 退出/异常前兜底：若屏幕上有残留的原生菜单，先发 ESC 关掉
; （阶段 2 实测：代理后宿主被杀会导致菜单永久残留）
; 只关 Hub 自己或纳管程序的菜单，不动用户在别的软件里正开着的右键菜单。
CloseAnyStrayMenu() {
    global gProgs

    pids := [ProcessExist()]      ; AHK v2 没有 A_Pid；不带参数的 ProcessExist() 返回自己的 PID
    for p in gProgs {
        st := FindProc(p)
        if st.Pid
            pids.Push(st.Pid)
    }
    for h in WinGetList("ahk_class #32768") {
        pid := 0
        try pid := WinGetPID(h)
        if !pid || !InArray(pids, pid)
            continue
        Log("检测到残留原生菜单 hwnd=" h "，发送 ESC 关闭")
        try {
            PostMessage(0x100, 0x1B, 0, , "ahk_id " h)
            PostMessage(0x101, 0x1B, 0, , "ahk_id " h)
        }
    }
}

; ============================================================
; 段 F：托盘
; ============================================================

; 给托盘菜单的某一行做回调：点这一行 = 弹这个程序的原生菜单。
; 必须经一次函数调用把程序对象交给闭包。2026-12-05 实测（AHK 2.0.30）：闭包直接捕获 for 的循环变量，
; 循环一结束该变量就被清空，点任何一行都报 "This local variable has not been assigned a value"
; （托盘里的程序行从上线起就没弹过菜单）；在循环体里另外赋值也不行——各行闭包共享同一个变量，
; 全指向最后一个程序。每次函数调用有自己的参数变量，闭包捕获它才各行独立。
TrayProxyFor(prog) {
    return (*) => ProxyMenu(prog)
}

BuildTrayMenu() {
    global gProgs

    A_TrayMenu.Delete()

    ; 每个程序一行：点它 = 弹它的原生菜单
    for p in gProgs
        A_TrayMenu.Add(StatusDot(p) "  " p.ShowName, TrayProxyFor(p))

    A_TrayMenu.Add()
    A_TrayMenu.Add("全部启动", (*) => StartAll())
    A_TrayMenu.Add("全部停止", (*) => StopAll())
    A_TrayMenu.Add()
    A_TrayMenu.Add("管理页面", (*) => ShowManager())
    A_TrayMenu.Add("重置全部熔断", (*) => ResetAllBreakers())
    A_TrayMenu.Default := "管理页面"      ; 左键单击默认项（配合 ClickCount:=1）
    A_TrayMenu.ClickCount := 1            ; 单击即触发默认项
    A_TrayMenu.Add()
    ; Hub 自己的开机自启开关（勾选态 = 注册表里那一项现在在不在，每次右键重建时实时读）
    A_TrayMenu.Add("Hub 开机自启", (*) => ToggleHubAutostart())
    if HubAutostartExists()
        A_TrayMenu.Check("Hub 开机自启")
    A_TrayMenu.Add("编辑配置", (*) => EditConfigFile())
    A_TrayMenu.Add("查看日志", (*) => ViewLog())
    A_TrayMenu.Add("重载配置", (*) => ReloadHub())
    A_TrayMenu.Add()
    A_TrayMenu.Add("关于 AHK Hub", (*) => ShowAbout())
    A_TrayMenu.Add()
    A_TrayMenu.Add("退出", (*) => ExitHub())
}

StatusDot(p) {
    global gBreaker
    if p.HasProp("ConfigError")
        return "✖"
    tripped := gBreaker.Has(p.Name) && gBreaker[p.Name].Tripped
    st := FindProc(p)
    if tripped && st.Phase != "Running"
        return "⚠"
    switch st.Phase {
        case "Running":
            return StartingNow(p) ? "◐" : "●"
        case "Stopped":
            return "○"
        case "Unknown":
            return "❓"
    }
    return "·"
}

StartAll() {
    global gProgs
    for p in gProgs {
        if p.HasProp("ConfigError")
            continue
        p.UserStopped := false
        ResetBreaker(p, true)   ; 全部启动 = 每个程序新的一轮（否则熔断中的程序起了也没人管）
        r := StartOne(p)
        if r.ok
            Sleep(2000)     ; 逐个启动，避免抢 CPU
    }
    RefreshTrayMenu()
}

StopAll() {
    global gProgs
    for p in gProgs
        StopOne(p, true)
    RefreshTrayMenu()
}

; 重建托盘菜单（状态圆点才是实时的）。整个重建在 Critical 里完成：
; A_TrayMenu.Delete() 之后到 Add 完之前，不能有任何线程 / 消息插进来，否则弹出去的就是半截菜单。
RefreshTrayMenu() {
    Critical "On"
    try BuildTrayMenu()
    finally Critical "Off"
}

EditConfigFile() {
    global gCfgPath
    try Run(Quote(gCfgPath))
}

ViewLog() {
    global gLogFile
    try Run(Quote(gLogFile))
}

ReloadHub() {
    Reload()
}

ShowAbout() {
    global VERSION
    MsgBox("AHK Hub " VERSION "`n`nAHK v2 小软件托盘聚合管理器`n`n"
        . "设计文档: PLAN.md`n日志: logs\`n配置: ahk-hub.ini", "关于 AHK Hub")
}

KeepChildrenOnExit() {
    global gKeepChildren, gHubCfg
    return gKeepChildren || gHubCfg["OnHubExit"] = "keep"
}

ExitHub() {
    global gProgs

    ; 先清残留菜单（阶段 2 实测：代理后宿主退出会留菜单）
    CloseAnyStrayMenu()

    if !KeepChildrenOnExit() {
        ; 按依赖逆序停止（dsh-web-tray 依赖它自己的 dsh；web-monitor 独立；BossKey 独立）
        Log("宿主退出：按依赖逆序停止子程序")
        i := gProgs.Length
        while i >= 1 {
            StopOne(gProgs[i])
            i -= 1
        }
    } else {
        Log("宿主退出：保留子程序（--keep-children-on-exit 或 OnHubExit=keep）")
    }
    ExitApp(0)
}

; 异常退出兜底（Reload / 系统关闭等）
OnHubExit(Reason, *) {
    if Reason = "Reload"
        return 0        ; Reload 不清理，免得热键重设时丢状态
    try CloseAnyStrayMenu()
    return 0
}

; ---- 托盘消息处理 ----
; 注：左键单击走 A_TrayMenu.Default + ClickCount:=1（AHK 原生支持）。这里不吞任何消息。
OnTrayMsg(wParam, lParam, msg, hwnd) {
    if hwnd != A_ScriptHwnd
        return
    ; 在"右键抬起"这条消息里重建：AHK 就在它的默认处理里弹菜单，所以弹出来的一定是刚重建完的菜单
    ; （状态圆点实时）。返回空 = 交给 AHK 默认处理去弹菜单。
    ; ⚠️ 不能挂在"右键按下"(0x204)上：2026-12-04 实测，重建一旦超过 15ms（AHK 默认的可中断间隔），
    ;    "抬起"消息就会插进来，把 A_TrayMenu.Delete() 之后只 Add 了一半的菜单弹出去 ——
    ;    用户看到只有两三项的残缺菜单（连开 10 次出现 2 次）。
    ; 0x7B = WM_CONTEXTMENU（键盘 / Win+B 方式唤出）。
    if lParam = 0x205 || lParam = 0x7B {
        if MenuOpenForPid(ProcessExist())
            return          ; 已经有菜单开着自己又收到一条：别去动正在显示的菜单对象
        try RefreshTrayMenu()
        catch as e
            Log("刷新托盘菜单失败: " e.Message)
    }
}

ShowHubMenu(*) {
    RefreshTrayMenu()
    A_TrayMenu.Show()
}

; ============================================================
; 段 G：管理页面（左键）
; 设计约束（PLAN §3.9）：
;   - 只创建一个 GUI 实例，关闭时 Hide() 不 Destroy()
;   - 隐藏时停止刷新；重新打开时立即刷新
;   - 不每秒调 WMI；不销毁重建 ListView（就地更新）
; ============================================================

EnsureGui() {
    global gGui, gLv, gNotice, gKeepWarn

    if IsObject(gGui) && gGui.Hwnd
        return

    gGui := Gui("+Resize +MinSize640x360", "AHK Hub — 程序管理")
    gGui.SetFont("s10", "Microsoft YaHei UI")

    gLv := gGui.Add("ListView", "xm ym w940 h300", ["程序", "状态", "PID", "内存", "自启", "说明"])
    gLv.OnEvent("DoubleClick", OnLvDoubleClick)

    gGui.Add("Button", "xm y+8 w80 Default", "启动").OnEvent("Click", BtnStart)
    gGui.Add("Button", "x+6 w80", "停止").OnEvent("Click", BtnStop)
    gGui.Add("Button", "x+6 w80", "重启").OnEvent("Click", BtnRestart)
    gGui.Add("Button", "x+6 w90", "弹它的菜单").OnEvent("Click", BtnProxyMenu)
    gGui.Add("Button", "x+6 w100", "重置熔断").OnEvent("Click", BtnResetBreaker)
    gGui.Add("Button", "x+6 w100", "恢复原自启").OnEvent("Click", BtnRestoreAutostart)
    gGui.Add("Button", "xm y+6 w80", "刷新").OnEvent("Click", (*) => RefreshGrid(true))
    gGui.Add("Button", "x+6 w100", "编辑配置").OnEvent("Click", (*) => EditConfigFile())
    gGui.Add("Button", "x+6 w100", "查看日志").OnEvent("Click", (*) => ViewLog())

    gGui.Add("Text", "xm y+10 w940", "提示：双击某行 = 弹该程序的原生菜单；想让某个程序保持停止，请用这里的「停止」（看门狗不会再拉起它，直到你点「启动」）。")
    gNotice := gGui.Add("Text", "xm y+6 w940 c0078D7", "")
    gKeepWarn := gGui.Add("Text", "xm y+6 w940 cRed Hidden", "⚠ 当前为「退出时保留子程序」模式（--keep-children-on-exit 或 OnHubExit=keep）：退出 Hub 后子程序仍在运行，且图标是隐藏的，没有任何入口。")

    gGui.OnEvent("Close", OnGuiClose)
    gGui.OnEvent("Size", OnGuiSize)

    RefreshGrid(true)
}

OnGuiClose(*) {
    global gGui, gRefreshTimer
    StopRefresh()
    gGui.Hide()
    return true      ; 阻止默认销毁
}

OnGuiSize(g, minMax, w, h) {
    global gLv
    if minMax = -1
        return
    if IsObject(gLv)
        gLv.Move(, , Max(200, w - 40), Max(100, h - 260))
}

ShowManager() {
    global gGui
    EnsureGui()
    if gGui.Hwnd {
        try gGui.Show("w980 h520")
        catch as e
            Log("管理页 Show 异常: " e.Message)
    }
    RefreshGrid(true)
    StartRefresh()
}

StartRefresh() {
    global gRefreshTimer
    if gRefreshTimer
        return
    ; 2 秒一轮轻量刷新（身份校验是纯 Win32 调用，不碰 WMI；内存每 30 秒才取一次）
    SetTimer(RefreshGrid, 2000)
    gRefreshTimer := true
}

StopRefresh() {
    global gRefreshTimer
    if !gRefreshTimer
        return
    SetTimer(RefreshGrid, 0)
    gRefreshTimer := false
}

; 归看门狗管的程序是否还在启动 / 稳定观察期内（管理页「启动中」与托盘 ◐ 的判据）
StartingNow(p) {
    global gWatchTimer
    if !p.AutostartOnBoot || !gWatchTimer
        return false        ; 不归看门狗管的程序没有"观察期"一说（否则会永远显示启动中）
    if p.Phase = "Starting" && A_TickCount < p.DeadlineAt
        return true
    return p.Phase = "RunningProvisional"
}

StateText(p, st) {
    global gBreaker
    if p.HasProp("ConfigError")
        return "✖ 配置错误"
    tripped := gBreaker.Has(p.Name) && gBreaker[p.Name].Tripped
    if tripped && st.Phase != "Running"
        return "⚠ 熔断"
    switch st.Phase {
        case "Running":
            if StartingNow(p)
                return "◐ 启动中"
            return tripped ? "● 运行（熔断未重置）" : "● 运行"
        case "Stopped":
            return p.UserStopped ? "○ 已停（不自动拉起）" : "○ 已停"
        case "Unknown":
            return "❓ 状态未知"
    }
    return st.Phase
}

NoteText(p, st) {
    global gBreaker
    if p.HasProp("ConfigError")
        return p.ConfigError
    note := ""
    if st.Phase = "Running" && !st.Managed && p.HideTray && p.SupportsManaged
        note .= "未受管（图标可见）"
    if p.LastForceKill
        note .= (note != "" ? "；" : "") "上次被强杀"
    if gBreaker.Has(p.Name) && gBreaker[p.Name].Tripped
        note .= (note != "" ? "；" : "") "熔断原因：" gBreaker[p.Name].LastError
    if p.Type = "exe" && !p.SupportsManaged
        note .= (note != "" ? "；" : "") "不支持图标隐藏"
    return note
}

; full=true 时强制重取内存快照（否则 30s 节流）
RefreshGrid(full := false) {
    global gLv, gProgs, gMemCache, gLastMemRefresh, gNotice, gKeepWarn, gLastReconcileNotice

    if !IsObject(gLv)
        return

    now := A_TickCount
    doMem := full || (now - gLastMemRefresh > 30000)
    if doMem
        gLastMemRefresh := now

    ; 行与程序一一对应（顺序 = 配置顺序）。行数一致时就地更新，不销毁重建，
    ; 否则会打断选择 / 滚动 / 按钮操作（PLAN §3.9）。2026-12-04 审核修正。
    rebuild := gLv.GetCount() != gProgs.Length
    if rebuild
        gLv.Delete()

    row := 0
    for p in gProgs {
        row += 1
        st := FindProc(p)

        memText := "—"
        if st.Phase = "Running" && st.Pid {
            if doMem
                gMemCache[p.Name] := GetProcessMemoryMB(st.Pid)
            if gMemCache.Has(p.Name)
                memText := gMemCache[p.Name] " MB"
        } else if gMemCache.Has(p.Name) {
            gMemCache.Delete(p.Name)       ; Map.Delete 对不存在的键会抛异常，先 Has 守卫
        }

        pidText := st.Phase = "Running" && st.Pid ? st.Pid : ""
        c1 := p.ShowName
        c2 := StateText(p, st)
        c3 := pidText
        c4 := memText
        c5 := p.AutostartOnBoot ? "是" : "否"
        c6 := NoteText(p, st)
        if rebuild
            gLv.Add(, c1, c2, c3, c4, c5, c6)
        else
            gLv.Modify(row, , c1, c2, c3, c4, c5, c6)
    }

    if rebuild {
        gLv.ModifyCol(1, 180)
        gLv.ModifyCol(2, 150)
        gLv.ModifyCol(3, 80)
        gLv.ModifyCol(4, 90)
        gLv.ModifyCol(5, 60)
        gLv.ModifyCol(6, 380)
    }

    if IsObject(gNotice)
        gNotice.Text := gLastReconcileNotice
    if IsObject(gKeepWarn)
        gKeepWarn.Visible := KeepChildrenOnExit()
}

GetProcessMemoryMB(pid) {
    ; PROCESS_MEMORY_COUNTERS_EX（64 位共 88 字节）：
    ;   DWORD cb(0) / DWORD PageFaultCount(4) / SIZE_T PeakWorkingSetSize(8)
    ;   SIZE_T WorkingSetSize(16) / ...
    h := DllCall("OpenProcess", "UInt", 0x1000 | 0x0400, "Int", 0, "Ptr", pid, "Ptr")
    if !h
        return "?"
    size := A_PtrSize = 8 ? 88 : 56
    buf := Buffer(size, 0)
    NumPut("UInt", size, buf, 0)          ; cb 必须先填，否则 API 返回 FALSE
    ok := DllCall("psapi.dll\GetProcessMemoryInfo", "Ptr", h, "Ptr", buf.Ptr, "UInt", size, "Int")
    DllCall("CloseHandle", "Ptr", h)
    if !ok
        return "?"
    ws := NumGet(buf, A_PtrSize = 8 ? 16 : 8, "Ptr")
    return Round(ws / 1048576, 1)
}

; 列表行与 gProgs 一一对应，直接按行号取（不按 ShowName 反查：重名会拿错）
SelectedProgram() {
    global gLv, gProgs
    if !IsObject(gLv)
        return ""
    row := 0
    try row := gLv.GetNext(0, "F")
    if row <= 0 || row > gProgs.Length
        return ""
    return gProgs[row]
}

OnLvDoubleClick(lv, row) {
    p := SelectedProgram()
    if p != ""
        ProxyMenu(p)
}

BtnStart(*) {
    p := SelectedProgram()
    if p = "" {
        Notify("请先在列表里选中一个程序")
        return
    }
    ; 手动启动 = 解除熔断（PLAN §3.7 熔断解除途径 3）
    ResetBreaker(p, true)
    r := StartOne(p)
    Notify(p.ShowName "：" r.msg)
    RefreshGrid(true)
}

BtnStop(*) {
    p := SelectedProgram()
    if p = "" {
        Notify("请先在列表里选中一个程序")
        return
    }
    r := StopOne(p, true)
    Notify(p.ShowName "：" r)
    RefreshGrid(true)
}

BtnRestart(*) {
    p := SelectedProgram()
    if p = "" {
        Notify("请先在列表里选中一个程序")
        return
    }
    r := StopOne(p, true)
    if !(InStr(r, "已停止") || InStr(r, "已强杀") || r = "未运行") {
        Notify("重启中止：" r)
        return
    }
    Sleep(500)
    r2 := StartOne(p)
    Notify(p.ShowName " 重启：" r " → " r2.msg)
    RefreshGrid(true)
}

BtnProxyMenu(*) {
    p := SelectedProgram()
    if p = "" {
        Notify("请先在列表里选中一个程序")
        return
    }
    ProxyMenu(p)
}

BtnResetBreaker(*) {
    p := SelectedProgram()
    if p = "" {
        Notify("请先在列表里选中一个程序")
        return
    }
    ResetBreaker(p)
    Notify(p.ShowName " 熔断已重置")
    RefreshGrid(true)
}

; 管理页里的一键回滚 = README 回滚步骤的前两步：恢复原自启 → 子程序按原方式重启（图标恢复可见）→ Hub 退出
BtnRestoreAutostart(*) {
    global gProgs, gWatchTimer

    if MsgBox("将恢复 Hub 接管前的开机自启，然后退出 Hub。`n`n正在运行的子程序会按原来的方式重新启动（各自显示托盘图标），开机后不再由 Hub 拉起。`n`n确定吗？",
        "AHK Hub — 恢复原自启", "YesNo Iconi Default2") != "Yes"
        return

    if !RestoreLegacyAutostart() {
        Notify("恢复原自启没有完全成功，Hub 继续运行，请看日志")
        return
    }
    ; 先停看门狗和协调定时器：否则"停掉受管实例 → 按原方式拉起"的间隙里，
    ; 看门狗会把它抢先拉回受管状态（图标又隐藏了，回滚等于没回滚）
    SetTimer(WatchTick, 0)
    SetTimer(ReconcileLegacy, 0)
    gWatchTimer := false
    for p in gProgs {
        if !p.AutostartOnBoot || p.HasProp("ConfigError")
            continue
        st := FindProc(p)
        if st.Phase != "Running"
            continue
        StopOne(p)              ; 停掉受管实例（它的图标是隐藏的）
        StartStandalone(p)      ; 用原方式拉起（图标可见）
        Sleep(1000)
    }
    Log("回滚完成，Hub 退出")
    ExitApp(0)
}

; ============================================================
; 段 H：看门狗与熔断（PLAN §3.7）
; 状态机: Stopped -> Starting -> RunningProvisional -> RunningStable
; 失败计数 = 时间窗口内的"进程消失 + 启动失败"次数，满 BreakerCount 次熔断
; ============================================================

InitBreakerState() {
    global gBreaker, gProgs
    for p in gProgs {
        if !gBreaker.Has(p.Name)
            gBreaker[p.Name] := {Tripped: false, FailLog: [], LastError: ""}
    }
}

StartWatchdog() {
    global gWatchTimer, gHubCfg
    if gWatchTimer
        return
    SetTimer(WatchTick, gHubCfg["WatchInterval"] * 1000)
    gWatchTimer := true
    Log("看门狗已启动，间隔 " gHubCfg["WatchInterval"] "s")
}

WatchTick() {
    global gProgs, gBreaker, gHubCfg

    winSec := gHubCfg["BreakerWindow"]
    maxCount := gHubCfg["BreakerCount"]
    stableSec := gHubCfg["StableSec"]

    for p in gProgs {
        ; 每程序独立 try/catch —— 一个异常不中断整轮
        try {
            if !p.AutostartOnBoot || p.HasProp("ConfigError")
                continue
            if p.UserStopped || p.Busy
                continue        ; 用户明确要它停 / 正在被别的线程启停

            if !gBreaker.Has(p.Name)
                gBreaker[p.Name] := {Tripped: false, FailLog: [], LastError: ""}
            b := gBreaker[p.Name]
            if !b.HasProp("Trips")
                b.Trips := 0
            PruneFailLog(b, winSec)
            if b.Tripped {
                ; 熔断 = 停手一个时间窗，不是永久放弃（PLAN §3.7 熔断解除途径 2）：
                ; 窗口内的失败记录全部过期后自动解除，再试一轮（最多 BreakerCount 次）。
                ; 依赖暂时没起来（网络 / 它依赖的服务）这类故障这样能自愈，不用人守着点重置。
                if b.FailLog.Length
                    continue
                b.Tripped := false
                b.LastError := ""
                SaveBreakerState()
                Log("[" p.Name "] 熔断窗口已过（" winSec "s），自动解除，再试一轮")
            }

            ; 启动观察期未到不判定（子进程窗口未建、或它自己 Reload 的新旧瞬间重叠，都可能误判）
            if p.Phase = "Starting" && A_TickCount < p.DeadlineAt
                continue

            st := FindProc(p)
            if st.Phase = "Unknown" {
                if st.Note != p.LastNote {
                    p.LastNote := st.Note
                    Log("[" p.Name "] 看门狗：状态未知（" st.Note "），跳过")
                }
                continue
            }
            p.LastNote := ""

            if st.Phase = "Running" {
                p.Pid := st.Pid
                if p.Phase = "Starting" {
                    p.Phase := "RunningProvisional"
                    Log("[" p.Name "] 启动观察期通过（" p.StartupGraceSec "s）")
                }
                ; 稳定与否从启动那一刻算起，同一拍就能判定（看门狗晚启动时不该多等一拍）
                if p.Phase = "RunningProvisional" && A_TickCount >= p.StableAt {
                    p.Phase := "RunningStable"
                    b.Trips := 0          ; 稳定过一轮 = 新的一集，下次再熔断要重新通知
                    Log("[" p.Name "] 已稳定运行 " stableSec "s")
                } else if p.Phase != "RunningProvisional" && p.Phase != "RunningStable" {
                    p.Phase := "RunningStable"      ; 收养的 / 它自己 Reload 过的实例
                }
                continue
            }

            ; ---- 到这里 = 确定没在跑 ----
            why := ""
            if p.Phase = "Starting"
                why := "启动后 " p.StartupGraceSec "s 内消失"
            else if p.Phase = "RunningProvisional"
                why := "稳定期内崩溃（未满 " stableSec "s）"
            else if p.Phase = "RunningStable"
                why := "运行中退出或崩溃"
            oldPid := p.Pid
            MarkStopped(p)
            if why != "" {
                b.FailLog.Push(A_Now)
                b.LastError := why
                Log("[" p.Name "] " why "（PID " oldPid "），" winSec "s 窗口内第 " b.FailLog.Length " 次失败")
                SaveBreakerState()       ; 拉起成功也要落盘：Hub 若在熔断前重启，计数不能丢
            }
            if b.FailLog.Length >= maxCount {
                TripBreaker(p, b)
                continue
            }

            r := StartOne(p)
            if r.ok {
                Log("[" p.Name "] 看门狗已拉起（PID " p.Pid "）。要它保持停止请到管理页点『停止』")
            } else {
                b.FailLog.Push(A_Now)
                b.LastError := r.msg
                p.Phase := "Failed"
                Log("[" p.Name "] 看门狗拉起失败（窗口内第 " b.FailLog.Length " 次）: " r.msg)
                if b.FailLog.Length >= maxCount
                    TripBreaker(p, b)
                else
                    SaveBreakerState()
            }
        } catch as e {
            Log("[" p.Name "] 看门狗异常: " e.Message " @ " e.Line)
        }
    }
}

TripBreaker(p, b) {
    global gHubCfg
    b.Tripped := true
    b.Trips := (b.HasProp("Trips") ? b.Trips : 0) + 1
    SaveBreakerState()
    Log("[" p.Name "] 熔断触发：窗口内失败 " b.FailLog.Length " 次，停手 " gHubCfg["BreakerWindow"] "s 后自动再试（可在管理页『重置熔断』立即重试）")
    ; 一集只通知第一次：窗口过期后自动重试又熔断的，只记日志（否则坏掉的程序每 10 分钟响一次）
    if b.Trips = 1
        Notify(p.ShowName " 反复失败，已熔断：" b.LastError "（" gHubCfg["BreakerWindow"] "s 后自动再试；管理页可『重置熔断』）", 2)
}

; 剔除超出时间窗的失败记录
PruneFailLog(b, winSec) {
    cutoff := DateAdd(A_Now, -winSec, "Seconds")
    kept := []
    for ts in b.FailLog
        if ts >= cutoff
            kept.Push(ts)
    b.FailLog := kept
}

; quiet=true：手动启动前的静默解除，不提示
ResetBreaker(p, quiet := false) {
    global gBreaker
    if !gBreaker.Has(p.Name)
        return
    b := gBreaker[p.Name]
    had := b.Tripped || b.FailLog.Length
    b.Tripped := false
    b.FailLog := []
    b.LastError := ""
    b.Trips := 0
    if had {
        Log("[" p.Name "] 熔断已重置")
        SaveBreakerState()
    }
}

ResetAllBreakers() {
    global gProgs
    for p in gProgs
        ResetBreaker(p)
    RefreshTrayMenu()
}

SaveBreakerState() {
    global gBreaker, gStatePath
    ; 先写临时文件再替换：Hub 崩溃 / 断电时不会留下半截状态文件
    f := gStatePath
    tmp := f ".tmp"
    try FileDelete(tmp)
    for name, b in gBreaker {
        if b.FailLog.Length = 0 && !b.Tripped
            continue
        sec := "Breaker." name
        try IniWrite(b.Tripped ? "1" : "0", tmp, sec, "Tripped")
        tsStr := ""
        for i, ts in b.FailLog
            tsStr .= (i > 1 ? "|" : "") FormatTime(ts, "yyyyMMddHHmmss")
        try IniWrite(tsStr, tmp, sec, "FailLog")
        try IniWrite(b.LastError, tmp, sec, "LastError")
    }
    try FileDelete(f)
    if FileExist(tmp)
        try FileMove(tmp, f, 1)
}

LoadBreakerState() {
    global gBreaker, gProgs, gStatePath
    f := gStatePath
    if !FileExist(f)
        return
    for p in gProgs {
        sec := "Breaker." p.Name
        tripped := false
        try tripped := IniRead(f, sec, "Tripped", "0") = "1"
        tsRaw := ""
        try tsRaw := IniRead(f, sec, "FailLog", "")
        fl := []
        if tsRaw != "" {
            for part in StrSplit(tsRaw, "|")
                if RegExMatch(Trim(part), "^\d{14}$")
                    fl.Push(Trim(part))
        }
        if !tripped && !fl.Length
            continue
        le := ""
        try le := IniRead(f, sec, "LastError", "")
        gBreaker[p.Name] := {Tripped: tripped, FailLog: fl, LastError: le}
        if tripped
            Log("[" p.Name "] 从状态文件恢复熔断标记")
    }
}

; ============================================================
; 段 I：自启（PLAN §3.8）
; 规则：Hub 只接管 Autostart=1 程序的旧自启项；Autostart=0 的程序自启归它自己管，Hub 不碰。
; ============================================================

; ---- 位置 ----
; 测试钩子：设置这些环境变量可以把"要操作的注册表位置 / 启动文件夹"指到沙箱；正常使用不要设置。
RunKeyPath() {
    v := EnvGet("AHKHUB_RUN_KEY")
    return v != "" ? v : "HKCU\Software\Microsoft\Windows\CurrentVersion\Run"
}

HubRunValueName() {
    v := EnvGet("AHKHUB_RUN_VALUE")
    return v != "" ? v : "AhkHub"
}

StartupDir() {
    v := EnvGet("AHKHUB_STARTUP_DIR")
    return v != "" ? v : A_Startup
}

HubCmd() {
    global gCfgPath, gCfgExplicit
    cmd := Quote(A_AhkPath) " " Quote(A_ScriptFullPath) " --autostart"
    if gCfgExplicit
        cmd .= " --config " Quote(gCfgPath)
    return cmd
}

HubAutostartExists() {
    v := ""
    try v := RegRead(RunKeyPath(), HubRunValueName(), "")
    return v != ""
}

SetHubAutostart() {
    cmd := HubCmd()
    try RegWrite(cmd, "REG_SZ", RunKeyPath(), HubRunValueName())
    catch as e {
        Log("写 " HubRunValueName() " 自启项失败: " e.Message)
        return false
    }
    got := ""
    try got := RegRead(RunKeyPath(), HubRunValueName(), "")
    if got != cmd {
        Log(HubRunValueName() " 自启项校验失败：写入与读回不一致")
        Log("  期望: " cmd)
        Log("  实际: " got)
        return false
    }
    Log(HubRunValueName() " 自启项已写入并验证")
    return true
}

RemoveHubAutostart() {
    try RegDelete(RunKeyPath(), HubRunValueName())
}

; 把"Hub 自己要不要开机自启"记进 ini 的 [Hub] Autostart 并回读（只有托盘菜单的开关会写；缺省 = 开）。
; 返回 false = 没落盘：调用方据此决定要不要继续动注册表。
SetHubAutostartWanted(on) {
    global gHubCfg, gCfgPath

    gHubCfg["Autostart"] := on       ; 内存里先记下用户这一次的选择（本次运行期内以它为准）
    want := on ? "1" : "0"
    try IniWrite(want, gCfgPath, "Hub", "Autostart")
    catch as e {
        Log("写 [Hub] Autostart 失败: " e.Message)
        return false
    }
    got := ""
    try got := IniRead(gCfgPath, "Hub", "Autostart", "")
    if got != want {
        Log("[Hub] Autostart 回读校验失败：期望 " want " 实际 " got)
        return false
    }
    return true
}

; Hub 现在管不管开机自启：注册表里有它的自启项，或者用户没把它关掉。
; 只有"管"的时候 Hub 才有资格接管 / 收回子程序的自启项。
HubManagesBoot() {
    global gHubCfg
    return HubAutostartExists() || gHubCfg["Autostart"]
}

; 托盘菜单「Hub 开机自启」。
; 开 = 写 Run 项（命令与开机时一致）并回读校验；关 = 先确认再删。
; 两个方向都记进 ini 的 [Hub] Autostart：关掉之后 --autostart 启动不再自动补写自启项
; （否则重启一次 Hub 就被悄悄打开），要再开只能回到这里点。
ToggleHubAutostart() {
    global gProgs, gCfgPath

    if !HubAutostartExists() {
        if SetHubAutostart() {
            SetHubAutostartWanted(true)
            Log("Hub 开机自启已开启（托盘菜单）")
            Notify("Hub 开机自启已开启：" RunKeyPath() " → " HubRunValueName())
            ; Hub 重新负责开机启动：它关着期间子程序自己重建的自启项现在收回
            ; （不收的话下次开机两套自启同时生效）
            ReconcileLegacy()
        } else {
            Notify("Hub 开机自启开启失败：自启项没写进去或回读不一致，请看日志")
        }
        RefreshTrayMenu()
        return
    }

    ; 关之前把后果说清楚：受管程序的自启项已经被 Hub 接管，Hub 不开机启动，它们也不会启动
    names := ""
    for p in gProgs {
        if p.AutostartOnBoot && !p.HasProp("ConfigError")
            names .= (names != "" ? "、" : "") p.ShowName
    }
    msg := "关闭后开机不再启动 Hub。"
    if names != ""
        msg .= "`n`n它们的自启已由 Hub 接管，届时也不会自启：`n  " names "`n（想把自启还给它们，请用管理页的「恢复原自启」）"
    if MsgBox(msg "`n`n确定关闭 Hub 的开机自启吗？", APP_TITLE " — Hub 开机自启", "YesNo Icon! Default2") != "Yes"
        return

    ; 先把"用户要关"落盘并回读；落不了盘就不动注册表
    ; （否则下次 --autostart 启动发现自启项不在又给补回来，等于没关）
    if !SetHubAutostartWanted(false) {
        Log("Hub 开机自启未关闭：[Hub] Autostart=0 没能写进配置文件，自启项保持原样")
        Notify("Hub 开机自启未关闭：配置文件写不进去，请看日志（" gCfgPath "）")
        return
    }
    RemoveHubAutostart()
    if HubAutostartExists() {
        Log("Hub 开机自启关闭失败：" HubRunValueName() " 项删除后仍在")
        Notify("Hub 开机自启关闭失败：" HubRunValueName() " 项删不掉，请检查 " RunKeyPath())
        RefreshTrayMenu()
        return
    }
    Log("Hub 开机自启已关闭（托盘菜单），" HubRunValueName() " 项已删除")
    Notify("Hub 开机自启已关闭：开机不再启动 Hub" (names != "" ? "，" names " 也不会自启" : ""))
    RefreshTrayMenu()
}

HasLegacy(p) {
    if p.LegacyKind = "Run" {
        v := ""
        try v := RegRead(RunKeyPath(), p.LegacyName, "")
        return v != ""
    }
    if p.LegacyKind = "Startup"
        return FileExist(StartupDir() "\" p.LegacyName) != ""
    return false
}

; 读 Run 键下某个值，连同注册表类型（REG_SZ / REG_EXPAND_SZ）。读不到或类型不支持返回 ""。
GetLegacyRunTyped(name, &kind) {
    kind := "REG_SZ"
    if SubStr(RunKeyPath(), 1, 5) != "HKCU\" {
        ; 非 HKCU 根：退化为 AHK 自带读法，类型按 REG_SZ
        v := ""
        try v := RegRead(RunKeyPath(), name, "")
        return v
    }
    sub := SubStr(RunKeyPath(), 6)
    h := 0
    if DllCall("advapi32\RegOpenKeyExW", "Ptr", 0x80000001, "Str", sub, "UInt", 0, "UInt", 0x20019, "Ptr*", &h, "Int") != 0
        return ""
    vt := 0
    size := 0
    if DllCall("advapi32\RegQueryValueExW", "Ptr", h, "Str", name, "Ptr", 0, "UInt*", &vt, "Ptr", 0, "UInt*", &size, "Int") != 0 {
        DllCall("advapi32\RegCloseKey", "Ptr", h)
        return ""
    }
    if (vt != 1 && vt != 2) || !size {
        DllCall("advapi32\RegCloseKey", "Ptr", h)
        return ""
    }
    buf := Buffer(size + 2, 0)
    ok := DllCall("advapi32\RegQueryValueExW", "Ptr", h, "Str", name, "Ptr", 0, "UInt*", &vt, "Ptr", buf.Ptr, "UInt*", &size, "Int")
    DllCall("advapi32\RegCloseKey", "Ptr", h)
    if ok != 0
        return ""
    kind := vt = 1 ? "REG_SZ" : "REG_EXPAND_SZ"
    return StrGet(buf, "UTF-16")
}

RemoveLegacy(p) {
    if p.LegacyKind = "Run" {
        try RegDelete(RunKeyPath(), p.LegacyName)
    } else if p.LegacyKind = "Startup" {
        try FileDelete(StartupDir() "\" p.LegacyName)
    }
}

NewBackupDir() {
    base := A_ScriptDir "\backup\autostart-" FormatTime(A_Now, "yyyyMMdd-HHmmss")
    dir := base
    n := 1
    while DirExist(dir) {
        n += 1
        dir := base "-" n
    }
    DirCreate(dir)
    return dir
}

; 把一个旧自启项现在的值 / 类型存进 bdir。成功返回备份文件路径，失败返回 ""。
; （备份必须真的落盘才能往下删，否则旧项就找不回来了）
BackupLegacy(p, bdir) {
    bf := ""
    if p.LegacyKind = "Run" {
        kind := ""
        v := GetLegacyRunTyped(p.LegacyName, &kind)
        if v = "" {
            Log("  读不出 run:" p.LegacyName " 的值，或类型不支持")
            return ""
        }
        bf := bdir "\run-" p.LegacyName ".json"
        try FileAppend("Name=" p.LegacyName "`r`nKind=" kind "`r`nValue=" v "`r`nTime=" FormatTime(A_Now, "yyyy-MM-dd HH:mm:ss") "`r`n", bf, "UTF-8")
        Log("  备份 run:" p.LegacyName " (" kind ") = " v)
    } else {
        bf := bdir "\startup-" p.LegacyName
        try FileCopy(StartupDir() "\" p.LegacyName, bf, 1)
        Log("  备份 startup:" p.LegacyName)
    }
    return FileExist(bf) ? bf : ""
}

; 迁移事务（PLAN §3.8.3）。顺序：备份并校验 → 写 Hub 自启项并回读 → 删旧项 → 复核 → 标记。
; 任何一步失败都停在旧项原样保留的位置。
MigrateLegacy() {
    global gProgs, gMigrated, gNoMigrate

    hubExists := HubAutostartExists()
    if gMigrated && hubExists {
        Log("自启迁移：已完成（Migrated=1 且 " HubRunValueName() " 项在），跳过")
        return true
    }
    if !HubManagesBoot() {
        ; 用户在托盘菜单里关掉了 Hub 自启：不补写，也不接管任何旧自启项
        ; （Hub 自己都不开机启动，没资格把子程序的自启拿走）
        Log("自启迁移：Hub 自启已被用户关闭（[Hub] Autostart=0），不写 " HubRunValueName() " 项，旧自启项不动；要开请在托盘菜单点「Hub 开机自启」")
        return true
    }
    if gMigrated && !hubExists
        Log("自启迁移：Migrated=1 但 " HubRunValueName() " 项不见了（被删 / 回滚后残留），补做")
    if gNoMigrate {
        Log("自启迁移：--no-migrate，跳过")
        return true
    }

    ; 1) 备份现存的旧自启项（只备份 Autostart=1 程序声明的）
    pending := []
    bdir := ""
    for p in gProgs {
        if !p.AutostartOnBoot || p.LegacyKind = "" || p.HasProp("ConfigError") || !HasLegacy(p)
            continue
        if bdir = "" {
            bdir := NewBackupDir()
            Log("自启迁移：备份目录 " bdir)
        }
        if BackupLegacy(p, bdir) = "" {
            Log("自启迁移中止：备份 " p.Name " 的旧自启项失败（读不出值 / 类型不支持 / 文件没写出来），旧自启项不动")
            if !FirstFileIn(bdir)
                try DirDelete(bdir)
            return false
        }
        pending.Push(p)
    }
    Log("自启迁移：需要迁移的旧自启项 " pending.Length " 个")

    ; 2) 写 Hub 自启项并回读校验；失败就停在这里，旧项原样保留
    if !SetHubAutostart() {
        Log("自启迁移中止：Hub 自启项写入失败，保留旧自启项不动")
        return false
    }

    ; 3) 删旧项 + 4) 复核
    leftover := ""
    for p in pending {
        RemoveLegacy(p)
        if HasLegacy(p)
            leftover .= p.Name " "
        else
            Log("  已删除旧自启项: " p.Name " (" p.LegacyKind ":" p.LegacyName ")")
    }
    if leftover != "" {
        Log("自启迁移未完成：以下旧自启项未能删除: " leftover "（下次 --autostart 启动会重试）")
        return false
    }

    ; 5) 标记完成
    gMigrated := true
    SaveMigratedFlag()
    Log("自启迁移完成")
    return true
}

FirstFileIn(dir) {
    Loop Files dir "\*", "F"
        return A_LoopFileName
    return ""
}

SaveMigratedFlag() {
    global gMigrated, gCfgPath
    try IniWrite(gMigrated ? "1" : "0", gCfgPath, "Autostart", "Migrated")
    catch as e
        Log("写 Migrated 标志失败: " e.Message)
}

; 持续协调：收回被纳管程序重建的旧自启项（B5）
;
; ⚠️ 前提：只有迁移已完成（gMigrated=1）才能协调，且只协调 Autostart=1 的程序。
; 否则刚装上 Hub 但还没迁移时，用户的原有自启项会被当成"子程序重建的"误删
; （2026-12-04 实测踩中：首启就把 WebMonitor/DshWebTray 删了）。
ReconcileLegacy() {
    global gProgs, gMigrated, gLastReconcileNotice

    if !gMigrated
        return
    if !HubManagesBoot()
        return      ; Hub 自己都不开机启动：子程序自己的自启项是它们唯一的开机入口，不能收

    pending := []
    for p in gProgs {
        if !p.AutostartOnBoot || p.LegacyKind = "" || p.HasProp("ConfigError")
            continue
        if HasLegacy(p)
            pending.Push(p)
    }
    if !pending.Length
        return

    ; 删之前先把它现在的值再存一份（2026-12-04 审核修正）：回滚取的是"最新一份备份"，
    ; 这样被收回的值 —— 哪怕子程序重建时改过、或者这个程序当初根本没备份过 —— 都还能原样还回去。
    bdir := NewBackupDir()
    notice := ""
    for p in pending {
        if BackupLegacy(p, bdir) = "" {
            Log("协调：备份 " p.Name " 的旧自启项失败，这次不动它，下轮再协调")
            continue
        }
        RemoveLegacy(p)
        if HasLegacy(p) {
            Log("协调：想收回 " p.Name " 重建的旧自启项（" p.LegacyKind ":" p.LegacyName "）但没删掉，下轮再试")
            continue
        }
        Log("协调：检测到 " p.Name " 重建了自己的自启项（" p.LegacyKind ":" p.LegacyName "），已收回")
        notice .= (notice != "" ? "、" : "") p.ShowName
    }
    if !FirstFileIn(bdir)
        try DirDelete(bdir)      ; 一个都没备份成：别留空目录
    if notice != "" {
        gLastReconcileNotice := FormatTime(A_Now, "HH:mm:ss") " 收回了 " notice " 自己重建的开机自启（自启由 Hub 统一管理）"
        Notify(notice " 的『开机自启』开关由 Hub 接管，它自己重建的自启项已收回", 1)
    }
}

StartReconcileTimer() {
    SetTimer(ReconcileLegacy, 600000)
    Log("自启协调定时器已启动（每 10 分钟）")
}

SortStringsDesc(&arr) {
    n := arr.Length
    loop n {
        i := A_Index
        loop n - i {
            j := A_Index
            if StrCompare(arr[j], arr[j + 1]) < 0 {
                t := arr[j]
                arr[j] := arr[j + 1]
                arr[j + 1] := t
            }
        }
    }
}

; 读 run-<名>.json 备份（实际是纯文本：Name= / Kind= / Value=；最早一批是 PowerShell 导出的 JSON，也认）。
; 成功返回值，类型写进 kind；失败返回 ""。
ReadRunBackup(f, &kind) {
    kind := "REG_SZ"
    fh := ""
    try fh := FileOpen(f, "r", "UTF-8")
    if !fh
        return ""
    txt := fh.Read()
    fh.Close()
    if RegExMatch(txt, 'm)"Kind"\s*:\s*"([^"]+)"', &km) {
        kind := Trim(km[1]) = "ExpandString" ? "REG_EXPAND_SZ" : "REG_SZ"
    } else if RegExMatch(txt, "m)^Kind=\s*(.+)$", &m) {
        k := RTrim(Trim(m[1]), "`r")
        kind := k = "REG_EXPAND_SZ" || k = "ExpandString" ? "REG_EXPAND_SZ" : "REG_SZ"
    }
    if RegExMatch(txt, 'm)^Value=(.*)$', &m)
        return RTrim(m[1], "`r`n")
    if RegExMatch(txt, '"Value"\s*:\s*"((?:[^"\\]|\\.)*)"', &jm)
        ; AHK 的转义符是反引号：单引号字符串里 \" 就是"反斜杠 + 引号"两个字符，别写成 \\"（那是三个）
        return StrReplace(StrReplace(jm[1], '\"', '"'), '\\', '\')
    return ""
}

; 恢复原自启项（回滚）。规则：
;  - 对每个程序，取"最新一份含它备份"的值（空目录 / 缺项的目录跳过，不会遮蔽更早的真实备份）
;  - 先恢复旧项并逐项回读校验，全部成功后才删 AhkHub；任一项校验失败就保留 AhkHub
;    （宁可暂时两套并存，也不让用户丢自启：并存时下次开机会被 Hub 收敛回受管状态，丢自启不会）
RestoreLegacyAutostart() {
    global gProgs, gMigrated

    dirs := []
    Loop Files A_ScriptDir "\backup\autostart-*", "D"
        dirs.Push(A_LoopFileName)
    SortStringsDesc(&dirs)       ; 目录名 = autostart-yyyyMMdd-HHmmss，字典序即时间序

    restored := 0
    failed := ""
    for p in gProgs {
        if p.LegacyKind = ""
            continue
        done := false
        for d in dirs {
            if p.LegacyKind = "Run" {
                f := A_ScriptDir "\backup\" d "\run-" p.LegacyName ".json"
                if !FileExist(f)
                    continue
                kind := ""
                v := ReadRunBackup(f, &kind)
                if v = "" {
                    Log("恢复自启：备份 " d " 里的 " p.LegacyName " 读不出来，继续找更早的备份")
                    continue
                }
                try RegWrite(v, kind, RunKeyPath(), p.LegacyName)
                kindNow := ""
                got := GetLegacyRunTyped(p.LegacyName, &kindNow)
                if got != v {
                    failed .= p.LegacyName " "
                    Log("恢复自启：回读校验失败 " p.LegacyName "（期望 [" v "] 实际 [" got "]）")
                } else {
                    restored += 1
                    Log("  恢复 run:" p.LegacyName " (" kind ") = " v)
                }
                done := true
                break
            }
            f := A_ScriptDir "\backup\" d "\startup-" p.LegacyName
            if !FileExist(f)
                continue
            dst := StartupDir() "\" p.LegacyName
            try FileCopy(f, dst, 1)
            if !FileExist(dst) {
                failed .= p.LegacyName " "
                Log("恢复自启：拷回 startup:" p.LegacyName " 失败")
            } else {
                restored += 1
                Log("  恢复 startup:" p.LegacyName)
            }
            done := true
            break
        }
        if !done
            Log("恢复自启：" p.Name " 没有可用备份（它本来就没有旧自启项，或从未迁移过）")
    }

    if failed != "" {
        Log("恢复自启：有项校验失败（" failed "），为避免丢失自启，" HubRunValueName() " 项暂时保留；修复后重试")
        return false
    }

    RemoveHubAutostart()
    if HubAutostartExists() {
        Log("恢复自启：" HubRunValueName() " 项删除失败，请手动删除 " RunKeyPath() " → " HubRunValueName())
        return false
    }

    ; 回滚后必须把 Migrated 重置为 0（否则下次 --autostart 会误以为已迁移）
    gMigrated := false
    SaveMigratedFlag()
    Log("恢复自启完成，共 " restored " 项；" HubRunValueName() " 自启项已删除")
    return true
}

; explorer 重建任务栏后重新注册托盘图标
OnTaskbarCreated(wParam, lParam, msg, hwnd) {
    Log("收到 TaskbarCreated：explorer 重启，重新注册托盘图标")
    try {
        A_IconHidden := false
        icoPath := A_ScriptDir "\icons\hub.ico"
        if FileExist(icoPath)
            TraySetIcon(icoPath)
        A_IconTip := HubTip()
    } catch as e {
        Log("重新注册图标失败: " e.Message)
    }
    return 0
}
