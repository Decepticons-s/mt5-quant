# 编译 MT5 终端数据目录里的 EA（默认编译 MQL5\Experts 下全部 .mq5）。
# 用法: powershell -ExecutionPolicy Bypass -File build.ps1 [-TerminalData <数据目录>] [-File <单个 .mq5 路径>]
param(
    [string]$TerminalData,
    [string]$File,
    [switch]$All   # 默认跳过 MT5 自带示例(MQL5\Experts 下的 Examples/Advisors/Free Robots)
)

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

$me = Get-ChildItem "C:\Program Files\MetaTrader*", "C:\Program Files (x86)\MetaTrader*" -Filter MetaEditor64.exe -Recurse -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $me) { throw "找不到 MetaEditor64.exe" }
$mql = Join-Path $TerminalData "MQL5"

$sources = if ($File) {
    @(Get-Item $File)
} else {
    @(Get-ChildItem "$mql\Experts" -Recurse -Filter *.mq5 -ErrorAction SilentlyContinue |
        Where-Object { $All -or ($_.FullName -notmatch "\\Examples\\" -and $_.FullName -notmatch "\\Advisors\\" -and $_.FullName -notmatch "\\Free Robots\\") })
}
if ($sources.Count -eq 0) { throw "没有找到要编译的 .mq5" }

$failed = 0
foreach ($src in $sources) {
    $log = [System.IO.Path]::ChangeExtension($src.FullName, ".compile.log")
    Remove-Item $log -ErrorAction SilentlyContinue
    Start-Process -FilePath $me.FullName `
        -ArgumentList "/compile:`"$($src.FullName)`"", "/log:`"$log`"", "/inc:`"$mql`"" `
        -Wait | Out-Null
    Start-Sleep -Milliseconds 500
    $result = (Get-Content $log -Encoding Unicode -ErrorAction SilentlyContinue |
        Select-String "Result:" | Select-Object -Last 1)
    if (-not $result) {
        "SKIP: $($src.Name) 无编译日志"
    } elseif ($result.Line -match "[1-9][0-9]* error") {
        $failed++
        "FAIL: $($src.Name) -> $($result.Line)"
        Get-Content $log -Encoding Unicode | Select-String "error " | Select-Object -First 5 | ForEach-Object { "      " + $_.Line }
    } else {
        "OK  : $($src.Name) -> $($result.Line)"
    }
}

if ($failed -gt 0) { throw "$failed 个文件编译失败" }
