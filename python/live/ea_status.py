#!/usr/bin/env python3
"""XauOrbEA 前向测试状态报告（在 Windows 侧的 MT5 终端上运行）。

用法:
  python ea_status.py                 # 打印账户/持仓/成交/EA日志
  python ea_status.py --csv out.csv   # 同时追加一行快照（供每日定时任务使用）
"""

import argparse
import csv
import sys
from datetime import datetime, timedelta
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

try:
    import MetaTrader5 as mt5
except ImportError:
    sys.exit("需要 Windows + MetaTrader5")

TERMINAL = r"C:\Program Files\MetaTrader 5 EXNESS\terminal64.exe"
DATA_DIR = Path(r"C:\Users\soran\AppData\Roaming\MetaQuotes\Terminal\53785E099C927DB68A545C249CDBCE06")
MAGIC = 20260917


def log_tail(n=8):
    logs = sorted(DATA_DIR.glob("MQL5/Logs/*.log"), key=lambda p: p.stat().st_mtime)
    if not logs:
        return []
    try:
        text = logs[-1].read_text(encoding="utf-16", errors="replace")
    except Exception:
        text = logs[-1].read_text(errors="replace")
    return [ln for ln in text.splitlines() if ln.strip()][-n:]


def main():
    ap = argparse.ArgumentParser(description="XauOrbEA 状态报告")
    ap.add_argument("--csv", default="", help="追加一行快照到该 CSV")
    args = ap.parse_args()

    if not mt5.initialize(TERMINAL):
        sys.exit(f"initialize 失败: {mt5.last_error()}（终端未运行？）")
    try:
        ai = mt5.account_info()
        positions = [p for p in (mt5.positions_get() or []) if p.magic == MAGIC]
        today = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
        deals = [d for d in (mt5.history_deals_get(today, datetime.now() + timedelta(hours=1)) or [])
                 if d.magic == MAGIC]

        print(f"账户    : #{ai.login} {ai.server}  余额={ai.balance:.2f} 净值={ai.equity:.2f} 浮盈={ai.profit:.2f}")
        print(f"持仓    : {len(positions)} 笔 (magic={MAGIC})")
        for p in positions:
            side = "多" if p.type == mt5.POSITION_TYPE_BUY else "空"
            print(f"          #{p.ticket} {side} {p.volume}手 开仓={p.price_open} "
                  f"现价={p.price_current} 盈亏={p.profit:.2f} sl={p.sl} tp={p.tp}")
        print(f"今日成交: {len(deals)} 笔")
        for d in deals:
            side = "BUY" if d.type == mt5.DEAL_TYPE_BUY else "SELL"
            entry = "建仓" if d.entry == mt5.DEAL_ENTRY_IN else "平仓"
            print(f"          #{d.ticket} {datetime.fromtimestamp(d.time):%H:%M:%S} {side} {d.volume}手 "
                  f"{entry} 价格={d.price} 盈亏={d.profit:.2f} 注释={d.comment}")

        tail = log_tail()
        if tail:
            print("EA 日志 :")
            for line in tail:
                print("          " + " ".join(line.split()))

        if args.csv:
            path = Path(args.csv)
            is_new = not path.exists() or path.stat().st_size == 0
            with open(path, "a", newline="", encoding="utf-8") as fh:
                w = csv.writer(fh)
                if is_new:
                    w.writerow(["snapshot_time", "balance", "equity", "positions", "deals_today", "profit_today"])
                w.writerow([datetime.now().isoformat(timespec="seconds"), f"{ai.balance:.2f}",
                            f"{ai.equity:.2f}", len(positions), len(deals),
                            f"{sum(d.profit for d in deals):.2f}"])
            print(f"快照已追加: {path}")
    finally:
        mt5.shutdown()


if __name__ == "__main__":
    main()
