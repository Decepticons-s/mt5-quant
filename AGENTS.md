# AGENTS.md

## Git 协作约定

- 每次修改代码后都要提交 git，便于协作与回溯。
- 一个逻辑改动一个提交，不要把无关改动混在一起。
- 提交信息用中文，采用 `type(scope): 概要` 格式，常用 type：
  `feat` / `fix` / `refactor` / `chore` / `docs` / `test`。
- 提交前先看 `git status` 和 `git diff`，只暂存本次改动涉及的文件。
- 提交身份使用仓库本地配置（`user.name` / `user.email`），不要改全局配置。

## 项目结构

- `mql5/Experts/` — EA 源码（`XauOrbEA.mq5` 为实盘策略，`StrategyEA.mq5` 为模板）
- `mql5/Include/` — 共享库（`Utils/Timing.mqh`、`Utils/SymbolTools.mqh`、`Risk/RiskManager.mqh`）
- `python/research/orb_backtest.py` — 本机秒级回测，参数扫描
- `lean/XauOrbDemo/` — LEAN 复核实现
- `scripts/` — Windows 虚拟机同步/编译/状态拉取脚本

## 编译与验证

MQL5 无法在 macOS 编译，必须在 Parallels 的 Windows 11 虚拟机里验证：

```bash
# 1. 同步源码到 MT5 终端数据目录
./scripts/vmrun.sh scripts/sync.ps1 -Direction push \
  -TerminalData "C:\Users\soran\AppData\Roaming\MetaQuotes\Terminal\53785E099C927DB68A545C249CDBCE06"

# 2. 编译单个 EA，确认 "Result: 0 errors"
./scripts/vmrun.sh scripts/build.ps1 \
  -TerminalData "C:\Users\soran\AppData\Roaming\MetaQuotes\Terminal\53785E099C927DB68A545C249CDBCE06" \
  -File "C:\\Users\\soran\\AppData\\Roaming\\MetaQuotes\\Terminal\\53785E099C927DB68A545C249CDBCE06\\MQL5\\Experts\\XauOrbEA.mq5"

# 3. 拉取实盘状态
./scripts/pull_status.sh
```

Python 改动的最低验证：

```bash
python3 -m py_compile python/research/orb_backtest.py
python3 python/research/orb_backtest.py --single --composition 3 --exit-hour 22 --long-only
```

## 三套实现要保持一致

`XauOrbEA.mq5`（实盘）、`orb_backtest.py`（研究）、`lean/XauOrbDemo/main.py`（复核）
共用同一执行模型：收盘价触发、盘中止损 entry∓区间宽度、每日最多一笔、日内离场。
改动其中一套的执行口径时，必须同步另外两套，否则结论不可比。
