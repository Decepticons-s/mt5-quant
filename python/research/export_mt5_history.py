#!/usr/bin/env python3
"""从 MT5 终端导出历史行情到 CSV。

MetaTrader5 官方库只支持 Windows，通常在 Parallels 的 Windows 虚拟机里
连着本机 MT5 终端运行本脚本，输出写到共享目录下的 data/。
注意：CSV 的 time 列是终端显示的服务器时间（非 UTC）。

示例:
  python export_mt5_history.py --symbol XAUUSDm --timeframe M5 --bars 100000
  python export_mt5_history.py --symbol EURUSDm --timeframe M1 --start 2025-01-01 --end 2026-01-01
  python export_mt5_history.py --symbol EURUSDm --ticks --start 2026-01-01
"""

import argparse
import sys
from datetime import datetime, timedelta
from pathlib import Path

try:
    import pandas as pd
    import MetaTrader5 as mt5
except ImportError as exc:
    sys.exit(f"依赖缺失: {exc}（需在 Windows 上: pip install MetaTrader5 pandas）")

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_OUT = REPO_ROOT / "data"
DEFAULT_TERMINAL = r"C:\Program Files\MetaTrader 5 EXNESS\terminal64.exe"
TIMEFRAMES = ["M1", "M5", "M15", "M30", "H1", "H4", "D1", "W1", "MN1"]


def parse_date(text: str) -> datetime:
    return datetime.strptime(text, "%Y-%m-%d")


def init_mt5(terminal_path: str) -> None:
    # 显式指定终端路径：从 SYSTEM/服务会话运行时默认搜索会找不到终端
    if not mt5.initialize(terminal_path):
        sys.exit(f"MT5 初始化失败: {mt5.last_error()}（确认终端已运行并登录，路径: {terminal_path}）")


def export_rates(args, out_dir: Path) -> None:
    tf = getattr(mt5, f"TIMEFRAME_{args.timeframe}")
    if args.max_bars:
        rates = mt5.copy_rates_from_pos(args.symbol, tf, 0, args.max_bars)
    elif args.start:
        end = parse_date(args.end) if args.end else datetime.now() + timedelta(days=1)
        rates = mt5.copy_rates_range(args.symbol, tf, parse_date(args.start), end)
    else:
        rates = mt5.copy_rates_from_pos(args.symbol, tf, 0, args.bars)

    if rates is None or len(rates) == 0:
        sys.exit(f"未取到 K 线: {mt5.last_error()}\n"
                 "终端历史不足时，先在 MT5 图表上往左翻页加载历史再重试")

    if args.min_bars and len(rates) < args.min_bars:
        print(f"警告: 只取到 {len(rates)} 根，少于 --min-bars {args.min_bars}")

    df = pd.DataFrame(rates)
    df["time"] = pd.to_datetime(df["time"], unit="s")
    path = out_dir / (args.name or f"{args.symbol}_{args.timeframe}.csv")
    df.to_csv(path, index=False)
    print(f"{len(df)} 根 K 线 -> {path}")


def export_ticks(args, out_dir: Path) -> None:
    start = parse_date(args.start)
    end = parse_date(args.end) if args.end else datetime.now() + timedelta(days=1)
    ticks = mt5.copy_ticks_range(args.symbol, start, end, mt5.COPY_TICKS_ALL)
    if ticks is None or len(ticks) == 0:
        sys.exit(f"未取到 tick: {mt5.last_error()}")

    df = pd.DataFrame(ticks)
    df["time"] = pd.to_datetime(df["time"], unit="s")
    path = out_dir / f"{args.symbol}_ticks.csv"
    df.to_csv(path, index=False)
    print(f"{len(df)} 条 tick -> {path}")


def main() -> None:
    ap = argparse.ArgumentParser(description="导出 MT5 历史数据为 CSV")
    ap.add_argument("--symbol", required=True, help="MT5 里的品种名，注意后缀，如 EURUSDm/XAUUSDm")
    ap.add_argument("--timeframe", default="M5", choices=TIMEFRAMES)
    ap.add_argument("--bars", type=int, default=50000, help="不指定 --start 时取最近 N 根")
    ap.add_argument("--start", default=None, help="YYYY-MM-DD")
    ap.add_argument("--end", default=None, help="YYYY-MM-DD（默认到现在）")
    ap.add_argument("--ticks", action="store_true", help="导出 tick，需配合 --start")
    ap.add_argument("--min-bars", type=int, default=0, help="低于该数量时告警")
    ap.add_argument("--out", default=str(DEFAULT_OUT), help="输出目录")
    ap.add_argument("--terminal", default=DEFAULT_TERMINAL, help="terminal64.exe 路径")
    ap.add_argument("--max-bars", type=int, default=0, help=">0 时按最大可用历史根数导出")
    ap.add_argument("--name", default="", help="输出文件名（默认 品种_周期.csv）")
    args = ap.parse_args()

    if args.ticks and not args.start:
        sys.exit("--ticks 需要配合 --start 指定起始日期")

    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)

    init_mt5(args.terminal)
    try:
        if args.ticks:
            export_ticks(args, out_dir)
        else:
            export_rates(args, out_dir)
    finally:
        mt5.shutdown()


if __name__ == "__main__":
    main()
