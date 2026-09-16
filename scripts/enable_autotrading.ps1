# 打开 MT5 终端的"算法交易"开关（等价于工具栏按钮），不需要手动点 GUI。
# 做法：关闭终端 -> 在 common.ini 写入 [Experts] 段 -> 重新启动终端。
# 用法: powershell -ExecutionPolicy Bypass -File enable_autotrading.ps1 [-TerminalData <数据目录>]
param([string]$TerminalData)

$ErrorActionPreference = "Stop"

if (-not $TerminalData) {
    $roots = @(Join-Path $env:APPDATA "MetaQuotes\Terminal")
    $roots += @(Get-ChildItem "C:\Users" -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { Join-Path $_.FullName "AppData\Roaming\MetaQuotes\Terminal" })
    $candidates = @()
    foreach ($root in $roots) {
        if (-not (Test-Path $root)) { continue }
        $candidates += @(Get-ChildItem $root -Directory -ErrorAction SilentlyContinue |
            Where-Object { Test-Path (Join-Path $_.FullName "MQL5") })
    }
    $candidates = @($candidates | Sort-Object LastWriteTime -Descending)
    if ($candidates.Count -eq 0) { throw "未找到 MT5 终端数据目录，请用 -TerminalData 指定" }
    $TerminalData = $candidates[0].FullName
}

$ini = Join-Path $TerminalData "config\common.ini"
if (-not (Test-Path $ini)) { throw "找不到配置文件: $ini" }

Stop-Process -Name terminal64 -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3

$content = Get-Content $ini -Raw
if ($content -notmatch "\[Experts\]") {
    Add-Content -Path $ini -Value "`r`n[Experts]`r`nAllowLiveTrading=1`r`nAllowDllImport=1`r`nEnabled=1`r`nAccount=0"
}

$exe = Get-ChildItem "C:\Program Files*" -Filter terminal64.exe -Recurse -Depth 3 -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $exe) { throw "找不到 terminal64.exe" }

if (Get-ScheduledTask -TaskName "MT5Launch" -ErrorAction SilentlyContinue) {
    Start-ScheduledTask -TaskName "MT5Launch"
} else {
    Start-Process -FilePath $exe.FullName
}
Start-Sleep -Seconds 20

"已重启终端并启用算法交易: $($exe.FullName)"
"数据目录: $TerminalData"
