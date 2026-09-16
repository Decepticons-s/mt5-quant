from AlgorithmImports import *

from mt5_bar import Mt5Bar


class SpreadMarketFillModel(ImmediateFillModel):
    """市价单按半个点差不利成交，模拟黄金的买卖价差成本。"""

    def __init__(self, half_spread):
        super().__init__()
        self.half_spread = half_spread

    def MarketFill(self, asset, order):
        fill = super().MarketFill(asset, order)
        if fill.Status == OrderStatus.FILLED:
            if order.Direction == OrderDirection.BUY:
                fill.FillPrice += self.half_spread
            else:
                fill.FillPrice -= self.half_spread
        return fill


def read_ohlc(bar):
    try:
        return float(bar["open"]), float(bar["high"]), float(bar["low"]), float(bar["close"])
    except Exception:
        value = float(bar.Value)
        return value, value, value, value


class XauOrbAlgorithm(QCAlgorithm):
    """XAUUSD H1 开盘区间突破（研究版）。

    - 当日首根 K 线定义初始区间，随后至少 composition 根 K 线内更新
    - 突破上沿做多（long_only 时可关闭做空）
    - 止损/离场：跌回区间下沿、日内离场时点、周五收盘前
    - 手数：按区间宽度做风险定仓；净值回撤超过阈值后冷却一段时间
    """

    def Initialize(self):
        self.SetStartDate(2017, 1, 1)
        self.SetEndDate(2026, 9, 1)
        self.SetCash(10000)

        data = self.AddData(Mt5Bar, "XAUUSD", Resolution.Hour)
        self.symbol = data.Symbol
        self.SetBenchmark(self.symbol)

        security = self.Securities[self.symbol]
        security.SetLeverage(100)
        security.SetFillModel(SpreadMarketFillModel(0.045))  # 黄金点差约 0.09 美元

        p = self.GetParameter
        self.composition = int(p("composition") or 3)
        self.exit_hour = int(p("exit_hour") or 22)   # K线起始小时 >= 该值离场（与本地回测器一致）
        self.risk_pct = float(p("risk_pct") or 0.005)
        self.max_oz = int(p("max_oz") or 100)
        self.max_notional_x = float(p("max_notional_x") or 50)
        self.long_only = (p("long_only") or "1") == "1"
        self.dd_stop = float(p("dd_stop") or 0.10)
        self.dd_cooldown_days = int(p("dd_cooldown") or 20)
        self.friday_exit_hour = 19

        self.day = None
        self.range_high = None
        self.range_low = None
        self.bars_count = 0
        self.range_ready = False
        self.traded_today = False
        self.side = 0
        self.stop_ticket = None
        self.peak_equity = self.Portfolio.TotalPortfolioValue
        self.paused = False
        self.cooldown = 0

    def CancelStop(self):
        """撤销尚未成交的保护性止损单。"""
        if self.stop_ticket is not None:
            self.Transactions.CancelOrder(self.stop_ticket)
            self.stop_ticket = None

    def OnData(self, data):
        if self.symbol not in data or data[self.symbol] is None:
            return
        bar = data[self.symbol]
        o, h, l, c = read_ohlc(bar)
        start = bar.Time
        day = start.date()   # 用 K 线起始时间归属交易日（收盘时刻会跨日错位）

        if self.day != day:
            self.CancelStop()                          # 跨日撤销遗留止损单
            if self.Portfolio[self.symbol].Invested:   # 严格日内：跨日不留仓
                self.Liquidate(self.symbol)
                self.side = 0
            self.day = day
            if self.paused:
                self.cooldown -= 1
                if self.cooldown <= 0:
                    self.paused = False
                    self.peak_equity = self.Portfolio.TotalPortfolioValue
            equity = self.Portfolio.TotalPortfolioValue
            self.peak_equity = max(self.peak_equity, equity)
            if not self.paused and self.dd_stop > 0 and equity <= self.peak_equity * (1 - self.dd_stop):
                self.paused = True
                self.cooldown = self.dd_cooldown_days
            self.range_high = h
            self.range_low = l
            self.bars_count = 1
            self.range_ready = False
            self.traded_today = False
        else:
            self.bars_count += 1
            if not self.range_ready:
                self.range_high = max(self.range_high, h)
                self.range_low = min(self.range_low, l)
                if self.bars_count >= self.composition:
                    self.range_ready = True

        position = self.Portfolio[self.symbol]
        if position.Invested:
            reverse = (self.side > 0 and c < self.range_low) or (self.side < 0 and c > self.range_high)
            friday_close = start.weekday() == 4 and start.hour >= self.friday_exit_hour
            if reverse or start.hour >= self.exit_hour or friday_close:
                self.CancelStop()                      # 主动离场前撤销止损单
                self.Liquidate(self.symbol)
                self.side = 0
                return

        if not self.range_ready or self.traded_today or position.Invested or self.paused:
            return
        if bar.Time.hour >= self.exit_hour:   # 离场时点前不再新开仓
            return

        stop_distance = self.range_high - self.range_low
        if stop_distance <= 0:
            return

        side = 0
        if c > self.range_high:
            side = 1
        elif c < self.range_low and not self.long_only:
            side = -1
        if side == 0:
            return

        oz = int(self.Portfolio.TotalPortfolioValue * self.risk_pct / stop_distance)
        oz = max(1, min(oz, self.max_oz, int(self.Portfolio.TotalPortfolioValue * self.max_notional_x / c)))
        if oz <= 0:
            return

        self.MarketOrder(self.symbol, oz * side)
        self.side = side
        self.traded_today = True

        #--- 保护性止损：entry ∓ 区间宽度，盘中触及即离场(与实盘 EA 一致)
        entry_price = float(self.Portfolio[self.symbol].AveragePrice or c)
        stop_price = round(entry_price - side * stop_distance, 2)
        ticket = self.StopMarketOrder(self.symbol, -oz * side, stop_price)
        self.stop_ticket = ticket.OrderTicket if ticket is not None and ticket.OrderTicket else None
