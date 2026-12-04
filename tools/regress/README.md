# AHK Hub 隔离回归套件

对 `ahk-hub.ahk` 做全量回归，**不碰正在运行的 Hub、真实的注册表 Run 键和启动文件夹**。

## 跑法

```powershell
# 从 PowerShell（不要从 Git Bash：MSYS 会把 /ErrorStdOut 这类参数改写成路径）
powershell -NoProfile -ExecutionPolicy Bypass -File "C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\tools\regress\run-all.ps1"
```

约 12 分钟，输出每个检查项 PASS/FAIL，最后一行是失败数（0 = 全过）。也可以只跑一个场景：

```powershell
.\regress2.ps1 -Only S8        # 场景名见下表
```

## 它怎么做到隔离的

- 被测 Hub 是 `%TEMP%\ahk-hub-review\hubtest\` 下的一份副本（`setup-hubtest.py` 从项目目录拷贝当前脚本并生成测试用 ini、子程序、一个用 Ahk2Exe 编译的测试 exe）。Hub 的单实例是按脚本路径区分的，所以和实机 Hub 互不影响。
- 自启迁移 / 回滚相关操作通过三个测试钩子环境变量指到沙箱：`AHKHUB_RUN_KEY`（→ `HKCU\Software\AHKHubTest\Run`）、`AHKHUB_RUN_VALUE`、`AHKHUB_STARTUP_DIR`。正常使用 Hub 时不要设置这些变量。
- 进程匹配只认"命令行里带测试目录的 AutoHotkey64.exe / tests 目录下的 exe"，不会误杀别的 AHK 脚本。
- 管理页是通过窗口消息操作的（打开后立刻隐藏），托盘菜单会真实弹出约 1 秒再发 ESC 关闭——跑的时候别正好在托盘附近点鼠标。

## 场景

| 场景 | 验证什么 |
|---|---|
| S2 | 单实例：第二个实例自己退出并让首实例打开管理页；`--no-start-children` 真的什么都不启动 |
| S3 | Hub 重启后收养受管子程序（同一个 PID，不重复启动） |
| S4 | 野生（未受管）脚本实例转受管；Path 错误的程序被跳过；Autostart=0 的不启动 |
| S5 | exe 子程序拿到 `AHKMANAGED=1` 并隐藏图标；带空格的 Args 正确切分；默认工作目录 |
| S6 | 看门狗拉起被杀的子程序，失败被计数并落盘 |
| S7 | 管理页：停止后不被拉回、启动、重启、列表就地更新、关闭只是隐藏 |
| S8 | 启动即崩 → 熔断（恰好 3 次启动）→ Hub 重启后保持 → 窗口过期自动解除 → 管理页重置 |
| S9 | 过了宽限期才崩（稳定期内崩溃）也必须熔断 |
| S10 | 沙箱里的自启迁移 / 回滚事务（类型保留、回读校验、被拒绝、回滚后再迁移、全新安装、新旧两种备份格式、有缺口时取最新的非空备份） |
| S11 | 管理页一键回滚（确认框、子程序按原方式重启、Hub 退出） |
| S12 | 代理弹出子程序原生菜单，菜单关闭后立刻协调自启项；协调前先备份；回滚还原的是被收回的那个值 |
| S13 | 托盘菜单：右键时重建、圆点实时；全部停止 / 全部启动 |
| S14 | 真实右键消息序列连开 12 次，菜单每次都完整（回归 2026-12-04 发现的残缺菜单竞态） |

## 改了 Hub 之后

1. 跑一遍 `run-all.ps1`。
2. 新加的行为补一个场景（断言写在日志、进程命令行、注册表沙箱上，不要靠截图）。
3. 加载期检查别用 `/Validate`（会被加载期 Warning 挂死），用 `dump-dialog.ps1` 这种"起得来就自己退出"的方式。

## 写测试时踩过的坑

- AHK 的 MsgBox"确定"按钮控件 ID 是 **2**，不是 IDOK(1)；给弹框发 `WM_COMMAND IDOK` 没反应，要么按真实按钮点，要么用 `YesNo` 框的 6 / 7。
- 托盘菜单每次重建（`A_TrayMenu.Delete()` + `Add`）后菜单项的命令 ID 全变，发 `WM_COMMAND` 前要从**当前**菜单里取。
- 从别的进程选 ListView 的行别用坐标点击（表头高度、DPI 都会算错），用 `LVM_SETITEMSTATE` 写进目标进程。
- PowerShell 的 `$Args` 是自动变量，不能当参数名；输出重定向到文件后是 GBK。
- PowerShell 脚本含中文必须带 UTF-8 BOM，用 `sed -i` 改文件会把 BOM 弄丢。
