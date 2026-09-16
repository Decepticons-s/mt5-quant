#!/usr/bin/env python3
"""探测终端各品种 H1 历史深度（能取到多少根、最早时间）。"""

import sys
from datetime import datetime

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

try:
    import MetaTrader5 as mt5
except ImportError:
    sys.exit("需要 Windows + MetaTrader5")

TERMINAL = r"C:\Program Files\MetaTrader 5 EXNESS\terminal64.exe"

if not mt5.initialize(TERMINAL):
    sys.exit(f"initialize 失败: {mt5.last_error()}")

try:
    for sym in ("XAUUSD", "EURUSD", "GBPUSD", "USDJPY", "US500", "USOIL", "BTCUSD"):
        if not mt5.symbol_select(sym, True):
            print(f"{sym:<8} 无此品种")
            continue
        rates = mt5.copy_rates_from_pos(sym, mt5.TIMEFRAME_H1, 0, 50000)
        if rates is None or len(rates) == 0:
            print(f"{sym:<8} 无数据 {mt5.last_error()}")
            continue
        first = datetime.fromtimestamp(int(rates[0]["time"]))
        last = datetime.fromtimestamp(int(rates[-1]["time"]))
        # 再问问更早的区间是否可取
        older = mt5.copy_rates_range(sym, mt5.TIMEFRAME_H1, datetime(2015, 1, 1), datetime(2016, 1, 1))
        older_info = "无" if older is None or len(older) == 0 else f"{len(older)} 根(2015)"
        print(f"{sym:<8} {len(rates):>7} 根  {first} ~ {last}  2015年数据:{older_info}")
finally:
    mt5.shutdown()
