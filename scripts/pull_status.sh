#!/usr/bin/env bash
# 把 VM 里 XauOrbEA 的运行状态与每日快照拉到本仓库 data/ 下。
# 用法: ./scripts/pull_status.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p data

./scripts/vmrun.sh '& "C:\Program Files\Python312\python.exe" "C:\ProgramData\mt5setup\ea_status.py"' | tee data/ea_status.txt

./scripts/vmrun.sh 'Get-Content "C:\ProgramData\mt5setup\forward_test.csv" -Raw' > data/forward_test.csv || true

echo
echo "已保存: data/ea_status.txt  data/forward_test.csv"
