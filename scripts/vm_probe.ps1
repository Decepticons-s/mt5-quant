# 在 Windows 虚拟机里运行，检查 MT5 开发/测试环境就绪情况
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "SilentlyContinue"

$os = Get-CimInstance Win32_OperatingSystem
"OS          : {0} build {1}" -f $os.Caption, $os.BuildNumber
"User        : {0}" -f $env:USERNAME
"PSVersion   : {0}" -f $PSVersionTable.PSVersion

$mt5dirs = @()
$pfs = @("${env:ProgramFiles}\MetaTrader 5", "${env:ProgramFiles(x86)}\MetaTrader 5")
foreach ($p in $pfs) {
    if (Test-Path (Join-Path $p "terminal64.exe")) { $mt5dirs += $p }
}
"MT5_install : {0}" -f (($mt5dirs | ForEach-Object { $_ }) -join "; ")

$mq = Join-Path $env:APPDATA "MetaQuotes\Terminal"
if (Test-Path $mq) {
    $terms = @(Get-ChildItem $mq -Directory)
    "MT5_terminals: {0}" -f $terms.Count
    $terms | ForEach-Object { "              {0}" -f $_.Name }
    $hasExperts = @($terms | Where-Object { Test-Path (Join-Path $_.FullName "MQL5\Experts") })
    "MT5_data_ok  : {0}" -f ($hasExperts.Count -gt 0)
} else {
    "MT5_terminals: 0 (未安装)"
}

$py = Get-Command python -ErrorAction SilentlyContinue
"Python      : {0}" -f $(if ($py) { "$($py.Source) $(& python --version 2>&1)" } else { "未安装" })
$pipPkgs = & python -m pip list 2>$null | Select-String -Pattern "MetaTrader5|pandas|numpy"
"py_packages : {0}" -f (($pipPkgs | ForEach-Object { $_.ToString().Trim() }) -join "; ")

$d = Get-PSDrive C
"Disk_free_GB: {0}" -f [math]::Round($d.Free / 1GB, 1)
"Share_ok    : {0}" -f (Test-Path "\\Mac\mt5proj")
