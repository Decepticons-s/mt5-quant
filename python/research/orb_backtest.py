#!/usr/bin/env python3
"""XAUUSD 开盘区间突破（ORB）研究回测器。

与 lean/XauOrbDemo 使用同一执行模型（收盘价触发、买卖价差点差、盘中止损、
每日最多一笔），用于在本机秒级做参数扫描；最终结论必须回到 LEAN 复核。

止损：入场后在 entry ± 区间宽度处挂保护性止损，盘中触及即成交（与实盘 EA 一致）。
若要用旧的“收盘跌破区间才离场”口径，加 --no-intrabar-stop。

用法:
  python orb_backtest.py --scan base        # 基线网格
  python orb_backtest.py --scan filter      # 加趋势/波动率过滤
  python orb_backtest.py --single --composition 3 --exit-hour 21 --trend-ema 50
"""

from __future__ import annotations

import argparse
import csv
import math
import statistics
from collections import defaultdict
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path

DATA_FILE = Path(__file__).resolve().parents[2] / "lean" / "data" / "mt5" / "XAUUSD_H1.csv"


@dataclass
class Config:
    composition: int = 3        # 区间定型所需最少K线数
    exit_hour: int = 21         # K线起始小时 >= 该值触发日内离场（LEAN 侧等价 end.hour>=22）
    friday_exit_hour: int = 19
    half_spread: float = 0.045
    risk_pct: float = 0.005     # 每笔风险占净值比例（止损=区间宽度）
    max_oz: int = 100
    max_notional_x: float = 50  # 名义价值上限 = 净值 × 该倍数
    trend_ema_days: int = 0     # >0: 只在该日线 EMA 方向做突破
    min_range_atr: float = 0.0  # >0: 区间宽度 < 该倍数×日ATR14 时跳过
    max_range_atr: float = 0.0  # >0: 区间宽度 > 该倍数×日ATR14 时跳过
    long_only: bool = False     # 只做向上突破
    range_start_hour: int = -1  # >=0 时用 [start, end) 时段内的K线定义区间
    range_end_hour: int = -1
    dd_stop_pct: float = 0.0    # >0: 回撤超过该比例后停手
    dd_cooldown_days: int = 20  # 熔断后暂停的交易日数
    stop_at_range: bool = True  # 盘中触及 entry±区间宽度即止损(与实盘一致)
    slippage: float = 0.0       # 每边额外滑点(价格单位)，实盘设 InpSlippagePts 上限
    start_cash: float = 10000.0


@dataclass
class Bar:
    dt: datetime
    o: float
    h: float
    l: float
    c: float


def load_bars(path=DATA_FILE):
    days = defaultdict(list)
    with open(path) as f:
        for row in csv.DictReader(f):
            dt = datetime.strptime(row["time"], "%Y-%m-%d %H:%M:%S")
            days[dt.date()].append(Bar(dt, float(row["open"]), float(row["high"]),
                                       float(row["low"]), float(row["close"])))
    return [days[d] for d in sorted(days)]


def daily_ema_and_atr(days, ema_days, atr_len=14):
    """按自然日聚合：收盘序列的 EMA 与 ATR14（用于过滤），返回 {date: (ema, atr)}"""
    closes, trs, out = [], [], {}
    prev_close = None
    ema = None
    k = 2.0 / (ema_days + 1) if ema_days > 0 else 0.0
    for bars in days:
        d = bars[0].dt.date()
        high = max(b.h for b in bars)
        low = min(b.l for b in bars)
        close = bars[-1].c
        if prev_close is not None:
            trs.append(max(high - low, abs(high - prev_close), abs(prev_close - low)))
        if ema_days > 0:
            ema = close if ema is None else close * k + ema * (1 - k)
        atr = statistics.fmean(trs[-atr_len:]) if len(trs) >= atr_len else None
        out[d] = (ema, atr)
        closes.append(close)
        prev_close = close
    return out


def run(days, filters, cfg: Config):
    cash = cfg.start_cash
    peak = cash
    paused = False
    cooldown = 0
    daily_equity = []
    trades = []
    position = None  # (side, entry_price, oz)

    for bars in days:
        day = bars[0].dt.date()
        ema, atr = filters.get(day, (None, None))

        if cfg.dd_stop_pct > 0:
            if paused:
                cooldown -= 1
                if cooldown <= 0:
                    paused = False
                    peak = cash          # 熔断结束后重置峰值，避免立刻二次触发
            elif cash <= peak * (1 - cfg.dd_stop_pct):
                paused = True
                cooldown = cfg.dd_cooldown_days

        # 区间定义：默认用当日首根K线 + composition 根内更新；给定时段时用该时段的高低点
        session_mode = cfg.range_start_hour >= 0 and cfg.range_end_hour > cfg.range_start_hour
        if session_mode:
            window = [b for b in bars if cfg.range_start_hour <= b.dt.hour < cfg.range_end_hour]
            if len(window) < 2:
                continue
            hi = max(b.h for b in window)
            lo = min(b.l for b in window)
            ready = False
        else:
            hi = bars[0].h
            lo = bars[0].l
            ready = False
            count = 1
        traded = False

        for b in bars[1:]:
            if not ready:
                if session_mode:
                    if b.dt.hour >= cfg.range_end_hour:
                        ready = True
                    else:
                        continue
                else:
                    count += 1
                    hi = max(hi, b.h)
                    lo = min(lo, b.l)
                    if count >= cfg.composition:
                        ready = True
                    continue

            if position is not None:
                side, entry, oz, entry_time, sl_price = position
                reason = None
                if cfg.stop_at_range and ((side > 0 and b.l <= sl_price) or (side < 0 and b.h >= sl_price)):
                    reason = "stop"
                elif (side > 0 and b.c < lo) or (side < 0 and b.c > hi):
                    reason = "reverse"
                elif b.dt.hour >= cfg.exit_hour:
                    reason = "eod"
                elif b.dt.weekday() == 4 and b.dt.hour >= cfg.friday_exit_hour:
                    reason = "friday"
                if reason:
                    if reason == "stop":
                        exit_price = sl_price
                    else:
                        exit_price = b.c - cfg.half_spread if side > 0 else b.c + cfg.half_spread
                    exit_price -= side * cfg.slippage
                    pnl = (exit_price - entry) * oz if side > 0 else (entry - exit_price) * oz
                    cash += pnl
                    trades.append({"day": day, "side": side, "pnl": pnl, "reason": reason,
                                   "oz": oz, "entry": entry, "exit": exit_price,
                                   "entry_time": entry_time, "exit_time": b.dt})
                    position = None
                    break
                continue

            if traded or paused:
                continue

            width = hi - lo
            if width <= 0:
                continue
            if cfg.min_range_atr > 0 and atr and width < cfg.min_range_atr * atr:
                continue
            if cfg.max_range_atr > 0 and atr and width > cfg.max_range_atr * atr:
                continue

            side = 0
            if b.c > hi:
                side = 1
            elif b.c < lo:
                side = -1
            if side == 0:
                continue
            if side < 0 and cfg.long_only:
                continue

            if cfg.trend_ema_days > 0 and ema is not None:
                if side > 0 and b.c < ema:
                    continue
                if side < 0 and b.c > ema:
                    continue

            oz = int(cash * cfg.risk_pct / width)
            oz = max(1, min(oz, cfg.max_oz, int(cash * cfg.max_notional_x / b.c)))
            if oz <= 0:
                continue

            entry = b.c + cfg.half_spread if side > 0 else b.c - cfg.half_spread
            entry += side * cfg.slippage
            sl_price = entry - side * width
            position = (side, entry, oz, b.dt, sl_price)
            traded = True

        if position is not None:
            b = bars[-1]
            side, entry, oz, entry_time, sl_price = position
            exit_price = b.c - cfg.half_spread if side > 0 else b.c + cfg.half_spread
            exit_price -= side * cfg.slippage
            pnl = (exit_price - entry) * oz if side > 0 else (entry - exit_price) * oz
            cash += pnl
            trades.append({"day": day, "side": side, "pnl": pnl, "reason": "carry",
                           "oz": oz, "entry": entry, "exit": exit_price,
                           "entry_time": entry_time, "exit_time": b.dt})
            position = None

        peak = max(peak, cash)
        daily_equity.append((day, cash))

    return metrics(cfg, daily_equity, trades)


def metrics(cfg, daily_equity, trades):
    equities = [e for _, e in daily_equity]
    final = equities[-1]
    total_ret = final / cfg.start_cash - 1
    years = (daily_equity[-1][0] - daily_equity[0][0]).days / 365.25
    cagr = (final / cfg.start_cash) ** (1 / years) - 1 if years > 0 and final > 0 else -1

    peak = cfg.start_cash
    max_dd = 0.0
    rets = []
    prev = cfg.start_cash
    for e in equities:
        peak = max(peak, e)
        max_dd = max(max_dd, 1 - e / peak)
        rets.append(e / prev - 1 if prev > 0 else 0)
        prev = e
    sharpe = (statistics.fmean(rets) / statistics.pstdev(rets) * math.sqrt(252)) if len(rets) > 2 and statistics.pstdev(rets) > 0 else 0

    wins = [t["pnl"] for t in trades if t["pnl"] > 0]
    losses = [t["pnl"] for t in trades if t["pnl"] <= 0]
    gp, gl = sum(wins), -sum(losses)
    return {
        "ret": total_ret, "cagr": cagr, "maxdd": max_dd, "sharpe": sharpe,
        "trades": len(trades), "win_rate": len(wins) / len(trades) if trades else 0,
        "pl_ratio": (statistics.fmean(wins) / abs(statistics.fmean(losses))) if wins and losses else 0,
        "profit_factor": gp / gl if gl > 0 else float("inf"),
        "calmar": cagr / max_dd if max_dd > 0 else float("inf"),
        "final": final, "daily_equity": daily_equity, "trade_list": trades,
    }


def fmt(m, name=""):
    return (f"{name:<28} 收益 {m['ret']*100:>7.1f}%  年化 {m['cagr']*100:>5.1f}%  "
            f"回撤 {m['maxdd']*100:>5.1f}%  Sharpe {m['sharpe']:>4.2f}  Calmar {m['calmar']:>4.2f}  "
            f"笔数 {m['trades']:>4}  胜率 {m['win_rate']*100:>4.1f}%  盈亏比 {m['pl_ratio']:.2f}")


def sub_metrics(cfg, m, start, end):
    """按日期切片重算指标（用于样本内外对比）"""
    eq = [(d, e) for d, e in m["daily_equity"] if start <= d <= end]
    if len(eq) < 2:
        return None
    base = eq[0][1]
    c = replace(cfg, start_cash=base)
    trades = [t for t in m["trade_list"] if start <= t["day"] <= end]
    return metrics(c, eq, trades)


def scan(name, days, filters, grid):
    results = []
    for cfg in grid:
        m = run(days, filters, cfg)
        results.append((cfg, m))
    results.sort(key=lambda x: x[1]["calmar"], reverse=True)
    print(f"\n===== 扫描 [{name}] 共 {len(results)} 组，按 Calmar 排序 Top 12 =====")
    for cfg, m in results[:12]:
        tag = f"comp={cfg.composition} exit={cfg.exit_hour} ema={cfg.trend_ema_days} " \
              f"ra={cfg.min_range_atr}/{cfg.max_range_atr} dd={cfg.dd_stop_pct}"
        print(" " + fmt(m, tag))
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--scan", choices=["base", "filter", "risk", "long", "session", "robust"])
    ap.add_argument("--data-file", default=str(DATA_FILE))
    ap.add_argument("--single", action="store_true")
    ap.add_argument("--composition", type=int, default=3)
    ap.add_argument("--exit-hour", type=int, default=21)
    ap.add_argument("--trend-ema", type=int, default=0)
    ap.add_argument("--min-range-atr", type=float, default=0.0)
    ap.add_argument("--max-range-atr", type=float, default=0.0)
    ap.add_argument("--dd-stop", type=float, default=0.0)
    ap.add_argument("--slippage", type=float, default=0.0, help="每边额外滑点(价格单位)")
    ap.add_argument("--no-intrabar-stop", action="store_true",
                    help="关闭盘中止损，回到仅按收盘价离场")
    ap.add_argument("--long-only", action="store_true")
    ap.add_argument("--range-hours", type=str, default="", help="如 13-15")
    ap.add_argument("--start", default="", help="样本起始日期 YYYY-MM-DD")
    args = ap.parse_args()

    days = load_bars(Path(args.data_file))
    if args.start:
        start = datetime.strptime(args.start, "%Y-%m-%d").date()
        days = [d for d in days if d[0].dt.date() >= start]
    filters = daily_ema_and_atr(days, ema_days=200, atr_len=14)
    print(f"数据: {len(days)} 个交易日, {days[0][0].dt.date()} ~ {days[-1][0].dt.date()}")

    if args.scan == "base":
        grid = [Config(composition=c, exit_hour=h)
                for c in (2, 3, 4, 5, 6) for h in (19, 20, 21, 22)]
        scan("base", days, filters, grid)
    elif args.scan == "filter":
        grid = []
        for c in (3, 4):
            for ema in (0, 50, 100, 200):
                for ra in ((0.0, 0.0), (0.3, 0.0), (0.0, 2.5), (0.4, 2.0)):
                    grid.append(Config(composition=c, exit_hour=21, trend_ema_days=ema,
                                       min_range_atr=ra[0], max_range_atr=ra[1]))
        scan("filter", days, filters, grid)
    elif args.scan == "risk":
        base = Config(composition=3, exit_hour=22, long_only=True)
        grid = [replace(base, dd_stop_pct=d, dd_cooldown_days=c)
                for d in (0.10, 0.12, 0.15) for c in (10, 20, 40)]
        grid.append(base)
        scan("risk", days, filters, grid)
    elif args.scan == "long":
        grid = [Config(composition=c, exit_hour=21, trend_ema_days=e, long_only=lo)
                for c in (3, 4) for e in (0, 50, 100) for lo in (False, True)]
        scan("long", days, filters, grid)
    elif args.scan == "robust":
        grid = [Config(composition=c, exit_hour=h, long_only=True)
                for c in (2, 3, 4, 5) for h in (19, 20, 21, 22)]
        scan("robust (long_only)", days, filters, grid)
    elif args.scan == "session":
        grid = []
        for (s, e) in ((7, 9), (8, 10), (13, 15)):
            for lo in (False, True):
                grid.append(Config(composition=3, exit_hour=21, long_only=lo,
                                   range_start_hour=s, range_end_hour=e))
        grid += [Config(composition=3, exit_hour=21, long_only=lo) for lo in (False, True)]
        scan("session", days, filters, grid)
    else:
        rs, re_ = -1, -1
        if args.range_hours:
            rs, re_ = (int(x) for x in args.range_hours.split("-"))
        cfg = Config(composition=args.composition, exit_hour=args.exit_hour,
                     trend_ema_days=args.trend_ema, min_range_atr=args.min_range_atr,
                     max_range_atr=args.max_range_atr, dd_stop_pct=args.dd_stop,
                     long_only=args.long_only, range_start_hour=rs, range_end_hour=re_,
                     stop_at_range=not args.no_intrabar_stop, slippage=args.slippage)
        m = run(days, filters, cfg)
        print("\n" + fmt(m, "单次回测"))
        by_year = defaultdict(lambda: [None, None])
        for d, e in m["daily_equity"]:
            if by_year[d.year][0] is None:
                by_year[d.year][0] = e
            by_year[d.year][1] = e
        prev = cfg.start_cash
        print("\n年份   年末净值      年度收益")
        for y in sorted(by_year):
            _, end = by_year[y]
            print(f"{y}   {end:>10,.0f}  {(end/prev-1)*100:>+7.1f}%")
            prev = end
        first = sub_metrics(cfg, m, days[0][0].dt.date(), datetime(2023, 12, 31).date())
        second = sub_metrics(cfg, m, datetime(2024, 1, 1).date(), days[-1][0].dt.date())
        if first:
            print("\n前半段(2020-2023): " + fmt(first))
        if second:
            print("后半段(2024-2026): " + fmt(second))
        reasons = defaultdict(int)
        for t in m["trade_list"]:
            reasons[t["reason"]] += 1
        print("离场分布:", dict(reasons))


if __name__ == "__main__":
    main()
