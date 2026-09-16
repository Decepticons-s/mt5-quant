# 在 Parallels 的 Windows 虚拟机里运行。
# push: 把仓库源码同步到 MT5 终端（Mac 改完代码后执行，再去 MetaEditor 按 F7 编译）
# pull: 把编译好的 .ex5 和参数 .set 拉回仓库（准备部署到 VPS 时执行）
#
# 用法:
#   powershell -ExecutionPolicy Bypass -File scripts\sync.ps1 -Direction push
#   powershell -ExecutionPolicy Bypass -File scripts\sync.ps1 -Direction pull
# 默认从共享 \\Mac\mt5proj 读取仓库（由 Mac 侧 prlctl --shf-host-add 建立）

param(
    [ValidateSet("push", "pull")][string]$Direction = "push",
    [string]$Repo,
    [string]$TerminalData
)

$ErrorActionPreference = "Stop"

if (-not $Repo) {
    $shared = "\\Mac\mt5proj"
    if (Test-Path $shared) {
        $Repo = $shared
    } else {
        $Repo = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
    }
}
if (-not (Test-Path $Repo)) { throw "仓库路径不存在: $Repo" }

if (-not $TerminalData) {
    # 以当前用户和所有本机用户的 AppData 为范围查找终端数据目录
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
$mq = Join-Path $TerminalData "MQL5"
Write-Host "终端目录: $TerminalData"

if ($Direction -eq "push") {
    foreach ($sub in @("Experts", "Include", "Scripts")) {
        $src = Join-Path $Repo "mql5\$sub"
        if (-not (Test-Path $src)) { continue }
        robocopy $src (Join-Path $mq $sub) /E /NFL /NDL /NJH /NJS /NP | Out-Null
        Write-Host ("  push  mql5\{0}" -f $sub)
    }
    Write-Host "完成。打开 MetaEditor 按 F7 编译，终端里刷新导航器。" -ForegroundColor Green
}
else {
    $dstExperts = Join-Path $Repo "build\Experts"
    $dstSets    = Join-Path $Repo "config\sets"
    New-Item -ItemType Directory -Force -Path $dstExperts, $dstSets | Out-Null

    $ex5Src = Join-Path $mq "Experts"
    if (Test-Path $ex5Src) {
        robocopy $ex5Src $dstExperts *.ex5 /S /NFL /NDL /NJH /NJS /NP | Out-Null
        Write-Host "  pull  *.ex5 -> build\Experts"
    }
    $setSrc = Join-Path $mq "Presets"
    if (Test-Path $setSrc) {
        robocopy $setSrc $dstSets /E /NFL /NDL /NJH /NJS /NP | Out-Null
        Write-Host "  pull  Presets -> config\sets"
    }
    Write-Host "完成。build\Experts 里的 .ex5 即可部署到 VPS。" -ForegroundColor Green
}
