# AHK Hub —— AHK v2 小软件托盘聚合管理器

> 版本：0.1.1 · 2026-12-04
> 设计文档：[PLAN.md](PLAN.md)（0.1.1 审核修订的发现与修法见**附录 D**）

## 它做什么

把本机常驻的 AHK v2 小软件**收进一个托盘图标**：

- **由 Hub 拉起的子程序图标真隐藏**，托盘只留 Hub 自己一个图标
- **右键 Hub 图标** = 总菜单，点程序名 → 弹出**它自己的原生菜单**（零信息损失）；菜单里的状态圆点每次右键都是实时的
- **左键 Hub 图标** = 管理页，表格显示状态/PID/内存/自启，带启动/停止/重启按钮
- **统一启动与自启**：Hub 负责拉起子程序，旧自启项集中到 `AhkHub` 一条（迁移前逐项备份）
- **看门狗**：崩了自动拉起；一个时间窗内反复失败就熔断，停手一个窗口后自动再试（见下）
- **热键 `Ctrl+Alt+S`** 弹总菜单
- **同一份脚本只有一个实例**：再点一次只是把已运行 Hub 的管理页叫出来

## 当前纳管的程序

| 程序 | 类型 | 开机自启 | 图标 |
|---|---|---|---|
| `web-monitor` | 脚本 | 是（Hub 拉起） | 隐藏 |
| `dsh-web-tray` | 脚本 | 是（Hub 拉起） | 隐藏 |
| `BossKey` | exe（带 `AHKMANAGED` 钩子） | 否 | 由 Hub 启动时隐藏；**手动双击启动时可见** |

关于图标：

- 脚本版程序如果被你手动双击启动（图标露着），Hub 启动时会把它**转成受管**：先正常关掉，再由 Hub 重新拉起，图标随之隐藏。
- exe 版（BossKey）Hub 没法从外部判断是不是自己拉起的，所以**一律原样收养**，不会重启它（强停 BossKey 会把它藏着的窗口放出来）。现在正在跑的这个 BossKey 就是手动启动的，所以它的图标还在。想让它也隐藏：在管理页选中它点「重启」，或者把 ini 里它的 `Autostart` 改成 1。

## 怎么用

### 日常

- 开机自动启动（`HKCU\Run\AhkHub` → `--autostart`）
- 右键托盘图标 → 选程序 → 弹它自己的菜单
- 左键托盘图标（或 `Ctrl+Alt+S`，或再运行一次 Hub）→ 管理页
- **想让某个程序保持停止**：在管理页选中它点「停止」。看门狗不会再把它拉起来，直到你点「启动」，或者 Hub 重启（Hub 重启 / 开机时自启的程序会照常再拉起；想彻底不自启就把 ini 里的 `Autostart` 改成 0）。
- 管理页状态列的含义：`● 运行` / `◐ 启动中` / `○ 已停（不自动拉起）` / `⚠ 熔断` / `❓ 状态未知` / `✖ 配置错误`

### 看门狗与熔断

- 子进程消失（启动后宽限期内、稳定期内、运行中）或启动失败，都算一次失败，按时间窗计数（`BreakerWindow`，默认 600 秒）。
- 窗口内满 `BreakerCount`（默认 3）次 → **熔断**：不再拉起，弹一次托盘通知，状态落盘（Hub 重启也不会忘）。
- 熔断 = 停手一个 `BreakerWindow`。窗口内的失败记录全部过期后**自动解除**，再试一轮。所以最坏情况是每个窗口试 3 次，不用人守着点重置；同一轮故障里只通知第一次，不会每 10 分钟响一次。
- 想立刻再试：管理页「重置熔断」，或直接点「启动」（手动启动会顺带解除熔断）。

### 加一个新程序

只需改 `ahk-hub.ini`，加一段（仓库里有一份逐项带注释的模板 `ahk-hub.ini.example`，注意 ini 里不能写行尾注释）：

```ini
[Program.my-tool]
Path=C:\path\to\my-tool.ahk
Type=script              ; script 或 exe
Args=                    ; 可留空；带空格的参数用双引号包起来
ShowName=我的工具
HideTray=1               ; 1=隐藏图标 0=保留
SupportsManaged=1        ; 脚本恒为 1；exe 需已加 AHKMANAGED 钩子
Autostart=1              ; 开机是否由 Hub 拉起
StartupGraceSec=8
LegacyAutostart=         ; Run:值名 或 Startup:文件名；没有就留空
WorkDir=                 ; 留空 = 程序自己所在目录
```

然后「重载配置」或重启 Hub。管理页和托盘菜单里的顺序 = ini 里的顺序。

重启 Hub 跑 `tools\restart-hub.ps1`：先正常关闭（子程序不中断），再按开机自启的同款命令启动，并检查启动日志。

- 某个程序的 `Path` 不存在时，**只有这一个程序**被标成「✖ 配置错误」，其余照常。
- `LegacyAutostart` 只对 `Autostart=1` 的程序有意义：Hub 会把它原来的自启项备份后接管。`Autostart=0` 的程序自启归它自己管，Hub 不碰。

⚠️ **脚本版**只改配置即可（`/include` 注入 `#NoTrayIcon`）。
⚠️ **编译版 exe**必须先在源码里加这段并重编译：

```ahk
if (EnvGet("AHKMANAGED") = "1")
    A_IconHidden := true
```

⚠️ 新脚本**不要**自己写 `A_IconHidden := false`（会把注入的隐藏覆盖掉）。

## 命令行

| 开关 | 作用 |
|---|---|
| `--autostart` | 开机模式：迁移自启 + 拉起子程序 |
| `--no-start-children` | 只起 Hub：不拉子程序，看门狗和自启协调也都不启动（调试） |
| `--show-manager` | 启动后直接打开管理页（调试） |
| `--dry-run` | 只打印发现结果，不做任何实际动作 |
| `--config <路径>` | 用指定配置文件（状态文件、日志名跟着配置走） |
| `--no-migrate` | 跳过自启迁移 |
| `--restore-autostart` | 恢复原自启项并退出（回滚用）。**Hub 运行中会被拒绝**并提示——这时请用管理页的「恢复原自启」 |
| `--keep-children-on-exit` | 点「退出」时保留子程序（默认会把它们都停掉） |

⚠️ **从 cmd / PowerShell 启动，不要用 Git Bash**——MSYS 会把 `/include`、`/ErrorStdOut` 这类正斜杠参数改写成路径。

## 回滚

**方式一（推荐）：管理页 → 「恢复原自启」**，一步做完下面所有事：

1. 从 `backup\autostart-*\` 里取每个程序**最新一份非空备份**，恢复原来的自启项（注册表值的类型原样保留），逐项回读校验；
2. 全部成功后才删掉 `AhkHub`，并把 `Migrated` 标志复位；
3. 正在运行的子程序按原方式重新启动（各自的图标恢复可见），然后 Hub 退出。

任一项校验失败时不会删 `AhkHub`，Hub 也继续运行（宁可两套自启暂时并存——下次开机会被 Hub 收敛回受管状态——也不让自启丢掉）。

**方式二：手动**

1. 右键托盘 → 退出（会按逆序停掉子程序）
2. 跑 `ahk-hub.ahk --restore-autostart`
3. BossKey 如需还原：用 `backup\BossKey.ahk.pre-hub` + `backup\BossKey.exe.pre-hub` 覆盖回去
4. 最后删 `ahk-hub\` 目录

⚠️ **顺序不能颠倒**（先停 Hub → 再恢复自启 → 最后删目录），否则会留下没有入口的隐藏进程。

`backup\` 里的自启备份有两种格式：最早的 `autostart-20261204-180006` 是 PowerShell 导出的 JSON，之后的是 `Name= / Kind= / Value=` 纯文本，回滚两种都认。Hub 每次"收回"子程序自己重建的自启项之前也会先备份一次，所以回滚还原的一定是被拿走时的那个值。备份目录不会自动清理。

## 目录结构

```
ahk-hub\
├── ahk-hub.ahk           # 主脚本
├── ahk-hub.ini           # 配置（UTF-16LE + BOM）
├── ahk-hub.ini.example   # 带注释的配置模板（仓库里只有它；本机配置和运行期产物不入库）
├── ahk-hub-state.ini     # 熔断状态（自动生成）
├── hub-pre.ahk           # 注入前置（自动生成，Hub 会自愈）
├── icons\hub.ico         # 托盘图标
├── logs\                 # 日志 + 诊断截图
├── backup\               # 自启备份（永不自动清理）+ 旧版脚本
├── tools\                # 辅助脚本（图标生成、测试探针）；restart-hub.ps1 = 安全重启 Hub
└── tools\regress\        # 隔离回归套件（见下）
```

## 回归测试

改过 `ahk-hub.ahk` 之后跑一遍（约 12 分钟，不碰正在运行的 Hub、真实的 Run 键和启动文件夹）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\tools\regress\run-all.ps1"
```

0.1.1 发布前的结果：第一组 28 项 + 第二组 97 项，共 125 项全过。场景说明见 [tools/regress/README.md](tools/regress/README.md)。

## 实测中踩过的坑（供后续维护参考）

这些全部是 2026-12-04 在本机实测得出，不是推测：

**AHK 本身**

1. **顶层 `global` 关键字会触发加载期 Warning**，导致脚本完全不执行 → 顶层变量直接赋值，不加 `global`
2. **`#NoTrayIcon` 是永久的**：之后 `A_IconHidden := false` 也**无法**恢复图标（官方文档说法在本机 Win10 上不成立）。Hub 必须显示图标 → 不能用该指令
3. **`TraySetIcon` / `A_IconTip` / `A_TrayMenu` 重建都不会唤醒被隐藏的图标**（这条是对的，与文档一致）
4. **`GetProcessMemoryInfo` 的 `cb` 字段必须先填结构大小**，否则 API 返回 FALSE（内存显示 `?`）
5. **`Map.Delete` 对不存在的键抛 `Item has no value`** → 每次删前 `Has()` 守卫
6. **空字符串参与 `>` 比较抛 `Expected a Number`** → 用 `StrCompare`
7. **`gLv.OnEvent("ItemSelect", ...)` 抛 `Invalid callback function`**，会打断整个 GUI 初始化 → 不注册该事件
8. **AHK v2 字符串转义是 `""`（或反引号）不是 `\"`**；单引号字符串里反斜杠就是普通字符，`'\\"'` 是三个字符
9. **`DllCall` 的 `UInt*` 输出参数变量必须预先赋值**
10. **没有 `A_Pid`**（要自己 PID 用不带参数的 `ProcessExist()`）；**`HasValue()` 是 v2.1 才有的**，本机 v2.0.30 不能用
11. **`/ErrorStdOut` 只管加载期错误**：运行期未捕获错误照样弹模态框，会把出错线程卡住，无人值守时就像"假死" → Hub 注册了 `OnError`：落盘 + 托盘提示，不弹框
12. **`if` 的主体是单行 `try` 时后面不能直接接 `else`**（加载期报 Unexpected Else），要加花括号
13. **`FileDelete` 对不存在的文件会抛异常**；`Buffer` 对象不能直接 `+ 8`（用 `buf.Ptr + 8`）
14. **AHK 的 `Map` 按键名排序**，`for k, v in map` 不是插入顺序 → 要保留 ini 里的顺序得自己记一个数组
15. **`/Validate` 会被加载期 Warning 挂死**（不要用它做语法检查，直接跑 `--dry-run`）
16. **`TrayTip` 的签名是 `Text, Title, Options`**，写反了通知的标题和正文就全乱
17. **MsgBox 的「确定」按钮控件 ID 是 2**，不是 IDOK(1)——用脚本自动点弹框时注意

**进程识别与启动**

18. **受管实例的命令行是 `AutoHotkey64.exe /include hub-pre.ahk x.ahk`**：取"第一个 .ahk 参数"会取到注入文件 → 认不出自己在管的子程序，重复拉起。要跳过 `/include`、`/iLib` 后面那个参数
19. **PID 记忆必须带进程创建时间**，否则 PID 被系统复用时会误判；创建时间用 `GetProcessTimes`（纯 Win32，0 ms），别用 WMI 的 `Win32_Process.CreationDate`（实测 94 ms）
20. **读别的进程的命令行别走 WMI**（约 100 ms/次，管理页每 2 秒刷新一轮会把界面线程占满）。用 `NtQueryInformationProcess(ProcessCommandLineInformation)`；注意它的输出缓冲区 = `UNICODE_STRING` 头 + 正文，给小了返回 `STATUS_INFO_LENGTH_MISMATCH`
21. **Hub 必须自己给 exe 子程序设 `AHKMANAGED=1`**（子进程继承 Hub 的环境）；脚本版靠 `/include` 的注入文件在自己进程里设。启动完要清掉，免得"按原方式启动"误继承
22. **exe 子程序无法从外部判断是否受管** → 一律原样收养，不重启
23. **同一份脚本没有单实例保护时**，两个 Hub 会互相把对方拉起的 `#SingleInstance Force` 子程序换掉，无限拉锯 → 命名互斥量 + 按标题前缀找同类主窗口

**看门狗 / 熔断**

24. **"启动后立即自杀"不算启动失败**——若不专门判定，失败计数永远不涨、熔断永不触发。启动观察期内进程消失也必须计数
25. **别在启动观察期到点时清空失败计数**，也别只在"进入稳定期"才清零：按时间窗计数，窗口过期自动剔除
26. **管理页「停止」要先立"用户意图"再动手**，否则看门狗 5 秒内就把它拉回来，"停止"形同虚设
27. **熔断状态要落盘**（Hub 重启 / 开机不能忘），但也必须有自动解除路径，否则程序坏一次就永远不再拉起

**菜单与界面**

28. **原生菜单是模态的**：`PostMessage(0x404)` 后宿主不能在同一个线程 `Sleep`，否则卡住；宿主被杀会**永久残留菜单**在屏幕上（已加 `CloseAnyStrayMenu()` 兜底）
29. **别在"右键按下"(0x204) 里重建托盘菜单**：重建超过 15 ms（AHK 默认可中断间隔）时，"抬起"消息会插进来把只 `Add` 了一半的菜单弹出去，用户看到只有两三项的残缺菜单（实测 10 次出现 2 次）。要在"抬起"(0x205) 里重建，并且整个过程放在 `Critical` 里
30. **托盘菜单每次重建，菜单项的命令 ID 都会变**
31. **管理页的 ListView 不能每轮 `Delete()` + 重建**：会打断选择 / 滚动 / 按钮操作。行数没变就 `Modify` 就地更新
32. **行与程序要按行号对应**（`gLv.GetNext(0, "F")` → `gProgs[row]`），别按 `ShowName` 反查，重名会拿错

**自启迁移 / 回滚**

33. **自启迁移的 `Migrated` 标志必须与注册表实际状态交叉校验**——否则回滚后标志残留会导致迁移被跳过、自启彻底失效
34. **迁移顺序固定**：备份并校验落盘 → 写 `AhkHub` 并回读 → 才删旧项 → 复核。任何一步失败都停在旧项原样保留的位置
35. **回滚顺序反过来**：先恢复旧项并逐项回读校验 → 全部成功才删 `AhkHub`。先删后恢复一旦中途失败，自启就没了
36. **协调（收回子程序重建的自启项）只能在迁移完成后做，且只管 `Autostart=1` 的程序**；收回前要先备份它当时的值
37. **注册表值的类型会丢**：`REG_EXPAND_SZ` 要连同类型一起备份（`RegQueryValueExW` 读原始值），回滚时按原类型写回
38. **本机 `Ctrl+Alt+A` 已被 BossKey 占用**，Hub 用 `Ctrl+Alt+S`

## 已知限制

- AHK 的 `Menu.Show()` 弹出的是自绘 popup，**不生成 `#32768` 原生窗口**，所以"悬停展开子菜单"不可靠 → 总菜单是"点程序名 → 弹它原生菜单"
- 强杀 Hub 会留下托盘僵尸图标（Windows 不立即清理），需重启 explorer
- Hub 被强杀时子程序的托盘图标也不会自动恢复（图标由 `/include` 的 `#NoTrayIcon` 永久隐藏，这恰好符合设计）
- `AhkHub` 自启项如果被别的东西（卫士类软件、手动）删掉，Hub 自己不会补回来——设计文档里的"计划任务自愈"（PLAN Q2）还没做，等你定
