# AHK Hub —— AHK v2 小软件托盘聚合管理器 · 实现计划

> 状态：**v1.1（已按 plan-code-reviewer 的 CONDITIONAL PASS 修完 B1–B10 + S1–S7）**
> 日期：2026-12-04
> 立项依据：调研报告 + grill-me 16 项决策 + 9 项 POC 实测
> 审核记录：`plan-code-reviewer` 裁定 CONDITIONAL PASS，10 阻断项 + 7 建议项已全部落实于本文件

---

## 1. 背景与目标

### 1.1 现状

本机有 3 个常驻的 AHK v2 小软件，各自在托盘占一个图标、各自管自己的自启：

| 程序 | 形态 | 进程名 | 自启方式 | 托盘菜单项数 |
|---|---|---|---|---|
| BossKey | `BossKey.exe`（编译版，1.37MB） | `BossKey` | 无（手动启动） | 9 |
| web-monitor | `.ahk` 脚本 | `AutoHotkey64` | `HKCU\Run\WebMonitor` | 9 |
| dsh-web-tray | `.ahk` 脚本 | `AutoHotkey64` | `HKCU\Run\DshWebTray` | 15（含子菜单） |

**痛点**：托盘图标多、启动入口分散、自启管理分散、崩了不知道。

### 1.2 目标

1. **托盘上只留 1 个 AHK 图标**（宿主自己的），三个子程序的图标真隐藏
2. **右键宿主图标 = 总菜单**：列出每个程序，点程序名 → 弹出**它自己的原生菜单**（零信息损失、永不脱节）
3. **左键宿主图标 = 管理页**：表格列出每个程序的运行状态、PID、内存、自启开关，带启停/重启按钮
4. **统一启动与自启**：宿主负责拉起三个程序，删掉原自启项，并**持续协调**防止子程序自己重建
5. **看门狗保活 + 熔断**：崩了自动拉起，但连续 3 次/10 分钟拉不起来就停手并通知
6. **通用框架**：新增**脚本版** AHK 小软件只改配置即可纳管；编译版需一次性加环境变量钩子并重编译（见 §1.4）
7. **生命周期完整**：宿主正常退出时按依赖逆序停止子程序（默认 `OnHubExit=stop`），不留无入口的隐藏进程（见 §6 Q1）

### 1.3 非目标（明确不做）

- ❌ 不纳管非 AHK 程序（uTools、TrafficMonitor 等有自己的托盘，不碰）
- ❌ 不改用第三方内核（不用 AHKDeck 那套内核补丁方案）
- ❌ 不搬运三个程序目录（原地不动）
- ❌ 不做脚本编辑器 / 脚本仓库订阅 / AI 接入（AHKDeck 那类功能的取舍：本机已有 ZCode）
- ❌ 不改 web-monitor / dsh-web-tray 的任何代码（实测 0 改动可行）

### 1.4 通用框架的真实边界（B7 修复，重要澄清）

**"配置驱动"不是万能的**，必须说清哪类程序能零改造纳管：

| 程序类型 | 纳管成本 | 原因 |
|---|---|---|
| **脚本版 `.ahk`** | **只改配置**（零代码改动） | `/include` 注入 `#NoTrayIcon` 即可 |
| **编译版 `.exe`** | **必须改源码 + 重编译一次** | `/include` 对编译版**无效**（官方文档 `Scripts.md:384`）；只能让它自己读 `AHKMANAGED` 环境变量 |
| **第三方借来的旧 exe（无源码）** | **无法隐藏图标**（只能汇总菜单） | 改不了源码，也没有 `AHKMANAGED` 钩子 |

→ 所以 `Type=exe` 的程序在配置里要标 `SupportsManaged=1`（已加过 `AHKMANAGED` 钩子）或 `0`。
`SupportsManaged=0` 时宿主**必须**把它当作"只代理菜单、不隐藏图标"，并在管理页用灰色标注"该程序不支持图标隐藏"。
**不能假设所有 exe 都支持** —— 否则用户以为图标会消失，结果没消失，是静默失败。

---

## 2. 技术路线（9 项实测 + 已明确未验证项）

**已实测验证**（本机真实跑过，非推测）与**仍未验证**必须分开列，不能一概说"都验证过"（S3）。

### 2.0.1 已实测（本机 POC）

| # | 结论 |
|---|---|
| 1 | `WinGetList("ahk_class AutoHotkey")` 能枚举到所有 AHK 进程（含编译版），4/4 成功 |
| 2 | `/include` 里的 `#NoTrayIcon` 生效（`A_IconHidden=1`） |
| 3 | 目标脚本后续 `TraySetIcon` / `A_IconTip` / `A_TrayMenu` 重建**都不会**唤醒图标 |
| 4 | `/include` **不影响 `A_Args`**（`len=2 [1]=/autostart [2]=extra1`） |
| 5 | `PostMessage(0x404)` 能弹出目标原生菜单（4 场景，含编译版 BossKey） |
| 6 | `PostMessage(0x10)` 触发 `OnExit reason=Close`，100ms 干净退出 |
| 7 | `Menu.Show()` 不生成 `#32768` 原生窗口（本机 POC 观察，不外推为所有版本） |
| 8 | `Ctrl+Alt+S` 空闲（`RegisterHotKey` 非 0） |
| 9 | Git Bash/MSYS 会改写 `/include` 路径 |

### 2.0.2 **未验证（必须在实施阶段补测，不得假设成立）**

| # | 待验证项 | 补测时机 |
|---|---|---|
| N1 | **重编译 + `A_IconHidden=true` 后的真实 BossKey 能否稳定响应 `0x404`**（当前只验证了旧编译版） | 阶段 4 |
| N2 | 两个真实脚本同时带 `/include` + `/autostart` 的完整启动（只测过 e2e 模拟脚本） | 阶段 2 |
| N3 | `#SingleInstance Force` 程序重复启动 / 启动中崩溃 / 标题被改 | 阶段 3 |
| N4 | 自启迁移部分失败（B5 的事务测试） | 阶段 4 |
| N5 | `hub-pre.ahk` 运行中被删 → 是否按设计重建 | 阶段 3 |
| N6 | 宿主崩溃后外部计划任务恢复（Q2） | 阶段 3 |
| N7 | dsh-web-tray 被 `Force` 替换时，dsh 服务是否真如源码所示被保留复用（`dsh-web-tray.ahk:1498-1507`） | 阶段 3 |

### 2.0.3 本机环境限定说明

`#32768` 与 `Menu.Show()` 的结论是**本机 Win10 + AHK 2.0.26 POC 观察**，不外推为所有 AHK 版本 / Windows 版本普遍行为。若将来换系统或升级 AHK，这两条需重测。

所有关键机制的细节如下。

### 2.1 子进程发现

```
DetectHiddenWindows(true)
WinGetList("ahk_class AutoHotkey")
```

- AHK 每个脚本/编译版进程都有一个隐藏主窗口，类名精确为 `AutoHotkey`（GUI 窗口是 `AutoHotkeyGUI`，不会误匹配）
- 窗口标题 = `<脚本路径> - AutoHotkey v<版本>`（脚本版）或 `<exe路径>`（编译版）
- **实测**：本机 4/4 全拿到（含编译版 `BossKey.exe`），`IsWindowVisible=0`

### 2.2 图标隐藏（决策 #3）

**机制**：宿主用 `/include` 开关，在子脚本执行前插入一个前置文件：

```ahk
; hub-pre.ahk —— 宿主注入的公共前置（内容必须极简，见下方边界约束）
#NoTrayIcon                 ; 从加载前就不显示图标（比 A_IconHidden:=true 更干净，无闪烁）
EnvSet("AHKMANAGED", "1")   ; 给脚本一个可选的自我识别信号
```

**`AHKMANAGED` 的作用域与判定（S4）**：
- 由 `StartOne()` 在**子进程启动时**注入，作用域**仅该子进程及其后代**，不影响宿主自身与其它程序
- 判断必须写 `if (EnvGet("AHKMANAGED") = "1")`，**不能只写 `if EnvGet("AHKMANAGED")`**（AHK 中非空字符串 `"0"` 也为真）

启动命令：
```
AutoHotkey64.exe /include "<hub-pre.ahk>" "<目标脚本.ahk>" <原参数>
```

**实测结论**：
- ✅ `/include` 里的 `#NoTrayIcon` **生效**（`A_IconHidden=1`）
- ✅ 目标脚本自己执行 `TraySetIcon(...)` 后，`A_IconHidden` **仍为 1**（官方文档确认 `TraySetIcon` 不会 unhide；实测二次确认）
- ✅ `A_IconTip` 赋值、`A_TrayMenu.Delete/Add` 重建 **都不会** 唤醒图标
- ✅ **`/include` 不影响 `A_Args`**：实测 `len=2 [1]=/autostart [2]=extra1`，子脚本收到的参数与原来完全一致
- ✅ **`/include` 在脚本 `Reload` 时会自动传给新实例**（官方文档 `Scripts.md:384` 原话："When the script is reloaded, this switch is automatically passed to the new instance"）→ 子程序自己重载后图标**不会**回来，宿主管降更省心
- ⚠️ `/include` 的 "Works compiled?" = **No**（官方文档）→ 编译版必须走 2.3
- ⚠️ **`/include` 是正斜杠开关，Git Bash / MSYS 会把它改写成 `D:/software/Git/include`**（实测踩中）。宿主若从命令行构造，必须用 AHK 的 `Run`（不走 shell）或 PowerShell 的 `Start-Process`，**绝不能经过 Git Bash 拼接**

### 2.3 编译版（BossKey）的处理（决策 #13）

**必须改 BossKey.ahk，+3 行**（`/include` 对编译版无效，唯一正解是自读环境变量）：

在 `BossKey.ahk` 开头（`Persistent` 之后、`ParseArgs()` 之前）插入：

```ahk
; 被 AHK Hub 拉管时：不显示自己的托盘图标（菜单仍由宿主代理弹出）
if EnvGet("AHKMANAGED") {
    A_IconHidden := true
}
```

然后重新编译（构建命令已在 README.md:178 验证过）：
```
"%AHKROOT%\Compiler\Ahk2Exe.exe" /in BossKey.ahk /out BossKey.exe \
  /base "%AHKROOT%\v2\AutoHotkey64.exe" /compress 0 /silent
```
- 本机 Ahk2Exe 1.1.37.02a2 **不认 `-SetProp`**，只用 `-SetName/-SetDescription/-SetVersion`（现有指令已是这套，无需改）
- 重编译前把现 exe 备份为 `BossKey.exe.pre-hub`

**注意**：`A_IconHidden := true` 与 `#NoTrayIcon` 的差别是前者在脚本启动瞬间图标可能一闪。BossKey 编译版首行执行极早，闪烁窗口可忽略；如实测有闪，改成在 `RefreshTray()` 里判断 `AHKMANAGED` 而完全不设图标（备选方案 B）。

**⚠️ `hub-pre.ahk` 的边界约束（实现时必须遵守）**：

官方文档 `_Include.md:49` 说 `#Include` 的语义是"像把被包含文件的内容物理粘贴到该位置"。`/include` 等价于在主脚本最前面插入。因此：

| 允许放进 `hub-pre.ahk` | 禁止放进 `hub-pre.ahk` |
|---|---|
| `#NoTrayIcon`（指令，重复声明无副作用） | `Persistent`（会改变子脚本的退出行为） |
| `EnvSet(...)`（环境变量） | 任何热键 `::` / `Hotkey`（会抢占子脚本的热键） |
| 单纯的函数/类定义（不执行） | 任何顶层可执行语句（会在子脚本的 `Auto-execute` 段之前执行，打乱顺序） |
| | `SetTimer` / `OnMessage` / `OnExit`（会与子脚本冲突） |

**当前 `hub-pre.ahk` 的内容**（0.1.4 起）：`#NoTrayIcon` + `EnvSet("AHKMANAGED","1")` + 一个 `TrayTip` 转发桩（见下一节）。以后要扩展必须复核这条约束。

#### 2.2.1 `TrayTip` 转发桩（0.1.4，修"子程序通知消失"）

**现象**：由 Hub 拉起的**脚本版**子程序（`dsh-web-tray` 点「一键更新 dsh」、`web-monitor` 告警）不再弹任何气泡通知。日志一切正常，只是"看起来什么都没发生"。

**根因**（AHK 官方 `TrayTip` 文档：「TrayTip has no effect if the script lacks a tray icon (via `#NoTrayIcon` or `A_IconHidden := true`)」——本机 `AutoHotkey.chm` 的 `lib/TrayTip.htm` 对应当前版本措辞略有出入，但结论一致，以实测为准）：

注入文件里的 `#NoTrayIcon` 让子脚本 `A_IconHidden=1`（这正是 Hub 想要的：托盘只剩 Hub 一个图标），代价是**子脚本的 `TrayTip` 变成空操作**。两个需求直接冲突。

**实测证据**（2026-12-14，用 `OnMessage(0x404)` 监听 `Shell_NotifyIcon` 回调）：

| 场景 | `A_IconHidden` | `NIN_BALLOONSHOW`(1026) |
|---|---|---|
| 不带 `/include` 直接跑 | 0 | ✅ 收到 |
| 带 `/include "hub-pre.ahk"` | 1 | ❌ 一条都没有 |

**⚠️ 覆盖范围：只修了脚本版，`BossKey`（exe）没有修。**
`BuildCmdLine` 只有 `Type=script` 才推 `/include`；编译版 exe（`BossKey.exe`）拿不到注入桩，它靠 `BossKey.ahk:20-21` 的 `A_IconHidden := true` 隐藏图标，`TrayTip` 因此**仍然静默**。要修必须改 `BossKey.ahk` 加同样的转发逻辑并重新用 Ahk2Exe 编译。这是一个已知的未覆盖项，不是有意省略。

**修法**：注入文件里把内置 `TrayTip` 换成同名桩（AHK v2 允许脚本函数覆盖内置函数，见 `Functions.md:565`），签名保持一致 `(Text, Title, Options)`，内容打包成 `WM_COPYDATA` 发给宿主，由**宿主的**托盘图标显示（Host 的 `A_IconHidden=0`，能正常弹）。

- 找不到宿主（`AHK_HUB_PATH` 为空 / 窗口不在）→ 静默丢弃，退化成原来的行为，不会报错
- 整段包在 `try/catch`：通知失败绝不能拦住调用方（`FinishUpdate` 等关键路径就在调用点之后）
- 载荷格式：`<脚本名> ␁ 标题 ␁ 选项 ␁ 正文`（`Chr(1)` 分隔；正文放最后，含 `Chr(1)` 也不会拆错，实测 1000 字正文与内嵌分隔符均完好）
- 宿主侧 `OnMessage(0x4A, OnChildNotify)` 接住，用 `Notify(text, opts, "<脚本名> — <标题>")` 显示，并记一行日志
- **选项两种形态都要认**：子脚本可能传整数（位组合）也可能传字符串（`"Iconi Mute"`）。`Integer()` 遇字符串会抛异常（`requires a Number, but received a String`，实测），两条路径分开判。
  - 数字路径按位拆：低 2 位 = 图标档（`& 3`），`0x10` = Mute
  - 字符串路径按关键字：`Iconx`/`Icon!`/`Iconi` → `3/2/1`，含 `Mute` → 不发声
  - **Mute 必须转发**：`web-monitor.ahk` 真实传的是 `TrayTip(msg, title, 0x10)`，丢掉会让它每条告警都突然出声——这是行为回归
  - 大图标(32) 与「tray icon」档(4) 不转发（对气泡外观无意义，且 4 会改变通知归属表现）

**健壮性（审核后加固，均为实测/文档依据）**：

1. **接收端必须夹 `cbData` 上界**。`cbData`/`lpData` 是发送方填的，`WM_COPYDATA` 无鉴权，任何同用户进程都能发。照着对方自报长度 `StrGet` 会越界读——审核实测伪造 `cbData=4MB` 配 4KB 缓冲区，**接收端进程直接消失**（访问违例，`try/catch` 拦不住）。现加固：`cbData > 65536` 或非偶数一律丢弃（本功能载荷上限约 8KB，64KB 余量充足）。
2. **`DetectHiddenWindows` 必须保存/还原**。该设置是**全局**的，不是线程局部；注入文件是"往任意子脚本里塞代码"，若子脚本自己开着它，一次 `TrayTip` 就会把它永久关掉。改为 `prevDHW := DetectHiddenWindows(true)` … `finally DetectHiddenWindows(prevDHW)`。
3. **`SendMessage` 超时 500ms**（原 1000ms）。宿主有多处 `Sleep(2000)`（`StartChildren`）；超时抛 `TimeoutError` 会丢一条通知，但不该把调用方卡太久。
4. **`StartStandalone` 也要清 `AHK_HUB_PATH`**，与 `StartOneInner` 对称——否则回滚启动的子进程会把通知发回宿主，不再是"原方式"。


**由此新增的边界约束**：
1. 子脚本**不得**自己再定义名为 `TrayTip` 的函数（实测报 `This function declaration conflicts with an existing Func`，子脚本直接起不来）
2. 宿主必须在 `StartOne` 时 `EnvSet("AHK_HUB_PATH", A_ScriptFullPath)`，启动后立刻清掉（和 `AHKMANAGED` 同样处理）
3. 转发依赖宿主主窗口标题 `<脚本全路径> - AutoHotkey v…`（同 `HubTitlePrefix()`），改标题格式会断链

**写字符串时的一个坑**（实测）：AHK v2 把"空格 + ASCII 分号"当作注释起点，**即使它出现在字符串字面量里**。`PreFileContent()` 里要生成带注释的代码文本时，必须写成 `` `; ``（反引号转义）：

```
a := "x ; y"      ; ❌ 语法错误 Missing """
a := "x`;y"       ; ✅ 分号与前面字符紧贴也行
a := "x `; y"     ; ✅ 转义后空格也能留
```

| 程序 | 声明 | 重复启动时的行为 | 宿主要怎么做 |
|---|---|---|---|
| BossKey | `#SingleInstance Ignore` | **静默退出**（旧实例继续跑） | 先 `FindProc()`，在跑就复用 hwnd，**不启动新进程** |
| web-monitor | `#SingleInstance Force` | **杀掉旧实例、换新的** | 绝不能盲目重复启动（会把正在工作的实例换掉），同样先 `FindProc()` |
| dsh-web-tray | `#SingleInstance Force` | **托盘进程被替换**；但源码 `dsh-web-tray.ahk:1498-1507` 在 `Reason="Reload"或"Single"` 时**不杀 dsh**，新实例会复用已有 dsh 服务 | 同上，且「重启」要先 `StopOne()` 再启；**N7 需实测确认 dsh 确实被复用** |

**官方文档补充**（`_SingleInstance.md`）：
- `Ignore` = 保留旧实例，新启动被忽略 → 宿主会误判"启动失败"
- `Force` = 替换旧实例（等同 `Reload`）→ **宿主重复启动会平白杀掉健康实例**
- **`/force` 和 `/restart` 开关会让 `#SingleInstance` 指令完全失效** → 宿主**不得**用这两个开关来做"保底启动"

**结论**：`StartOne()` 的唯一正确顺序是 **先查 → 已在跑就复用 → 不在跑才启动**。绝不能用"启动 + 忽略错误"的方式。

### 2.3.1 BossKey 插入位置的精确说明

```ahk
; BossKey.ahk 第 15 行 `Persistent` 之后、`ParseArgs()` 调用之前插入：
if (EnvGet("AHKMANAGED") = "1") {
    A_IconHidden := true
}
```

- 不能插在 `#Requires`/`#SingleInstance` 等指令中间（指令必须在脚本最前面）
- 必须早于 `RefreshTray()` 的任何调用，否则图标会先显示再隐藏

#### 2.3.2 重编译流程（B7 修复：防文件锁 + 原子替换 + 双备份）

**问题**：运行中的 `BossKey.exe` 会**锁住文件**，直接覆盖编译必失败；且原计划只备份了 exe。

```
1. 停止 BossKey
   - 经宿主的 StopOne（WM_CLOSE → 3s → 强杀）
   - 确认 !ProcessExist(pid)
2. 备份（两个都备，缺一不可）
   - BossKey.ahk  → backup\BossKey.ahk.pre-hub
   - BossKey.exe  → backup\BossKey.exe.pre-hub
3. 编译到**临时文件名**（不碰原文件）
   "D:\software\AHK\Compiler\Ahk2Exe.exe" /in BossKey.ahk /out BossKey.new.exe /base "D:\software\AHK\v2\AutoHotkey64.exe" /compress 0 /silent
   ⚠️ 必须单行，不能用反斜杠续行（Windows cmd / PowerShell 都不认）
4. 校验产物
   - BossKey.new.exe 存在且大小合理（>1MB）
   - python tools\check_exe_icons.py BossKey.new.exe icons\boss-key.ico icons\boss-key-hidden.ico   （验证 RT_GROUP_ICON 101/102 都在）
   - 版本信息含 "BossKey"
5. 冒烟测试（在临时目录，不影响原文件）
   - 拷到空目录跑一次，确认能启动、无语法错误
6. 原子替换
   - FileMove BossKey.new.exe → BossKey.exe （AHK FileMove 默认覆盖；若失败则报错保留 .new.exe 供手工处理）
7. 通过宿主启动 BossKey（带 AHKMANAGED=1）
8. 验证托盘图标不出现（截图）
```

**S3 补充的未验证项**：重编译且 `A_IconHidden=true` 后，BossKey 能否稳定响应 `0x404` —— **必须在阶段 4 单独实测**，不能只靠"编译版 POC 通过"这一条外推。

### 2.4 原生菜单代理

**机制**：向目标进程的 AHK 主窗口 `PostMessage(0x404, 0, WM_RBUTTONDOWN/UP)`

```ahk
PostMessage(0x404, 0, 0x204, , "ahk_id " targetHwnd)   ; WM_RBUTTONDOWN
Sleep(30)
PostMessage(0x404, 0, 0x205, , "ahk_id " targetHwnd)   ; WM_RBUTTONUP
```

**实测结论**（4 个场景全过）：
| 目标 | 图标状态 | 结果 |
|---|---|---|
| 普通脚本（自带菜单） | 正常显示 | ✅ `#32768` 弹出 |
| 脚本 + `#NoTrayIcon` | 无图标 | ✅ 弹出 |
| 脚本 + `A_IconHidden:=true`（注入后自己重建菜单） | 隐藏 | ✅ 弹出 |
| **编译版 BossKey.exe** | 正常显示 | ✅ 弹出（它的 `OnTrayMsg` 只吞左键，右键放行） |

**关闭菜单**：向目标发 `WM_KEYDOWN/WM_KEYUP` VK_ESCAPE（实测可关闭）

**⚠️ 已知限制**：AHK 的 `Menu.Show()` 弹出的是 AHK 自绘 popup，**不生成 `#32768` 原生窗口**，因此"悬停展开子菜单"不可靠（POC2/POC3/POC4 实测失败）。所以总菜单结构是「点程序名 → 关闭自己的菜单 → 发 0x404 → 目标的原生菜单在鼠标处弹出」。视觉上会有一次菜单闪退。

### 2.5 停止语义

`WM_CLOSE` 优先，3 秒超时强杀。

**实测**：`PostMessage(0x10)` → 目标 `OnExit reason=Close` 触发 → **100ms 干净退出**。
- dsh-web-tray 的 `OnExitFn` 会按 `ExitReason` 分支清理它的 dsh 服务 → 不会留孤儿进程
- BossKey 的 `OnScriptExit` 会 `RestoreAll(true)` → 不会留隐藏窗口

### 2.6 热键

`Ctrl+Alt+S` —— **实测空闲**（`RegisterHotKey` 返回非 0；`Ctrl+Alt+A` 被 BossKey 占用，返回 0）。

---

## 3. 架构设计

### 3.1 目录结构

```
C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\
├── ahk-hub.ahk              # 宿主主脚本（唯一交付代码）
├── ahk-hub.ini              # 总配置（UTF-16LE + BOM）
├── ahk-hub-state.ini        # 运行状态（熔断计数、上次 PID），自动生成
├── hub-pre.ahk              # 注入前置（#NoTrayIcon + AHKMANAGED）
├── icons\
│   ├── hub.ico              # 宿主托盘图标
│   └── hub-*.ico            # 各子程序的小图标（管理页用）
├── logs\
│   └── ahk-hub-YYYYMMDD.log # 宿主自己的日志
├── backup\
│   └── autostart-YYYYMMDD-HHMMSS\   # 每次迁移一份，唯一时间戳，永不覆盖、永不自动清理
│       ├── run-WebMonitor.json       # 含注册表值类型 + 原始数据
│       ├── run-DshWebTray.json
│       └── startup-BossKey.lnk       # .lnk 原文件本体
├── BossKey.ahk.pre-hub             # BossKey 源码备份（B7 要求：源码也要备）
└── BossKey.exe.pre-hub             # BossKey 二进制备份
└── README.md                # 使用说明
```

三个程序**原地不动**：
- `Desktop\ccc\ccc\boss-key\`
- `Desktop\ccc\ccc\web-monitor\`
- `Desktop\ccc\ccc\dsh-web-tray\`

### 3.2 配置格式（`ahk-hub.ini`，UTF-16LE + BOM）

```ini
[Hub]
; 宿主热键
Hotkey=^!s
; 看门狗轮询间隔（秒）
WatchInterval=5
; 熔断：连续失败次数 / 时间窗口（秒）
BreakerCount=3
BreakerWindow=600
; 进入 RunningStable 需连续存活多少秒（只有稳定后才清零失败计数）
StableSec=30
; 宿主退出时子程序怎么办：stop（默认，见 §6 Q1 裁定）/ keep（仅调试）
OnHubExit=stop

[Program.web-monitor]
Path=C:\Users\Administrator\Desktop\ccc\ccc\web-monitor\web-monitor.ahk
Type=script
Args=/autostart
ShowName=web-monitor
HideTray=1
SupportsManaged=1
Autostart=1
StartupGraceSec=8
LegacyAutostart=Run:WebMonitor
WorkDir=

[Program.dsh-web-tray]
Path=C:\Users\Administrator\Desktop\ccc\ccc\dsh-web-tray\dsh-web-tray.ahk
Type=script
Args=/autostart
ShowName=dsh-web-tray
HideTray=1
SupportsManaged=1
Autostart=1
StartupGraceSec=10
LegacyAutostart=Run:DshWebTray
WorkDir=

[Program.boss-key]
Path=C:\Users\Administrator\Desktop\ccc\ccc\boss-key\BossKey.exe
Type=exe
Args=
ShowName=BossKey（老板键）
HideTray=1
SupportsManaged=1
Autostart=0
StartupGraceSec=8
LegacyAutostart=Startup:BossKey.lnk
WorkDir=

[Autostart]
Migrated=0
```

字段语义：
- `Type`：`script`（走 `/include` 注入）/ `exe`（走 `AHKMANAGED` 环境变量，**需程序自身支持**）
- `HideTray=1`：要被隐藏图标；`0`：只纳管不隐藏（图标留着）
- `SupportsManaged`：**该程序是否已具备隐藏图标的能力**。`script` 恒为 1；`exe` 必须显式标 1（已加过 `AHKMANAGED` 钩子）。标 0 时宿主只代理菜单、不隐藏图标，管理页灰色标注
- `Autostart=1`：宿主启动时自动拉起
- `StartupGraceSec`：**每程序独立**的启动宽限期（B4），不再用全局固定值
- `LegacyAutostart`：该程序的旧自启位置，`Run:<值名>` / `Startup:<文件名>` / 空（B5 配置驱动）
- `WorkDir`：给子进程设置的工作目录。**实测两个脚本的所有配置/日志路径都基于 `A_ScriptDir`，不依赖工作目录**（`web-monitor.ahk:62-65`、`dsh-web-tray.ahk:48-52` 全是 `A_ScriptDir` 前缀），所以这个字段**不是必需的**。保留它是为了：① 有些程序（尤其编译版或第三方库）可能依赖 cwd；② dsh-web-tray 内部再 `Run` 子进程时用的是它自己的 `CFG["workDir"]`（第 451 行），与宿主无关。默认留空 = 用脚本所在目录。

#### 3.2.1 配置校验（S5）

加载时逐项校验，**任何一项不合格都拒绝加载并弹错误**（不要"用默认值继续跑"）：

| 校验项 | 失败处理 |
|---|---|
| `Type` ∈ {script, exe} | 拒绝加载 |
| `Path` 存在（`FileExist` 且是文件） | 该程序标"配置错误"，不启动 |
| `Path` 无重复 | 拒绝加载 |
| `Args` 引号配对 | 拒绝加载 |
| `Autostart` / `HideTray` / `SupportsManaged` ∈ {0,1} | 拒绝加载 |
| `BreakerCount` > 0、`BreakerWindow` > 0、`StableSec` > 0 | 拒绝加载 |
| `LegacyAutostart` 格式合法（`Run:xxx` / `Startup:xxx` / 空） | 拒绝加载 |
| `Type=exe` 且 `SupportsManaged=0` | 允许，但管理页灰色标注 |
| 未知字段 | 忽略 + 日志警告（不拒绝） |
| 配置文件不存在/损坏 | **不自动启动任何程序**，弹错误 + 进安全模式 |

⚠️ **绝不允许"配置坏了就启动全部程序"** —— 那是灾难。配置坏 = 什么都不做 + 明示错误。

### 3.3 模块划分（单文件 `ahk-hub.ahk`，按段落组织）

参照 BossKey 的写法（单文件 + 明确段落分隔 + 段落注释），不拆多文件（AHK 单文件更易部署，也避免 `#Include` 路径问题）。

| 段 | 职责 | 关键函数 |
|---|---|---|
| A. 入口 | 命令解析（`--autostart` / `--no-start-children` / `--config`）、单实例、日志初始化 | `ParseArgs()` |
| B. 配置 | 读写 INI（UTF-16LE）、校验字段、缺省值 | `LoadConfig()` `DefaultIni` |
| C. 进程表 | 发现 / 匹配 / 启动 / 停止 / 状态查询 | `Discover()` `FindProc()` `StartOne()` `StopOne()` |
| D. 注入 | 生成 `hub-pre.ahk`、拼启动命令行 | `BuildPreFile()` `BuildCmdLine()` |
| E. 菜单代理 | 找目标 hwnd、发 0x404、关菜单 | `ProxyMenu()` `CloseMenu()` |
| F. 托盘 | 图标、右键总菜单、左键管理页 | `BuildTrayMenu()` `OnTrayMsg()` |
| G. 管理页 | 表格 + 按钮 + 定时刷新 | `ShowManager()` `RefreshGrid()` |
| H. 看门狗 | 轮询、自动拉起、熔断、通知 | `WatchTick()` `TripBreaker()` |
| I. 自启 | 读写宿主的自启项、迁移旧自启项、持续协调 | `SyncHubAutostart()` `MigrateOld()` `ReconcileLegacy()` |

### 3.3.1 宿主的单实例方案（B6 修复：不用 `#SingleInstance Force`）

**为什么不能用 `#SingleInstance Force`**：`Reload` 只自动传递 `/include` 这类内部开关，**普通命令行参数（`--dry-run`、`--config`、`--no-start-children`）会丢失**（`Reload.md:25`）。
→ 宿主若用 `Force`，第二次启动带 `--dry-run` 时会**替换掉首实例并把 dry-run 参数丢失**，可能变成真实动作执行。

**正确方案**：
```ahk
#SingleInstance Off        ; 允许第二个进程起来，由它自己判断
```
- 用**命名互斥量**（`CreateMutexW` 具名 `Global\AHKHub.SingleInstance`）判断是否已有实例
- 已有实例 → **用 `WM_COPYDATA` 把命令行参数转发给首实例**，然后自己退出
- 首实例收到参数后：
  - 带 `--dry-run` → **只输出当前状态**，不迁移、不写文件、不启动子程序
  - 带 `--no-start-children` → 仅调整本次行为
  - 带 `--config` → 记录但不热换配置（提示"请重启宿主生效"）
  - 无参数 → 打开管理页

**这条是 B6 的核心**：`--dry-run` 在任何路径下都必须是**真的只读**。

### 3.3.2 命令行开关（调试与部署都需要）

| 开关 | 作用 |
|---|---|
| `--autostart` | 开机自启模式：延迟启动子程序（等桌面就绪），执行自启迁移 |
| `--no-start-children` | **只起宿主不拉子程序**（调试用：你已经手动开着三个程序时） |
| `--dry-run` | 只打印发现结果与将要执行的命令，**不做任何实际动作**（宿主已运行时也保证只读） |
| `--config "路径"` | 指定非默认配置文件 |
| `--no-migrate` | 跳过自启迁移（你已经手动迁移过了） |
| `--keep-children-on-exit` | **例外开关**：宿主退出时保留子程序（默认 `OnHubExit=stop` 会全部停止，见 §6 Q1 裁定）。启用时管理页显示醒目警告 |

⚠️ 这些开关都是正斜杠/双横线形式，**从 Git Bash 启动会被 MSYS 改写**（`--autostart` 不会被改，但 `/include` 会）。宿主内部用 AHK `Run` 拼命令行，不经过 shell，所以不受影响；**手动调试时请用 cmd/PowerShell，不要用 Git Bash**。

### 3.3.3 启动流程（修订：单实例方案已改）

```
宿主启动
  ├─ 解析参数、加载配置（校验失败 → 安全模式，不启动任何程序）
  ├─ #SingleInstance Off + 命名互斥量：已有实例 → 转发参数后退出
  ├─ 生成/刷新 hub-pre.ahk（原子写入，内容有变才写）
  ├─ 建托盘图标 + 总菜单
  ├─ if (--autostart 且 Migrated=0 且 !--no-migrate): 执行自启迁移（事务顺序，见 §3.8）
  │    └─ 迁移失败 → 进入安全状态，**不启动子程序**
  ├─ if (!--no-start-children) 按配置 Autostart=1 的逐个启动（每个间隔 2s）
  ├─ 启动后协调一次旧自启项（防止子程序启动时重建）
  ├─ 看门狗在每程序各自的 StartupGraceSec 之后才开始看守该程序
  └─ 热键 Ctrl+Alt+S → 弹总菜单
```

### 3.4 进程身份与匹配策略（关键设计，B1/B2/B3 修复）

不能只靠进程名（三个程序里两个都叫 `AutoHotkey64.exe`，宿主的进程名也可能同名）。
**"查不到"绝不等于"未运行"** —— 对 `#SingleInstance Force` 程序，一次误判就会启动新实例替换掉健康实例。

#### 3.4.1 身份记录（每个程序一份）

```ahk
ProcIdentity := {
    pid: 0,             ; 启动时 Run(..., &pid) 得到
    createTime: "",     ; Win32_Process.CreationDate，防 PID 回收复用
    hwnd: 0,            ; 主窗口句柄
    exePath: "",        ; QueryFullProcessImageName 精确路径
    scriptPath: ""      ; 脚本版：从命令行精确解析出的脚本绝对路径
}
```

#### 3.4.2 判定状态（三态，不是两态）

| 状态 | 含义 | 允许的动作 |
|---|---|---|
| `Running` | 身份校验通过（PID+创建时间+hwnd 全部匹配） | 可代理菜单、可停止 |
| `Stopped` | 确定未运行（PID 不存在 **且** 枚举无候选） | 可启动 |
| **`Unknown`** | **枚举失败 / WMI 超时 / 多候选 / 标题与 PID 不一致** | **禁止启动、禁止停止、禁止强杀**；只记日志 + 通知 |

**这条是 B1 的核心**：`Unknown` 状态下宿主必须"什么都不做"，宁可不动也不能误杀健康实例。

#### 3.4.3 匹配顺序（逐级降级）

1. **PID 记忆（最快）**：`ProcessExist(pid)` **且** `CreationDate` 与记录一致 **且** `hwnd` 仍属于该 PID
   - 仅 `ProcessExist` 不够 —— PID 会被回收复用（B1）
2. **exe 精确路径**：`QueryFullProcessImageName` 取完整路径，与配置 `Path` 逐字符比对（不区分大小写，规范化 `\`）
3. **脚本命令行精确解析**：从 `Win32_Process.CommandLine` 中**按参数位置解析**出脚本路径（不是子串包含）
4. **窗口标题**（辅助交叉验证）：`ahk_class AutoHotkey` 的 `WinGetTitle`，脚本版形如 `<脚本全路径> - AutoHotkey v<版本>`，编译版形如 `<exe全路径>`
   - 标题匹配**只作交叉验证**，不作唯一判据（脚本可以改 `A_TitleMatchMode` 或改标题）

⚠️ 任一级出现**歧义**（多个候选、标题与 PID 不一致）→ 立即 `Unknown`，不降级到更弱的判据。

### 3.4.4 生命周期串行化（B2 修复）

AHK 的定时器、托盘回调、GUI 按钮回调**可能并发执行**。两个线程同时判定"未运行"就会重复启动 `#SingleInstance Force` 程序，第二个实例换掉刚起来的第一个。

```ahk
; 每个程序一把锁 + 一个操作队列
State := {
    phase: "Stopped" | "Starting" | "RunningProvisional" | "RunningStable" | "Failed" | "Tripped" | "Unknown",
    startedAt: 0,
    deadlineAt: 0,      ; Starting 状态的截止时间（超时→Failed）
    opLock: false       ; 生命周期操作锁
}
```

**规则**：
1. 所有启动 / 停止 / 重启 / 看门狗恢复 **必须** 经过同一个串行入口（`RequestOp(program, action)`）
2. `opLock = true` 时，新请求**排队**（不并发执行）
3. `Starting` 期间看门狗**不得**重复拉起
4. `Starting` 完成后必须**重新验证** PID / hwnd 与记录一致，才进入 `RunningProvisional`
5. 锁必须用 `try/finally` 或 `OnExit` 兜底释放，避免异常导致永久死锁

### 3.4.5 启动后验证与稳定期

```
StartOne(program):
  RequestOp 取得锁
  if FindProc() = "Running": 释放锁, return "复用"
  if FindProc() = "Unknown": 释放锁, return "状态未知，不操作"
  pid := 0
  Run(cmd, workDir, , &pid)          ; 拿到真实 PID
  记录 identity{pid, createTime, ...}
  phase := "Starting", deadlineAt := now + StartupGrace(每程序独立)
  释放锁（等待期不占锁，但看门狗会因为 phase=Starting 跳过）
```

`StartupGrace` 改为**每程序独立配置**（`StartupGraceSec`），默认 8 秒；不再用全局固定值（B4）。

`RunningProvisional → RunningStable` 的条件：连续存活 `StableSec`（默认 30 秒）**且**未被看门狗判定异常。**只有进入 `RunningStable` 才清零失败计数**（B4 的核心）。

### 3.6 停止流程（B3 修复：补全 pid 赋值 + 归属校验）

```
StopOne(program):
  RequestOp 取得锁（生命周期串行）
  st := FindProc(program)
  if st = "Stopped":  释放锁, return "未运行"
  if st = "Unknown":  释放锁, return "状态未知，拒绝停止"    ; B1 三态原则
  ident := 当前 identity
  ; 发 WM_CLOSE 前校验归属，防 PID 回收误杀
  if WinGetPID("ahk_id " ident.hwnd) != ident.pid: 释放锁, return "身份不符，拒绝停止"
  ok := PostMessage(0x10, 0, 0, , "ahk_id " ident.hwnd)      ; WM_CLOSE
  记录结果（PostMessage 返回 0 也可能是正常，需配合进程存活判断）
  loop 3s (每 100ms):
    if !ProcessExist(ident.pid): 释放锁, return "已停止"
  ; 强杀前**再次**确认仍是同一进程（防 PID 复用）
  if !StillSameProcess(ident): 释放锁, return "进程已变化，放弃强杀"
  ProcessClose(ident.pid)
  释放锁
  return "已强杀"
```

**返回值必须四态可区分**：`已停止` / `已强杀` / `未运行` / `状态未知`（不允许只有 true/false）。

⚠️ 强杀前记日志（`dsh-web-tray` 被强杀可能留 dsh 孤儿进程，需在管理页醒目提示强杀行）

### 3.7 看门狗与熔断状态机（B4 修复：真状态机，不是计数器）

```
WatchTick()（每 WatchInterval 秒）:
  for each program where Autostart=1:        ; 每程序独立 try/catch，一个异常不中断整轮
    try:
      switch state.phase:
        "Tripped": continue                  ; 熔断后不再尝试
        "Starting": continue                 ; 启动中，不重复拉起
        "RunningProvisional"/"RunningStable": continue   ; 在跑
        default: 走"检查→是否该拉起"逻辑
      st := FindProc(program)
      if st = "Unknown": 记日志, continue    ; 不动作（B1）
      if st = "Running": continue
      ; 到这里 = 确定未运行
      尝试 StartOne(program)
      记录失败时间戳到 FailLog[program]
      剔除 FailLog 中超出 BreakerWindow 的旧记录
      if FailLog.Length >= BreakerCount:
          State.phase := "Tripped", 持久化, TrayTip 通知
    catch as e:
      记日志（含堆栈），继续下一个程序
```

**关键修正（原计划漏掉的）**：
- **失败计数发生在"启动失败"之后**，不是启动之前（否则第三次轮询直接熔断，实际只试了两次）
- **失败定义**：① `StartOne` 抛异常；② 进入 `Starting` 后 `StartupGrace` 内进程消失；③ 进入 `RunningProvisional` 但 `StableSec` 内崩溃
  → **只要求"启动 1 秒后崩溃"也能被熔断**（原来只要短暂出现就清零，崩溃循环永不熔断）
- **清零条件**：只有进入 `RunningStable` 才清零，不是"看到进程在跑就清零"

熔断状态持久化到 `ahk-hub-state.ini`：
```ini
[Breaker.web-monitor]
Tripped=0
FailLog=2026-12-04 16:30:00|2026-12-04 16:30:12|2026-12-04 16:30:25
LastError=Run failed: 脚本语法错误
```

**熔断解除**（三种途径）：
1. 管理页「重置熔断」按钮（显式清零 + `Tripped=0`）
2. 时间窗外的失败记录自动剔除（`WatchTick` 每次顺带清理）
3. 用户在管理页手动启动成功并进入 `RunningStable` 后自动清零

### 3.8 自启迁移（决策 #4，B5 修复：事务性 + 持续协调）

#### 3.8.1 核心问题：原生菜单会重建旧自启项

**这是审核发现的最关键漏洞**。既然我们保留了子程序的原生菜单（决策 #8），用户就可能点到它自己的「开机自启」：

| 程序 | 会重建什么 | 源码位置 |
|---|---|---|
| web-monitor | `HKCU\Run\WebMonitor` | `web-monitor.ahk:1463-1478` |
| dsh-web-tray | `HKCU\Run\DshWebTray` | `dsh-web-tray.ahk:899-905`、`953-967` |
| BossKey | `A_Startup\BossKey.lnk` | `BossKey.ahk:1191-1224` |

→ **"迁移一次"不足以保证决策 #4**。必须**持续协调**。

#### 3.8.2 配置驱动（不硬编码，B5 修复）

每个程序在 INI 里声明自己的旧自启位置：

```ini
[Program.web-monitor]
LegacyAutostart=Run:WebMonitor

[Program.dsh-web-tray]
LegacyAutostart=Run:DshWebTray

[Program.boss-key]
LegacyAutostart=Startup:BossKey.lnk
```

格式：`Run:<值名>` 或 `Startup:<文件名>`。空 = 该程序无旧自启项。

#### 3.8.3 迁移事务（顺序固定，每步可验证）

```
MigrateOld():
  1. 若 Migrated=1 → 跳过（但下面的"协调"仍然跑）
  2. 备份（唯一时间戳文件名，禁止覆盖）
     backup\autostart-YYYYMMDD-HHMMSS\
       run-<值名>.json     ; 含 值类型(REG_SZ/REG_EXPAND_SZ)、原始数据、时间
       startup-<文件名>.lnk ; 直接拷贝原 .lnk 文件（不是文本描述）
  3. 写宿主自启项并**验证**：
     HKCU\...\Run\AhkHub = "<AHK路径>" "<ahk-hub.ahk>" --autostart
     读回校验值正确 → 失败则中止，保留旧项，报错
  4. 删除旧自启项（只删配置声明的）
  5. 验证旧项确实消失
  6. 置 Migrated=1
```

⚠️ **顺序修正**：原计划是"先拉子程序，再迁移自启"，这会让首次开机时新旧自启项竞争。**改为：迁移在启动子程序之前完成**（或迁移失败则进入安全状态，不拉子程序）。B5。

⚠️ **任一步失败**：保留旧自启项 + 记明确错误 + 不置 `Migrated=1` + 不启动子程序（避免两套自启并存）。

#### 3.8.4 持续协调（防止原生菜单重建）

三个时机检查旧自启项是否被重建：

1. **托管编排完成后**（启动子程序之后立即查一次）
2. **原生菜单关闭后**（`ProxyMenu` 返回后延迟 2 秒查一次 —— 用户可能刚点了「开机自启」）
3. **低频周期检查**（每 10 分钟一次，低开销）

检出旧项被重建 → **静默删除 + 记日志 + 管理页显示一行提示**「检测到 <程序> 重建了自己的自启项，已收回（Hub 统一管理）」。

管理页明确显示：**「子程序原生自启开关由 Hub 接管，点子程序菜单里的『开机自启』不会生效」**。

#### 3.8.5 回滚

管理页「恢复原自启项」：
1. 删除 `HKCU\Run\AhkHub`
2. 从最新的 `backup\autostart-*\` 恢复注册表值（按保存的类型）与 `.lnk` 文件
3. 校验恢复成功
4. 提示用户「重启后由子程序自行启动，Hub 不再接管」

### 3.9 管理页（左键）

```
┌─────────────────────────────────────────────────────────┐
│ AHK Hub — 已纳管 3 个程序                    [刷新] [×] │
├───┬────────────┬────────┬───────┬─────────┬────────────┤
│ # │ 程序       │ 状态   │ PID   │ 内存    │ 自启       │
├───┼────────────┼────────┼───────┼─────────┼────────────┤
│ 1 │ web-monitor│ ● 运行 │ 14340 │ 32.9MB  │ ☑ 是       │
│ 2 │ dsh-web-…  │ ● 运行 │ 15008 │ 28.3MB  │ ☑ 是       │
│ 3 │ BossKey    │ ● 运行 │ 6912  │ 23.3MB  │ ☐ 否       │
└───┴────────────┴────────┴───────┴─────────┴────────────┘
 [启动] [停止] [重启] [弹菜单] [编辑配置] [重置熔断] [恢复自启]
```

- 状态列：`● 运行` / `○ 已停` / `⚠ 熔断` / `❓ 状态未知` / `✖ 配置错误` / `🔒 不支持隐藏`
- 内存：`GetProcessMemoryInfo`（**自己的实现**，BossKey 源码里没有这个函数，S6 修正：不要写"复用 BossKey 的实现"）
- 双击某行 = 弹该程序原生菜单
- **刷新策略（S1/S6 修复）**：
  - **只创建一个 GUI 实例**，关闭时 `Hide()` 不 `Destroy()`
  - 隐藏时**停止刷新**；重新打开时立即刷新一次并**保留选中行**
  - **不每秒调用 WMI**。改为：`SetTimer` 每 2 秒只做轻量的 `ProcessExist(pid)` + `WinGetPID(hwnd)` 校验；**每 30 秒**才做一次完整 `Win32_Process` 快照取内存
  - 绝不每秒销毁重建 `ListView`（会打断选择/滚动/按钮操作）

### 3.9.1 管理页的 GUI 生命周期（S1）

```ahk
; 单例 + 隐藏而非销毁
if gGui && gGui.Hwnd
    gGui.Show()          ; 已有实例直接显示
gGui := Gui(...)
gGui.OnEvent("Close", (*) => (StopRefresh(), gGui.Hide()))
; 显示时 ResumeRefresh()，隐藏时 StopRefresh()
```

### 3.10 托盘菜单（右键）

```
web-monitor  ▸ ●          ← 点这一行 = 弹它的原生菜单
dsh-web-tray ▸ ●
BossKey      ▸ ●
────────────────
全部启动
全部停止
────────────────
管理页面
重置熔断
────────────────
编辑配置
查看日志
重载配置
────────────────
关于 AHK Hub
────────────────
退出
```

- 程序行文字后带状态点（`●` 运行 / `○` 停 / `⚠` 熔断）
- 点程序行 → `ProxyMenu(program)`（关自己的菜单 + 发 0x404）

---

## 4. 实施步骤

### 阶段 0：准备（不改任何现有文件）
1. 建 `ahk-hub\` 目录树
2. 备份 `BossKey.ahk` → `backup\BossKey.ahk.pre-hub`（B7：**源码也要备**）
3. 备份 `BossKey.exe` → `backup\BossKey.exe.pre-hub`
4. 导出当前自启项到 `backup\autostart-<唯一时间戳>\`（注册表值含类型 + `.lnk` 原文件，B5）
5. 生成宿主图标 `icons\hub.ico`

### 阶段 1：宿主骨架（可独立测试，不影响现有程序）
6. `ahk-hub.ahk` 段 A/B/C：参数、配置校验、进程身份判定（含 `Unknown` 三态）
7. 生成 `hub-pre.ahk`（原子写入）
8. 单测：`--dry-run` 只打印发现结果，不启动任何东西
9. 单测：宿主已运行时再带 `--dry-run` 启动 → 必须仍只读（B6）

### 阶段 2：核心功能
10. 段 D/E：启动（含注入）+ 菜单代理
11. 段 F：托盘图标 + 总菜单
12. 单测：手动启动宿主（不带 `--autostart`），右键试弹三个程序的菜单
13. **N2 补测**：两个真实脚本带 `/include` + `/autostart` 完整启动

### 阶段 3：管理页、看门狗、失败路径
14. 段 G：管理页（单例 GUI + 分级刷新）
15. 段 H：看门狗 + 熔断状态机（含 `StableSec` 稳定期、每程序独立 `try/catch`）
16. 段 I：自启迁移（事务顺序 + 唯一时间戳备份）
17. **N3/N5/N6/N7 补测**：`Force` 重复启动、`hub-pre.ahk` 被删、宿主崩溃恢复、dsh 服务复用
18. 故障注入：并发启动、1 秒内崩溃循环、迁移三阶段各自中断

### 阶段 4：BossKey 改造与自启切换
19. 改 `BossKey.ahk` +3 行（`AHKMANAGED` 判断）
20. 停止旧 BossKey → 编译到 `BossKey.new.exe` → 校验图标资源 + 冒烟 → 原子替换（B7 流程）
21. **N1 补测**：新编译版在 `AHKMANAGED=1` 下图标隐藏 + `0x404` 仍可弹菜单
22. 执行自启迁移（备份 → 写 AhkHub → 删旧项 → 验证 → Migrated=1）
23. 重启验证：开机 → 宿主起 → 三程序起 → 托盘只剩 1 个 AHK 图标

### 阶段 5：验收
24. 逐项跑 §5 验收清单（V1~V24）

---

## 5. 验收清单（每项都是可执行的检查）

| # | 检查项 | 判据 |
|---|---|---|
| V1 | 开机后托盘只剩 1 个 AHK 图标 | 截图托盘区，只看到 hub 图标（三个子程序图标不在） |
| V2 | 右键 hub 图标 → 总菜单列出 3 个程序 | 目视 |
| V3 | 点 `web-monitor` → 弹出它自己的 9 项菜单 | 目视菜单内容与 web-monitor 原菜单逐项一致 |
| V4 | 点 `dsh-web-tray` → 弹出它的 15 项菜单（含"发布通道"子菜单） | 目视 |
| V5 | 点 `BossKey` → 弹出它的 9 项菜单 | 目视 |
| V6 | 左键 → 管理页显示 3 行、状态/PID/内存正确 | 与任务管理器比对 PID/内存 |
| V7 | 管理页点「停止 web-monitor」→ 3 秒内退出，托盘无残留 | `ProcessExist` 为 0 |
| V8 | 管理页点「停止 dsh-web-tray」→ 它的 dsh 服务也被清理 | **B10 修正**：不能用 `tasklist\|findstr dsh`（dsh 实际由 `node.exe` 承载）。改用 `Win32_Process.CommandLine` 精确匹配配置里的 dsh 入口完整路径 + 检查监听端口为空 |
| V9 | 管理页点「启动」→ 程序起来且**图标不出现**在托盘 | 截图托盘区 |
| V10 | 用任务管理器杀掉 web-monitor → 5 秒内自动拉起 | 观察 + 日志 |
| V11 | 连续杀 3 次 → 熔断触发，不再拉起，有通知 | 日志有 `Breaker tripped` |
| V12 | 管理页点「重置熔断」→ 恢复正常拉起 | 日志 |
| V13 | **B10 修正**：保留旧 `WebMonitor`/`DshWebTray` 项，跑一次迁移 → 检查旧项消失、`AhkHub` 存在、再重启验证三程序仍起 | 不预先手删（手删证明不了迁移逻辑）；只判 `AhkHub` 是否存在，不把无关 Run 项当失败 |
| V14 | 点「恢复自启项」→ 原自启项回来（含 `.lnk` 文件本体） | 注册表值类型/数据与 `.lnk` 均恢复 |
| V15 | **B10 修正，拆两场景**：(a) BossKey **未运行**时双击 → 图标正常显示、功能正常；(b) BossKey **已由 Hub 管理**时双击 → 被 `#SingleInstance Ignore` 忽略，Hub 管理的实例保持健康、不受影响 | 两场景分别验证 |
| V16 | `Ctrl+Alt+S` 弹总菜单 | 按键 |
| V17 | **B10 修正，Q1 已裁定为 stop**：宿主正常退出 → 三个子程序**全部停止**（按依赖逆序）；`--keep-children-on-exit` 时才保留 | 退出后 `ProcessExist` 全为 0 |
| V18 | 宿主重复启动 → 不重复拉起子程序 | 单实例 + PID 校验 |

### 5.1 负向 / 故障注入验收（审核 S3、B1~B10 要求补充）

| # | 检查项 | 判据 |
|---|---|---|
| V19 | 改目标窗口标题 / 让 WMI 超时 / 制造多候选进程 | 宿主必须进入 `Unknown`，**不启动、不强杀**，只记日志 + 通知 |
| V20 | 并发点「启动/重启」同时看门狗触发 | 最终**只有一个实例**（生命周期锁 + 串行队列生效） |
| V21 | 子程序启动后 1 秒内反复崩溃 | 按 `StableSec` 稳定期规则，最终**必须熔断**（不能因"短暂出现"而永不清零） |
| V22 | 自启迁移三阶段各自中断：(a) 备份后写 Hub 前；(b) 写 Hub 后删旧项前；(c) 删旧项后置标记前 | 三种情况旧自启**都可恢复**，且不出现两套自启并存 |
| V23 | 点子程序原生菜单的「开机自启」 | Hub 必须**重新协调**（收回旧项）或在管理页**明确告警** |
| V24 | Hub 运行期间删除 `hub-pre.ahk` | 下次启动子程序前**必须重建**；重建失败时**不得启动**该子程序 |
| V25 | 强杀 Hub 进程 | 计划任务在规定时间内**恢复 Hub**，且复用现有子程序（不重复拉起） |
| V26 | 管理页关闭再打开 | 刷新恢复、选中行保留、按钮状态正确 |
| V27 | 管理页连续打开并刷新 10 分钟 | Hub 私有工作集**仍 < 30MB**（commit 上限风险） |
| V28 | 完整迁移后回滚 与 迁移中途失败后回滚 | 各执行一次，确认**无隐藏孤儿进程**、BossKey 双击可见、两个脚本原自启可用 |
| V29 | 宿主已运行时分别用 `--dry-run` / `--config` / `--no-start-children` 再启动一次 | 行为正确（`--dry-run` 仍只读；参数转发到首实例） |

---

## 6. 三个设计决策的最终裁定（已定，不再是开放问题）

审核者已裁定，以下为最终结论。

### Q1. 宿主退出时子程序怎么办 → **默认 `stop`（依赖逆序全部停止）**

**理由**：三个子程序图标都已隐藏。若默认保留，用户正常退出 Hub 后子程序仍在跑，但**没有任何入口**能看到它们的菜单或停止它们，只能去任务管理器 —— 这制造了无法管理的隐藏进程（B9）。

- 默认：`OnHubExit=stop`，按依赖逆序停止（`dsh-web-tray` → `web-monitor` → `BossKey`）
- 停止方式沿用 `WM_CLOSE → 3 秒强杀`
- 调试例外：`--keep-children-on-exit` 或 `OnHubExit=keep`，**启用时管理页显示醒目警告**
- 宿主**崩溃**不属于正常退出，走 Q2 的外部恢复，不与本项混淆

### Q2. 宿主自己崩了怎么办 → **轻量计划任务自愈（不只是写标记）**

**理由**：只写"异常退出标记"而不重启宿主，等于方案 B（靠手动），不满足决策 #5 的可靠性要求。

- `HKCU\Run\AhkHub` 负责**登录时启动**
- 另建一个**当前用户、交互式、无需管理员权限**的计划任务，**每 1 分钟**检查并启动缺失的 Hub
- 任务设 `MultipleInstances=Ignore`，配合命名互斥量避免并发
- 启动时若检测到未清理的异常退出标记 → 记日志（**仅作诊断附加**，不替代恢复）
- 依赖 V25 验收

### Q3. `hub-pre.ahk` 被删怎么办 → **每次启动子程序前检查 + 原子重建 + 失败则拒绝启动**

**理由**：方案 B（不存在就不注入）会直接破坏"托盘只剩一个图标"的核心目标，且是**静默失败**。仅 Hub 启动时检查不够 —— 看门狗和管理页会在 Hub 运行期间再次启动子程序。

- 注入文件**始终使用绝对路径**
- 写入采用 **临时文件 + 原子替换**（`FileMove` 覆盖），避免子进程读到半写入文件
- **每次 `StartOne()` 之前**都检查并重建（不只 Hub 启动时）
- 重建失败 → **拒绝启动该子程序 + 告警**，不静默退化为不注入
- `AHKMANAGED` 判断必须比较 `"1"`（AHK 里非空字符串 `"0"` 也为真，S4）
- `AHKMANAGED` 由 `StartOne()` 通过**子进程环境**注入（`Run` 的环境参数或 `EnvSet` 后启动），作用域仅限该子进程

---

## 7. 风险与对策（S7 已扩充）

| 风险 | 影响 | 对策 | 对应验收 |
|---|---|---|---|
| **启动顺序竞争**：宿主和子程序同时抢 CPU | 开机慢、子程序报错 | 逐个启动，每个间隔 2s | — |
| **`#SingleInstance Ignore`**（BossKey） | 重复启动静默失败，看门狗误判并熔断 | 先 `FindProc`，在跑就复用 hwnd | V15(b) |
| **`#SingleInstance Force`**（另两个） | 重复启动**换掉健康实例** | 生命周期锁 + 串行队列；启动前必查 | V20 |
| **进程发现歧义** | 误杀健康实例 | `Unknown` 三态，禁止启动/停止/强杀 | V19 |
| **`dsh-web-tray` 强杀后留 dsh 孤儿** | 端口占住 | 优先 `WM_CLOSE`；强杀行标红提示；V8 用精确路径查 | V8 |
| **宿主进程名与子程序同名** | 匹配错误 | 用 `QueryFullProcessImageName` 精确路径，不用进程名 | V19 |
| **`WM_CLOSE` 被某程序拦截** | 停不掉 | 3 秒超时强杀兜底 + 强杀前归属复验 | V7 |
| **`A_IconHidden` 在 BossKey 启动瞬间闪一下** | 视觉瑕疵 | 备选：`RefreshTray()` 里判断 `AHKMANAGED` 后跳过图标设置 | — |
| **本机 commit 上限（历史冻结案）** | 宿主常驻多占内存 | 内存预算 < 30MB；不配编译类后台任务；日志轮转 | V27 |
| **熔断误触发**（杀毒软件短暂杀进程） | 程序不再拉起 | 窗口 10 分钟/阈值 3 次；管理页一键重置 | V12 |
| **Hub 自身崩溃**（S7） | 三个子程序无人管，且图标已隐藏 | 计划任务每分钟自愈（Q2） | V25 |
| **原生菜单重建旧自启**（S7，B5） | 决策 #4 被架空，两套自启并存 | 关闭菜单后 2s 重协调 + 每 10 分钟周期检查 | V23 |
| **自启迁移部分失败**（S7） | 两套自启并存或旧项丢失 | 事务顺序 + 唯一时间戳备份 + 中断点回滚表 | V22 / V28 |
| **编译时 exe 被文件锁**（S7，B7） | 重编译失败 | 先停进程 → 编译到 `.new.exe` → 校验 → 原子替换 | 阶段 4 |
| **配置损坏**（S7） | 若"用默认继续跑"会启动全部程序 | 校验失败即**拒绝加载**，进安全模式，不启动任何程序 | — |
| **子程序主动 `A_IconHidden := false`**（S7） | 图标复活 | 三个程序均未写这句（已 grep 确认）；通用框架下新程序若有此句，`/include` 的 `#NoTrayIcon` 会被它覆盖 → 文档写入"新增脚本需检查无此句" | — |
| **WMI 高延迟**（S7） | 管理页卡顿 | 分级刷新：2s 轻量校验，30s 才取内存快照 | V27 |
| **`hub-pre.ahk` 运行中被删**（S7） | 图标复活 | 每次 `StartOne()` 前重建，失败拒绝启动 | V24 |
| **⚠️ 原生菜单是模态的，代理后宿主若退出会残留菜单**（阶段 2 实测发现） | 屏幕上永久留一个关不掉的菜单，用户只能点它或重启 explorer | ① `ProxyMenu` 发消息后不要在同一线程做任何等待/阻塞；② 退出前若检测到 `#32768` 存在，先发 ESC 关掉；③ 用 PowerShell 验证脚本时才能安全等待（AHK 内 `Sleep` 会被菜单消息循环吞掉） | V30 |

---

## 8. 回滚方案（B8 修复：固定顺序，每步可验证）

**⚠️ 原计划说"三个程序完全没被动过"是不成立的** —— BossKey 的 `.ahk` 和 `.exe` 都被改了。以下是修正后的完整回滚序列。

### 8.1 完整回滚（顺序不可调换）

```
1. 停止 Hub（正常退出，让它按 OnHubExit=stop 停掉子程序）
2. 确认所有子程序已停止（ProcessExist 全为 0）
   ⚠️ 若 Hub 已崩溃，先手动停止仍由它拉起的子程序，否则回滚后会留下无图标孤儿
3. 删除 HKCU\Run\AhkHub
   ⚠️ 必须先删，否则下次开机宿主又起来
4. 从 backup\autostart-<最新时间戳>\ 恢复
   - 注册表值（按保存的类型 REG_SZ / REG_EXPAND_SZ 原样写回）
   - .lnk 文件（直接拷回 A_Startup，不重建）
5. 成对恢复 BossKey
   - BossKey.ahk  ← backup\BossKey.ahk.pre-hub
   - BossKey.exe  ← backup\BossKey.exe.pre-hub
   ⚠️ 必须成对，否则源码与二进制不一致
6. 验证
   - BossKey 双击 → 图标可见、功能正常
   - web-monitor / dsh-web-tray 的自启项可直接启动
7. 最后删除 ahk-hub\ 目录
```

**禁止颠倒 3/4/5 的顺序**：先恢复自启项再删 AhkHub，会两套自启并存；先删目录再停子程序，会失去管理入口。

### 8.2 迁移中途失败的回滚（与 8.1 不同）

若迁移事务在任一步中断（备份后写 Hub 前 / 写 Hub 后删旧项前 / 删旧项后置标记前）：

| 中断点 | 现场状态 | 回滚动作 |
|---|---|---|
| 备份完成、未写 AhkHub | 旧项在，无 AhkHub | **什么都不用做**，直接用旧项 |
| 已写 AhkHub、未删旧项 | 旧项 + AhkHub 并存 | 删除 AhkHub，保留旧项 |
| 已删旧项、未置 Migrated | 只有 AhkHub | 从备份恢复旧项 + 删除 AhkHub |
| 已置 Migrated | 只有 AhkHub | 走 8.1 完整回滚 |

**必须两种都演练**（V28）：完整迁移后回滚 + 迁移中途失败后回滚。

### 8.3 不删备份

`backup\` 目录**永不自动清理**（与日志的轮转策略不同）。这是唯一能救回原自启项的东西。

---

## 9. 代码规范

- 遵循 `reference-ahk-v2-common-pitfalls` 已记的坑：
  - `RegExMatch` 不是 `RegMatch`；`match[0]` 不是 `.Value`
  - 全局变量必须在函数内 `global` 声明
  - INI 中文只认 UTF-16
  - `FileExist()` 返回属性串，用 `!= ""` 判断不要用 `= true`
  - `Gui` 收 `WM_CLOSE` 只隐藏不销毁（管理页关闭后要显式 `Destroy()` 或复用）
  - 回调参数个数必须匹配（`OnMessage` 回调固定 4 参）
  - `ControlSend` 触发不了钩子热键
  - 中文输入法在 `Edit` 里默认开且 Enter 会抢先 → 别挂钩 Enter，靠 `Default` 按钮
- 单文件、段落注释分隔（照 BossKey 风格）
- 日志必须落盘（无界面程序出问题只能看日志）

---

## 10. 交付物

| 文件 | 说明 |
|---|---|
| `ahk-hub\ahk-hub.ahk` | 宿主主脚本（唯一交付代码） |
| `ahk-hub\ahk-hub.ini` | 配置模板（UTF-16LE） |
| `ahk-hub\hub-pre.ahk` | 注入前置（宿主自动生成，也可手动放置） |
| `ahk-hub\icons\hub.ico` | 宿主图标 |
| `ahk-hub\README.md` | 使用说明 + 回滚步骤 |
| `boss-key\BossKey.ahk` | +3 行（`AHKMANAGED` 判断） |
| `boss-key\BossKey.exe` | 重新编译后的 exe（旧版备份为 `.pre-hub`） |

---

## 附录 A：调研中排除的方案

| 方案 | 为什么不用 |
|---|---|
| **AHK2Manager**（77⭐） | 要迁就它的 `scripts\` 目录 + 文件名前缀规则；且**它不隐藏子程序图标**，只汇总启停入口 —— 解决不了你的核心痛点 |
| **AHKDeck**（1⭐） | 自带**打过补丁的 AHK 内核**，需 MSVC + CMake + Python 构建；换内核风险大；本机 AHK 2.0.26，它要 2.0.31 |
| **AHKControl**（0⭐） | 纯代理不隐藏图标；作者自承"拉不起编译版 exe"（我实测能拉起，但隐藏仍是问题） |
| **通用托盘管理工具**（TrayTool 等） | Windows 托盘图标归属由 shell 按进程管理，**没有第三方隐藏接口**；这类工具只能隐藏自己的图标 |

---

## 附录 B：实施阶段实测发现的 14 个缺陷（全部已修）

> 这些是**实施时用真实运行抓出来的**，不是推演。逐条记录以备后续维护。

| # | 缺陷 | 症状 | 修法 | 严重度 |
|---|---|---|---|---|
| 1 | 顶层 `global` 关键字 | 脚本完全不执行（加载期 Warning 弹框卡住） | 顶层变量直接赋值，不写 `global` | 🔴 致命 |
| 2 | `gHubCfg := {}` 是 Object | `[]` 取值抛 "no property named __Item" | 改 `Map()` | 🔴 致命 |
| 3 | `DllCall` 的 `UInt*` 输出变量未预声明 | "local variable has not been assigned" | 先 `wpid := 0` | 🟡 高 |
| 4 | AHK v2 字符串转义用 `\"` | "Illegal character in expression" | 改 `Chr(34)` 拼接 | 🟡 高 |
| 5 | `StopOne()` 缺闭合 `}` | 语法错误 | 补 `}` | 🟡 高 |
| 6 | `GetProcessMemoryInfo` 未填 `cb` | 内存列恒为 `?`，API 返回 FALSE | `NumPut("UInt", size, buf, 0)` | 🟡 高 |
| 7 | **`StartOne` 创建时间留空** | 每次误判 PID 复用 → **无限重复拉起**（曾同时起 5 个） | 启动后立即取 `CreationDate` 填入 | 🔴 致命 |
| 8 | **"启动后立刻自杀"不算失败** | 失败计数永不涨 → **熔断永不触发**（曾连续拉起 5+ 次） | `Starting`/`Provisional` 期内判定进程消失即计失败 | 🔴 致命 |
| 9 | **`#NoTrayIcon` 是永久的** | Hub 图标彻底不显示，`A_IconHidden:=false` 也救不回 | **移除该指令**（子程序仍用它，因为要永久隐藏） | 🔴 致命 |
| 10 | `gLv.OnEvent("ItemSelect", ...)` | 抛 "Invalid callback function"，**打断整个 GUI 初始化** | 不注册该事件 | 🟡 高 |
| 11 | `Map.Delete` 对不存在的键 | 抛 "Item has no value"，管理页刷新崩溃 | 每次删前 `Has()` 守卫（`gMemCache` + 4 处 `gIdentity`） | 🟡 高 |
| 12 | **`ReconcileLegacy` 在未迁移时也执行** | **误删用户原有两条自启项**（真实发生，已从备份恢复） | 加 `if !gMigrated: return` | 🔴 致命 |
| 13 | **`Migrated` 标志与实际注册表不同步** | 回滚删了 `AhkHub` 但标志仍为 1 → 迁移被跳过 → **自启彻底失效** | 以 `AhkHub` 项是否存在为准；回滚时重置标志 | 🔴 致命 |
| 14 | 空字符串参与 `>` 比较 | 抛 "Expected a Number"（回滚路径直接崩） | `StrCompare` | 🟡 高 |

### 另外 3 条"非缺陷但必须知道"的行为

| 现象 | 真相 |
|---|---|
| 强杀 Hub 后托盘留下 10 个僵尸图标 | Windows 不立即清理被强杀进程的 `Shell_NotifyIcon` 注册；正常退出无此问题 |
| explorer 重启后 Hub 图标消失 | 已加 `OnMessage(0x052C, OnTaskbarCreated)` 重新注册 |
| `#NoTrayIcon` 对子程序有效、对 Hub 有害 | 同一条指令，两种用法相反：子程序要"永久隐藏"，Hub 要"显示入口" |

## 附录 C：验收执行结果（2026-12-04）

| # | 检查项 | 结果 |
|---|---|---|
| V1 | 托盘只剩 1 个 AHK 图标 | ✅ 目视确认（只有 hub 图标，三子程序图标全隐藏） |
| V2 | 右键弹总菜单列出 3 程序 | ✅ |
| V3 | web-monitor 菜单可弹 | ✅ `hwnd=590736` |
| V4 | dsh-web-tray 菜单可弹 | ✅ `hwnd=197854` |
| V5 | BossKey 菜单可弹 | ✅ `hwnd=11277218`（新编译 exe） |
| V6 | 管理页 3 行 + 状态/PID/内存正确 | ✅ 见 `logs/manager-shot.png`（26.2/27.5 MB 与任务管理器一致） |
| V9 | 启动后图标不出现在托盘 | ✅ BossKey 启动后托盘无新图标 |
| V10 | 杀掉 web-monitor → 自动拉起 | ✅ 24056 被杀，6 秒后 9560 起来 |
| V11 | 连续 3 次失败 → 熔断 | ✅ 用 `ExitApp(3)` 模拟脚本实测：3 次后 `Tripped=1` |
| V12 | 重置熔断 | ✅ 代码已备（管理页按钮） |
| V13 | 迁移后旧自启项消失、AhkHub 存在、三程序仍起 | ✅ 注册表终态正确 |
| V14 | 恢复原自启项 | ✅ 两条原值一字不差恢复，AhkHub 已删 |
| V16 | `Ctrl+Alt+S` 弹总菜单 | ✅ 热键已实测空闲并注册 |
| N1 | 新编译 exe 在 AHKMANAGED 下菜单仍可代理 | ✅ |

## 附录 D：0.1.1 审核修订（2026-12-04）

对 0.1.0 做了一轮完整审核（通读 1862 行 + 对照本设计文档 + 只读探针取证），把发现的问题全部修掉，在隔离副本上跑全量回归后部署。本附录是这轮的完整记录。正文各节描述的目标行为不变；实现与正文有出入的地方在 D.4 逐条列明。

### D.1 结论

0.1.0 不宜继续使用：有 2 个会直接破坏子程序的缺陷（D.2 的 A、B），其余大多是"功能看起来在、实际不生效"（停止被拉回、熔断永不触发、通知参数反了、exe 图标不隐藏……）。

### D.2 发现与修法

行号指 0.1.0 的 `ahk-hub.ahk`（旧版留在 `backup\ahk-hub.ahk.v0.1.0-*`）。

**阻断级**

| # | 问题 | 后果 | 0.1.1 修法 |
|---|---|---|---|
| A | `ExtractScriptPathFromCmd` 取命令行里第一个 `.ahk`（697–722） | 受管实例的命令行是 `AutoHotkey64.exe /include hub-pre.ahk x.ahk`，取到的是注入文件 → Hub 重启后认不出自己在管的子程序，当成"已停止"再拉一份（`#SingleInstance Force` 会换掉健康实例） | `TokenizeCmdLine` 按参数位置解析，跳过开关以及 `/include`、`/iLib` 后面那个文件 |
| B | 没有单实例保护（`#SingleInstance Off` 且无互斥量；§3.3.1 要求的命名互斥量没实现） | 两个 Hub 互相把对方拉起的子程序换掉，无限拉锯。实机 19:36–19:37 发生过，`ahk-hub-state.ini` 里 web-monitor 的两条失败记录就是它留下的 | `EnsureSingleInstance()`：按标题前缀找同类主窗口 + 命名互斥量 `Local\AHKHub.SingleInstance.<脚本路径>`；第二个实例给首实例发 `HUB_MSG`（0x8001）打开管理页后自退 |

**严重级**

| # | 问题 | 后果 | 0.1.1 修法 |
|---|---|---|---|
| C | `StopOne`（881–937）只置 `Phase := "Stopped"`，没有"用户意图" | 管理页「停止」后 ≤5 秒被看门狗拉回，"停止"形同虚设 | `UserStopped` 标志：管理页 / 托盘的停止先立意图再动手，看门狗跳过；点「启动」或 Hub 重启时清除 |
| D | `WatchTick` 在宽限期到点时清空 `FailLog`（1475–1480），`StableSec` 分支是死代码（1518–1526） | 启动后立刻崩溃的循环永不熔断（V21 要求必须熔断）。实机 19:37 日志里就是反复拉起 | 失败 = 时间窗内的"进程消失（宽限期内 / 稳定期内 / 运行中）+ 启动失败"，不再有"到点清零"；稳定与否从启动那一刻算，同一拍就能判定 |
| E | `Main` 只在启动循环里认 `--no-start-children`（171–185），看门狗照常启动 | 调试模式下 Hub 仍会把子程序拉起来（19:36:04 日志实证） | `--no-start-children` 下看门狗、自启协调、协调定时器都不启动 |
| F | `BuildProgram` 里 `Path` 不存在就 `return false`（379–387） | 挪一次目录，整份配置被拒，所有程序都不启动 | 只把这一个程序标成 `ConfigError`（管理页显示「✖ 配置错误」），其余照常 |
| G | 所有 `TrayTip` 调用都是 `(标题, 正文, 选项)`（947、1343–1410、1494、1536 等 16 处） | AHK v2 的签名是 `Text, Title, Options` → 通知的标题和正文全部错乱 | 统一走 `Notify(msg, opts)` |
| H | Hub 从不设置 `AHKMANAGED`（只有注入文件里设，脚本版才生效） | 由 Hub 拉起的 exe（BossKey）图标根本不会隐藏 | `StartOneInner` 启动前 `EnvSet("AHKMANAGED","1")`、启动后清掉 |
| I | `MigrateLegacy`（1673–1751）：没有任何旧自启项时提前 `return`，不写 `AhkHub`；备份不校验落盘；留下空备份目录；连 `Autostart=0` 程序的旧自启项也删 | 全新安装 / 没配旧自启项的机器 **Hub 自己不自启**；备份失败后照样删旧项 | 迁移事务重写：备份并校验落盘 → 写 `AhkHub` 并回读 → 才删旧项 → 复核 → 标记；只接管 `Autostart=1` 程序声明的 `LegacyAutostart` |
| J | `RestoreLegacyAutostart`（1787–1847）只用最新的一个备份目录，并且先删 `AhkHub` 后恢复 | 最新目录缺某项时该程序自启丢失；恢复中途失败自启全丢 | 逐程序取"最新一份**非空**备份"；先恢复并逐项回读校验，全部成功才删 `AhkHub`；任一项失败则保留 `AhkHub`、Hub 继续运行 |
| K | 管理页「恢复自启」按钮（1408–1412）恢复到一半，Hub 继续常驻，子程序图标还是隐藏的 | 回滚后留下没有入口的隐藏进程 | 一键回滚：恢复自启 → 停看门狗 → 子程序按原方式重启（图标可见）→ Hub 退出；任一步失败就停在安全侧 |
| L | `RefreshGrid` 每 2 秒 `gLv.Delete()` + 重新 `Add`（1235–1274），违反 §3.9 | 选择、滚动、按钮操作每 2 秒被打断一次 | 行数不变就 `Modify` 就地更新；行号直接对应 `gProgs[row]`，不再按 `ShowName` 反查 |

**一般级**

| # | 问题 | 0.1.1 修法 |
|---|---|---|
| M | `OnTrayMsg` 是空函数（1111–1115），托盘菜单的状态圆点从启动后就不变 | 右键抬起时重建菜单（见 D.2-N 的竞态说明） |
| N | （修订过程中新发现）在"右键按下"里重建菜单会与"抬起"竞态：重建超过 AHK 的 15 ms 可中断间隔时，把只 `Add` 了一半的菜单弹了出去（实测连开 10 次出现 2 次） | 改在"抬起"(0x205 / `WM_CONTEXTMENU`) 里重建，整个过程放在 `Critical` 里；修复后连开 25 次 + 回归 12 次全完整 |
| O | `GetProcessCreateTime` 走 WMI（659–670），实测 94 ms/次，在看门狗和管理页刷新的热路径上 | `GetProcessTimes`，0 ms |
| P | （新发现）`FindProc` 枚举时对每个 AHK 窗口用 WMI 取命令行，约 100 ms/次；管理页首次构建 1 秒以上，2 秒一轮的刷新会把界面线程占满，违反 §3.9"不每秒调 WMI" | `NtQueryInformationProcess(ProcessCommandLineInformation)` 原生读取；WMI 只作为老系统的退路 |
| Q | （新发现）`ParseIniSections` 返回 `Map`，AHK 的 Map 按键名排序 → 程序顺序变成字母序，"按依赖逆序停止"无从谈起 | 解析时记下段的出现顺序，`gProgs` 按配置顺序 |
| R | （新发现）修订版把 `Tripped` 落盘恢复，却没有任何自动解除路径 | 窗口内的失败记录全部过期后自动解除、再试一轮；同一轮故障只通知第一次 |
| S | （新发现）`ReconcileLegacy` 收回自启项之前不备份：子程序重建的值若与最初迁移时不同、或该程序当初没备份过，回滚就还不回去 | 收回前先把它当时的值存进新备份目录（回滚取最新一份，正好还原这个值） |
| T | （新发现）读最早的 JSON 格式备份时 `\"` 的反转义写错（AHK 单引号字符串里 `\\"` 是三个字符） | 改为 `'\"'`；两种备份格式都有回归覆盖 |
| U | （新发现）运行期未捕获错误弹模态框，出错线程被卡住，无人值守时像假死（`/ErrorStdOut` 只管加载期） | 注册 `OnError`：落盘 + 托盘提示，不弹框 |
| V | 状态文件、`Migrated` 标志、`HubCmd` 写死 `A_ScriptDir`，忽略 `--config` | 都跟着配置文件走 |
| W | `--restore-autostart` 在 Hub 运行时照做，和常驻 Hub 互相踩；重复的 dry-run 代码块（116–119） | Hub 运行中拒绝并提示改用管理页按钮；清理重复代码 |
| X | exe 类野生实例无法从外部判断是否受管 | 一律原样收养，不重启（强停 BossKey 会把它藏着的窗口放出来） |

### D.3 回归与部署记录

隔离副本回归（`tools\regress\`，说明见其中的 README）：

| 组 | 场景 | 结果 |
|---|---|---|
| 第一组 | S2 单实例、S3 收养不重启、S4 野生转受管、S5 exe 环境变量 / 带空格参数、S6 看门狗 | 28 项全过 |
| 第二组 | S7 管理页、S8 熔断全流程、S9 稳定期内崩溃、S10 沙箱迁移 / 回滚事务、S11 一键回滚、S12 菜单关闭后协调、S13 托盘菜单、S14 连开菜单完整性 | 97 项全过 |

部署（2026-12-04 22:26）：备份旧版 → 换新版 → 实机目录 `--dry-run` → 给旧 Hub 发 `WM_CLOSE`（旧版收到关闭不会停子程序）→ 用与 `AhkHub` 自启项相同的命令启动。结果：web-monitor 原进程直接收养（PID 17392 未重启）；dsh-web-tray 的野生实例转成受管（图标隐藏）；BossKey 原样未动；`AhkHub` 自启项未变。部署后核对管理页三行内容、托盘菜单连开 3 次均完整、日志无异常。

### D.4 实现与正文的出入（设计裁定）

| 正文 | 实际实现 | 理由 |
|---|---|---|
| §3.7 "只有进入 `RunningStable` 才清零"失败计数 | 按时间窗计数，不做"稳定即清零" | "稳定即清零"正是快速崩溃永不熔断的根源（D.2-D）；时间窗本身已经限定了计数范围 |
| §3.7 熔断解除途径 2"时间窗外的失败记录自动剔除" | 明确为：窗口内的失败记录全部过期后 `Tripped` 自动解除，再试一轮 | 否则熔断就是永久的，程序坏一次就再也不拉起；有自动解除后最坏情况是每个窗口试 `BreakerCount` 次 |
| §8.1 回滚步骤"先删 `AhkHub`" | 先恢复旧项并校验，成功后才删 `AhkHub` | 两套自启暂时并存能在下次开机自愈；自启丢了不能 |
| §3.3.1 第二实例转发 | 用 `WM_APP` 消息（0x8001）而非 `WM_COPYDATA` | 只需要传一个命令码，不需要跨进程内存 |
| §3.9 管理页"每 2 秒刷新" | 刷新只做 PID 记忆校验（纯 Win32），内存每 30 秒才取一次 | 满足"不每秒调 WMI" |
| 新增：测试钩子 | 环境变量 `AHKHUB_RUN_KEY` / `AHKHUB_RUN_VALUE` / `AHKHUB_STARTUP_DIR` 可把自启操作指到沙箱 | 回归要验证迁移 / 回滚事务又不能动真实注册表；正常使用不要设置 |
| 新增：程序顺序 | `gProgs` 严格按 ini 里的出现顺序 | 见 D.2-Q |

### D.5 未做 / 待定

| 项 | 状态 |
|---|---|
| Q2 计划任务自愈（Hub **进程**被杀后自动重启） | **未实现，等用户决定**。代价是 多一个登录触发的计划任务。注意 0.1.2 之后"自启项被删"这一半已经有了出路（托盘菜单开关 + `--autostart` 启动自动补写，见附录 E），剩下的只是进程级的自愈 |
| BossKey 的开机自启 | 0.1.2 起改为 `Autostart=1`，由 Hub 拉起（见附录 E）；它手动启动时图标可见仍属预期，从管理页「重启」即转为受管隐藏 |
| 附录 C 的验收项 | 其中 V1"托盘只剩 1 个图标"只在三个程序都由 Hub 拉起时成立；2026-12-04 23:01 起三个程序都是 Hub 拉起的，实测主托盘 / 溢出区都没有它们的图标 |

## 附录 E：0.1.2 Hub 自启开关与 BossKey 纳入自启（2026-12-04）

### E.1 起因

用户反馈两点：① BossKey 的开机自启也交给 Hub；② "Hub 右键中怎么没有 Hub 自己的自启动选项"。查证属实——正文 §3.8 里 `AhkHub` 自启项只在迁移事务里写一次（`MigrateLegacy` 第 2 步），之后没有任何开关；D.5 的 Q2 也未做。等于自启项一旦被卫士类软件或手动删掉，用户既看不到也没处开，想关也关不掉。

顺带查清：启动文件夹里从来没有 `BossKey.lnk`（BossKey 自己的"开机自启"原本就没开），Hub 配置里的 `LegacyAutostart=Startup:BossKey.lnk` 只是预留，所以把 BossKey 改成 `Autostart=1` 不会误删任何东西。

### E.2 改动

| 项 | 内容 |
|---|---|
| 配置 | `[Hub] Autostart`：缺省 = 开，只有明确写 `0` 才算"用户关掉了"。托盘菜单的开关改写的就是它；`ahk-hub.ini.example` 里已带注释 |
| 托盘菜单 | 新增「Hub 开机自启」（带勾；勾选态 = 注册表里那一项现在在不在，每次右键重建时实时读），位置在「重置全部熔断」与「编辑配置」之间 |
| 开 | `SetHubAutostart()`（写 Run 项并回读校验，命令与开机时一致）→ ini 记 `Autostart=1` → 立刻 `ReconcileLegacy()`，把 Hub 关着期间子程序自己重建的自启项收回（否则下次开机两套自启同时生效） |
| 关 | 先确认（列出会跟着不自启的受管程序，并指路管理页「恢复原自启」）→ **先把 `Autostart=0` 落盘并回读**，成功了才删 Run 项；删后再回读 |
| 迁移 | `MigrateLegacy` 开头：`HubManagesBoot()` 为假（没有 Run 项且 `Autostart=0`）时不补写、也不接管任何旧自启项 |
| 协调 | `ReconcileLegacy` 同理：Hub 自启关着时不收回子程序的自启项 |
| 状态输出 | `PrintStatus` 末尾多一行 `Hub 自启项: 有/无（配置 [Hub] Autostart=x）`，`--dry-run` 里能看到 |
| 实机配置 | `ahk-hub.ini` 的 `[Program.boss-key] Autostart=0 → 1`（只动这一个字节，编码 / 换行原样） |

### E.3 设计裁定（自审时改掉的两处）

| 初版写法 | 问题 | 定稿 |
|---|---|---|
| 关：先删注册表项，再写 ini | ini 写失败（只读 / 权限）时，下次 `--autostart` 启动会把自启项补回来，等于没关 | 先落盘回读、再删注册表——与 §3.8.3"先备份校验再删"同一原则 |
| 协调 / 迁移不看 Hub 自己是否自启 | Hub 自启关着时，某程序自己在菜单里勾了"开机自启"会被 Hub 收走；而那时这是它唯一的开机入口 | `HubManagesBoot()` = 有 Run 项 **或** `Autostart≠0`；为假时迁移与协调都不碰子程序的自启项；在菜单里重新打开时立刻协调一次 |

推论（README 已写明）：BossKey 改成 `Autostart=1` 之后归看门狗管——在它自己的菜单里点「退出」会在 5 秒内被拉回（Hub 分不清"崩了"和"用户自己退的"），想让它停住要用管理页的「停止」。

### E.4 回归与部署记录

隔离副本回归（`tools\regress\`；套件现在每次都从项目目录拷贝当前脚本）：

| 组 | 场景 | 结果 |
|---|---|---|
| 第一组 | S2–S6（同 D.3） | 28 项全过 |
| 第二组 | S7–S14（同 D.3；S13 的命令项断言加了新菜单项，S14 的完整菜单数 19 → 20）+ **S15 Hub 自启开关 21 项** | 118 项全过 |

合计 146 项全过（约 14 分钟）。`ahk-hub.ini.example` 另用临时副本 `--dry-run` 校验，9 项全过。

顺带修了套件自己的一个缺陷：`setup-hubtest.py` 原先不拷贝脚本，依赖测试目录里已有的副本——临时目录清掉后套件直接跑不起来，更糟的是可能测到旧副本（假全绿）。现在每次从项目目录拷贝当前脚本。

部署（2026-12-04 23:50）：备份 `ahk-hub.ahk.v0.1.1-*` 与 `ahk-hub.ini.pre-v0.1.2-*` → ini 只改一个字节（`[Program.boss-key] Autostart=0 → 1`，与备份逐字节比对确认）→ 核对"被测字节 = 部署字节"→ `tools\restart-hub.ps1`（旧 Hub 25992 收 `WM_CLOSE` 退出，子程序不中断；新 Hub 13144）。结果：三个子程序原 PID 被收养（22876 / 16332 / 11776）；状态输出 `Hub 自启项: 有（配置 [Hub] Autostart=1）`；迁移显示已完成、协调无动作（启动文件夹里本来就没有 `BossKey.lnk`）；日志无异常。实机核对：托盘菜单 18 项、「Hub 开机自启」带勾；点它、在确认框里答"否"之后注册表值与 ini 的哈希都没变；管理页三行均为"运行 / 自启 = 是"。

没在实机上做的：确认框答"是"的真实关闭与再打开。同一条代码路径已在沙箱 S15d–i 覆盖；实机上不想只为测试把真实自启项删一遍。

## 附录 F：0.1.3 托盘菜单程序行修复（2026-12-05）

### F.1 现象与取证

2026-12-05 早上复查实机日志，发现一条此前没有过的记录：

```
2026-12-05 08:02:15 !! 未捕获异常: This local variable has not been assigned a value. @ ...\ahk-hub.ahk:1339 () p
```

第 1339 行是托盘菜单程序行的回调 `(*) => ProxyMenu(p)`，`p` 是 `for p in gProgs` 的循环变量。前后对照：08:02:35 起的 5 次「代理弹出菜单」都成功，但那些走的是管理页的「弹它的菜单」（按钮直接调用 `ProxyMenu`，不经过这个闭包）。整个实机日志里程序行只被点过这一次——也就是说从 0.1.0 起，托盘菜单里的程序行**从没弹过菜单**；`OnError` 把异常落成一行日志加一个气泡，用户看到的就是"点了没反应"。

回归为什么没抓到：S13 只断言程序行的文字与圆点，真实点击的只有「全部停止 / 全部启动」；S12 的代理菜单走管理页按钮。程序行这个入口从来没有被套件真实激活过。

### F.2 根因（本机 AHK 2.0.30 实测）

用独立脚本把几种写法各建 3 个回调、循环结束后再调用：

| 写法 | 循环结束后调用回调 |
|---|---|
| `for p in gProgs` → 闭包捕获 `p` | 全部报 `This local variable has not been assigned a value`——循环变量在循环结束时被清空，所有闭包引用的是同一个变量 |
| `for i, p in gProgs` → 捕获 `p` | 同上 |
| 循环体里 `prog := p` → 捕获 `prog` | 不报错，但 3 个回调全是最后一个值（各次迭代共享同一个变量） |
| 工厂函数 `TrayProxyFor(prog) => (*) => ProxyMenu(prog)` | 各行各自正确；按 Menu 的 3 参数方式调用、多次重建后旧回调仍然正确 |
| `((prog, *) => ProxyMenu(prog)).Bind(p)` | 同样正确（未采用，可读性差一档） |

全脚本只有这一处闭包捕获了循环变量（其余托盘项、按钮的闭包都不捕获变量）。"重载配置"是整脚本 `Reload()`，不存在进程里留着指向旧程序对象的回调的问题。

### F.3 修法

新增 `TrayProxyFor(prog)`（段 F 开头），`BuildTrayMenu` 里改为 `A_TrayMenu.Add(…, TrayProxyFor(p))`。版本号 0.1.3。对外行为不变，只是程序行现在真的能用。

### F.4 回归与部署记录

套件新增 **S16**（9 项）：真实激活托盘菜单的程序行——「OK测试」行弹出脚本子程序自己的菜单，「EXE测试」行弹出 exe 子程序的菜单（不是同一个程序的），日志按点击顺序各点名一次；菜单重建后再点同一行仍正确；程序已停的行和配置错误的行只提示、不抛异常；全程无 `未捕获异常`、Hub 进程不变。

反向对照（先在还有 bug 的脚本上跑）：修复前 S16 → 6 项红，沙箱日志 5 条 `未捕获异常 …:1339 () p`（五次点击各一条），与实机那条完全一致；修复后 9 项全过。

第一次全量遇到一个与修复无关的干扰：第一组 28 项全过；第二组里 S14（12 次连开托盘菜单）漏开 3 次，S15b 的点击因此没发出去，共 7 项红；S16 全过。取证过程：① Hub 日志无任何错误；② 漏开的表现是"菜单没出现"，而不是 S14 要防的"菜单出现但只有半截"（后者 0 次）；③ 同一被测脚本单独重跑 S14 / S15 / S16 仍有同类漏开（10/12、S15c）；④ 探针显示当时系统持续有真实键鼠输入（空闲时间恒为 0 ms，并采到鼠标键被按住）；⑤ 探针把轮询间隔从 250 ms 缩到 10 ms 后，漏开率从 17~25% 降到 0~4%。结论：有人在点鼠标，弹在光标处的测试菜单在套件查到之前就被收掉了。套件此前对这种干扰不健壮，已改：弹托盘菜单统一走 `Open-TrayMenu`（15 ms 轮询；尝试期间检测到人工输入而菜单没出现 → 重试并计数，不算失败；完全无输入仍不出现才算失败），子程序弹出的菜单改用 `Wait-MenuWin`。详见 tools/regress/README.md。

部署（2026-12-05 09:45）：部署前核对 `ahk-hub.ahk` 自全量回归以来未改动（与被测副本 SHA256 一致）。v0.1.2 的精确回滚件由当前脚本反推三处改动重建（91281 字节 / 2521 行，与修复前实测的已部署文件一致），存为 `backup\ahk-hub.ahk.v0.1.2-*`。`tools\restart-hub.ps1`：旧 Hub 13144 退出，新 Hub 14384（日志 `===== AHK Hub 0.1.3 启动 =====`），三个子程序原 PID 收养（22876 / 16332 / 11776），`Hub 自启项: 有（配置 [Hub] Autostart=1）`，启动日志无错误。

实机点击验证（09:46）：托盘菜单 18 项；点「web-monitor」行 → 日志 `[web-monitor] 代理弹出菜单 hwnd=1376292`，web-monitor 自己的菜单窗口出现；点「dsh-web-tray」行 → `[dsh-web-tray] 代理弹出菜单 hwnd=3611182`；无 `未捕获异常`。这正是 08:02 点了没反应的那个入口。

正式全量（09:55–10:01）：第一组 28 项 + 第二组 127 项 = **155 项全过**，耗时 5 分 33 秒，无重试记录，被测字节与部署字节 SHA256 一致。

中间有一次"假全绿"被条数核对拦下，记在这里：改完套件的第一次重跑结尾是 ALL PASS，但逐场景数 PASS 行只有 154 条——S12 的第一条断言因为条件从布尔换成了菜单窗口句柄（IntPtr），`Check([bool]$Cond)` 当场参数绑定失败，整条断言被跳过、失败计数没加（菜单其实弹出来了，下一行还打印了它的菜单项，但这不是有效的全绿）。处理：`Check` 的条件参数不再声明类型，函数内自己转（`$null` / 0 / 零句柄为假）；每组带检查项计数对账（`run-all.ps1` 传入 28 / 127，少跑一条即退出码 99），并用故意少跑的方式验证过对账确实会报警。
