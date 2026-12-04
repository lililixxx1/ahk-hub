# 导出自启项：注册表值（含类型）+ .lnk 原文件（不做文本描述，直接拷贝）
# 唯一时间戳目录，永不覆盖
$ErrorActionPreference = 'Stop'
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'
$dir = "C:\Users\Administrator\Desktop\ccc\ccc\ahk-hub\backup\autostart-$ts"
New-Item -ItemType Directory -Path $dir -Force | Out-Null

$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$targets = @('WebMonitor', 'DshWebTray', 'AhkHub')

foreach ($name in $targets) {
    $val = $null
    try { $val = (Get-ItemProperty -Path $runKey -Name $name -ErrorAction Stop).$name } catch { }
    if ($null -ne $val) {
        # 取值类型
        $kind = 'REG_SZ'
        try {
            $k = Get-Item -Path $runKey
            $kind = $k.GetValueKind($name).ToString()
        } catch { }

        $obj = [PSCustomObject]@{
            Name  = $name
            Kind  = $kind
            Value = $val
        }
        $obj | ConvertTo-Json -Depth 3 | Set-Content -Path (Join-Path $dir "run-$name.json") -Encoding UTF8
        Write-Output "exported run:$name ($kind) = $val"
    } else {
        Write-Output "run:$name 不存在（跳过）"
    }
}

$startup = [Environment]::GetFolderPath('Startup')
foreach ($lnkName in @('BossKey.lnk')) {
    $lnk = Join-Path $startup $lnkName
    if (Test-Path $lnk) {
        Copy-Item -Path $lnk -Destination (Join-Path $dir "startup-$lnkName") -Force
        Write-Output "exported startup:$lnkName -> $dir"
    } else {
        Write-Output "startup:$lnkName 不存在（跳过）"
    }
}

Write-Output "`n--- 目录内容 ---"
Get-ChildItem $dir | ForEach-Object { Write-Output ("  " + $_.Name + "  " + $_.Length + " bytes") }
Write-Output "`nBACKUP_DIR=$dir"
