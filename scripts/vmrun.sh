#!/usr/bin/env bash
# 在 Parallels 的 Windows 虚拟机里执行 PowerShell 代码。
# 通过 -EncodedCommand 传递（规避 prlctl 对中文路径/引号的转义问题），
# 并把错误流合并为纯文本、按 UTF-8 输出。
#
# 用法:
#   ./scripts/vmrun.sh scripts/vm_probe.ps1        # 执行仓库里的脚本（自动映射到共享目录 UNC 路径）
#   ./scripts/vmrun.sh 'Get-Date; $env:USERNAME'   # 直接执行一段代码
#   VM="Windows 11" ./scripts/vmrun.sh ...          # 指定虚拟机名
set -euo pipefail

VM="${VM:-Windows 11}"

if [[ $# -eq 0 ]]; then
    echo "用法: $0 <本地脚本路径 | PowerShell 代码>" >&2
    exit 1
fi

if [[ -f "$1" ]]; then
    script="$1"
    shift
    abs="$(cd "$(dirname "$script")" && pwd)/$(basename "$script")"
    repo_root="$(cd "$(dirname "$0")/.." && pwd)"
    if [[ "$abs" == "$repo_root"/* ]]; then
        # 仓库已通过 prlctl 共享为 \\Mac\mt5proj
        rel="${abs#"$repo_root"/}"
        unc="\\\\Mac\\mt5proj\\$(printf '%s' "$rel" | tr '/' '\\')"
    else
        unc="\\\\Mac\\Home$(printf '%s' "${abs#/Users/$USER}" | tr '/' '\\')"
    fi
    payload="& '$unc' $*"
else
    payload="$*"
fi

wrapped="[Console]::OutputEncoding=[Text.Encoding]::UTF8; \$ProgressPreference='SilentlyContinue'; (& { $payload }) 2>&1 | Out-String -Stream"

b64="$(python3 -c 'import base64,sys; print(base64.b64encode(sys.argv[1].encode("utf-16-le")).decode())' "$wrapped")"

prlctl exec "$VM" powershell.exe -NoProfile -ExecutionPolicy Bypass -EncodedCommand "$b64" | sed '/^#< CLIXML/,$d'
