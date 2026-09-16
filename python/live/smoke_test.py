#!/usr/bin/env python3
"""MT5 连通性与下单冒烟测试（在 Windows 侧、连着已登录的终端运行）。

示例:
  python smoke_test.py --symbol XAUUSD --action none      # 只读：账户/品种/行情
  python smoke_test.py --symbol XAUUSD --action buy       # 市价买入并带止损止盈
  python smoke_test.py --symbol XAUUSD --close            # 平掉该品种全部持仓
"""

import argparse
import sys
from datetime import datetime

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

try:
    import MetaTrader5 as mt5
except ImportError as exc:
    sys.exit(f"依赖缺失: {exc}（需在 Windows 上运行）")

TERMINAL_PATH = r"C:\Program Files\MetaTrader 5 EXNESS\terminal64.exe"
RETCODE_OK = {mt5.TRADE_RETCODE_DONE, mt5.TRADE_RETCODE_PLACED}

# filling_mode 位掩码：FOK=1, IOC=2（新版 Python 包移除了 SYMBOL_FILLING_* 常量）
SYMBOL_FILLING_FOK = getattr(mt5, "SYMBOL_FILLING_FOK", 1)
SYMBOL_FILLING_IOC = getattr(mt5, "SYMBOL_FILLING_IOC", 2)


def pick_filling(si):
    if si.filling_mode & SYMBOL_FILLING_IOC:
        return mt5.ORDER_FILLING_IOC
    if si.filling_mode & SYMBOL_FILLING_FOK:
        return mt5.ORDER_FILLING_FOK
    return mt5.ORDER_FILLING_RETURN


def resolve_symbol(requested):
    names = {s.name: s for s in (mt5.symbols_get() or [])}
    for cand in [requested] + [requested + s for s in ("m", "c", "z", "r", ".r", "_r")]:
        if cand in names:
            return cand
    hits = sorted(n for n in names if n.startswith(requested))
    return hits[0] if hits else None


def describe_environment(symbol_requested):
    ti = mt5.terminal_info()
    ai = mt5.account_info()
    if ti is None:
        sys.exit("terminal_info 为空，终端可能未运行")
    print(f"终端   : {ti.name} build={ti.build} 已连接={ti.connected} 允许交易={ti.trade_allowed} data={ti.data_path}")
    if ai is None:
        sys.exit("account_info 为空：终端还没有登录交易账户")
    print(f"账户   : #{ai.login} {ai.server} ({ai.company}) 余额={ai.balance} {ai.currency} 杠杆=1:{ai.leverage} 允许交易={ai.trade_allowed}")

    sym = resolve_symbol(symbol_requested)
    if sym is None:
        sys.exit(f"账户里找不到与 {symbol_requested} 匹配的品种")
    if sym != symbol_requested:
        print(f"品种   : 用 {sym} 匹配 {symbol_requested}")
    mt5.symbol_select(sym, True)
    si = mt5.symbol_info(sym)
    tick = mt5.symbol_info_tick(sym)
    print(f"行情   : {sym} bid={tick.bid} ask={tick.ask} 点差={si.spread}点 digits={si.digits} "
          f"最小手数={si.volume_min} 合约={si.trade_contract_size} 时间={datetime.fromtimestamp(tick.time)}")
    return sym, si, tick


def close_positions(sym, si, deviation, magic, comment):
    tick = mt5.symbol_info_tick(sym)
    positions = mt5.positions_get(symbol=sym) or []
    if not positions:
        print("没有需要平仓的持仓")
        return
    for p in positions:
        is_long = p.type == mt5.POSITION_TYPE_BUY
        req = {
            "action": mt5.TRADE_ACTION_DEAL,
            "symbol": sym,
            "position": p.ticket,
            "volume": p.volume,
            "type": mt5.ORDER_TYPE_SELL if is_long else mt5.ORDER_TYPE_BUY,
            "price": tick.bid if is_long else tick.ask,
            "deviation": deviation,
            "magic": magic,
            "comment": comment,
            "type_time": mt5.ORDER_TIME_GTC,
            "type_filling": pick_filling(si),
        }
        r = mt5.order_send(req)
        print(f"平仓 #{p.ticket} {p.volume}手 方向={'多' if is_long else '空'} -> retcode={r.retcode} {r.comment}")


ENTRY_NAMES = {0: "建仓", 1: "平仓", 2: "反向建仓", 3: "被平仓"}
REASON_NAMES = {0: "客户端", 1: "移动端", 2: "网页", 3: "EA", 4: "止损", 5: "止盈", 6: "强平", 7: "隔夜利息滚存", 8: "同步", 9: "移动端", 10: "网页", 11: "移动端", 12: "网页"}


def print_history(sym):
    from datetime import timedelta
    end = datetime.now() + timedelta(minutes=5)
    deals = [d for d in (mt5.history_deals_get(end - timedelta(days=1), end) or []) if d.symbol == sym]
    print(f"成交记录: 近24小时 {len(deals)} 条")
    for d in deals:
        print(f"  #{d.ticket} {datetime.fromtimestamp(d.time)} "
              f"{'BUY' if d.type == mt5.DEAL_TYPE_BUY else 'SELL'} {d.volume}手 "
              f"{ENTRY_NAMES.get(d.entry, d.entry)} 原因={REASON_NAMES.get(d.reason, d.reason)} "
              f"价格={d.price} 盈亏={d.profit} 手续费={d.commission} 库存费={d.swap}")


def open_position(sym, si, args):
    tick = mt5.symbol_info_tick(sym)
    is_buy = args.action == "buy"
    price = tick.ask if is_buy else tick.bid
    sl = tp = 0.0
    if args.sl_points:
        sl = price - args.sl_points * si.point if is_buy else price + args.sl_points * si.point
    if args.tp_points:
        tp = price + args.tp_points * si.point if is_buy else price - args.tp_points * si.point
    req = {
        "action": mt5.TRADE_ACTION_DEAL,
        "symbol": sym,
        "volume": args.volume,
        "type": mt5.ORDER_TYPE_BUY if is_buy else mt5.ORDER_TYPE_SELL,
        "price": price,
        "sl": round(sl, si.digits),
        "tp": round(tp, si.digits),
        "deviation": args.deviation,
        "magic": args.magic,
        "comment": "smoke-open",
        "type_time": mt5.ORDER_TIME_GTC,
        "type_filling": pick_filling(si),
    }
    print(f"下单   : {args.action.upper()} {args.volume}手 @{price} sl={req['sl']} tp={req['tp']}")
    r = mt5.order_send(req)
    print(f"结果   : retcode={r.retcode} {r.comment} 成交={r.price} 订单={r.order} 成交号={r.deal}")
    if r.retcode not in RETCODE_OK:
        if r.retcode == mt5.TRADE_RETCODE_CLIENT_DISABLES_AT:
            print("提示   : 终端禁用了算法交易，需要点开 MT5 工具栏的【算法交易】按钮")
        return None
    return r


def main():
    ap = argparse.ArgumentParser(description="MT5 冒烟测试")
    ap.add_argument("--symbol", default="XAUUSD")
    ap.add_argument("--action", choices=["none", "buy", "sell"], default="none")
    ap.add_argument("--volume", type=float, default=0.01)
    ap.add_argument("--sl-points", type=int, default=500)
    ap.add_argument("--tp-points", type=int, default=1000)
    ap.add_argument("--deviation", type=int, default=50)
    ap.add_argument("--magic", type=int, default=20260917)
    ap.add_argument("--close", action="store_true", help="平掉该品种全部持仓后退出")
    ap.add_argument("--history", action="store_true", help="打印近24小时成交记录")
    args = ap.parse_args()

    if not mt5.initialize(TERMINAL_PATH):
        sys.exit(f"initialize 失败: {mt5.last_error()}（终端未运行或不可访问）")
    try:
        sym, si, _ = describe_environment(args.symbol)
        if args.history:
            print_history(sym)
        if args.close:
            close_positions(sym, si, args.deviation, args.magic, "smoke-close")
        elif args.action != "none":
            open_position(sym, si, args)
        positions = mt5.positions_get(symbol=sym) or []
        print(f"持仓   : {len(positions)} 笔")
        for p in positions:
            print(f"        #{p.ticket} {'多' if p.type == mt5.POSITION_TYPE_BUY else '空'} {p.volume}手 "
                  f"开仓价={p.price_open} 现价={p.price_current} 盈亏={p.profit} sl={p.sl} tp={p.tp}")
    finally:
        mt5.shutdown()


if __name__ == "__main__":
    main()
