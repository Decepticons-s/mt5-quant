//+------------------------------------------------------------------+
//|                                                     XauOrbEA.mq5 |
//|  XAUUSD H1 开盘区间突破（研究版策略的实盘实现）                     |
//|  研究对应: lean/XauOrbDemo + python/research/orb_backtest.py       |
//|  逻辑: 当日首根 H1 定区间 -> 定型后向上突破做多 -> 日内离场         |
//+------------------------------------------------------------------+
#property copyright "MT5量化"
#property version   "1.00"

#include <Trade/Trade.mqh>
#include <Utils/Timing.mqh>

input group "=== 策略 ==="
input int    InpComposition   = 3;    // 区间定型所需最少H1 K线数
input int    InpExitHour      = 22;   // K线起始小时>=该值离场(服务器时间)
input int    InpFridayExitHr  = 19;   // 周五离场小时
input bool   InpLongOnly      = true; // 只做向上突破

input group "=== 风控 ==="
input double InpRiskPct       = 0.5;   // 每笔风险(%净值, 止损=区间宽度)
input int    InpMaxOz         = 100;   // 单笔最大盎司
input double InpMaxNotionalX  = 50.0;  // 名义价值上限(净值倍数)
input double InpDdStopPct     = 10.0;  // 回撤熔断阈值(%), 0=关闭
input int    InpDdCooldown    = 20;    // 熔断后暂停交易日数
input int    InpMaxSpreadPts  = 200;   // 最大点差(点, 黄金 0.001/点)
input bool   InpForceMinLot   = true;  // 算出手数低于最小值时按最小手数下单(与回测一致)

input group "=== 系统 ==="
input long   InpMagic         = 20260917; // 魔数
input int    InpSlippagePts   = 50;       // 允许滑点(点)
input int    InpThrottleMs    = 500;      // OnTick 节流(毫秒)
input bool   InpVerbose       = true;     // 日志

CTrade  trade;
CTiming timing;

string   g_symbol;
datetime g_lastDay = 0;          // 熔断/统计用的上一交易日
double   g_peakEquity = 0.0;
bool     g_paused = false;
int      g_cooldownLeft = 0;
int      g_lastEntryDay = 0;     // 已开仓的日期(按服务器日)

//--- 当日已收线 H1 根数 + 区间高低
//    区间定义与回测一致：只取当日最旧的 composition 根K线，之后冻结不再扩张
bool TodayRange(int composition, double &rangeHigh, double &rangeLow, int &barCount)
{
   rangeHigh = -DBL_MAX;
   rangeLow  = DBL_MAX;
   barCount  = 0;
   datetime today = (datetime)StringToTime(TimeToString(TimeCurrent(), TIME_DATE));

   int shifts[];
   for(int shift = 1; shift < 300; shift++)
   {
      datetime t = iTime(g_symbol, PERIOD_H1, shift);
      if(t < today)
         break;
      double h = iHigh(g_symbol, PERIOD_H1, shift);
      double l = iLow(g_symbol, PERIOD_H1, shift);
      if(h <= 0.0 || l <= 0.0)
         break;
      ArrayResize(shifts, barCount + 1);
      shifts[barCount++] = shift;
   }
   if(barCount < composition)
      return false;

   // shifts[] 从新到旧，最旧的 composition 根在数组末尾
   for(int i = barCount - 1; i >= barCount - composition; i--)
   {
      int s = shifts[i];
      rangeHigh = MathMax(rangeHigh, iHigh(g_symbol, PERIOD_H1, s));
      rangeLow  = MathMin(rangeLow,  iLow(g_symbol, PERIOD_H1, s));
   }
   return true;
}

bool HasPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) == g_symbol &&
         PositionGetInteger(POSITION_MAGIC) == InpMagic)
         return true;
   }
   return false;
}

bool TradedToday()
{
   datetime today = (datetime)StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   if(!HistorySelect(today, (datetime)(TimeCurrent() + 60)))
      return false;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0)
         continue;
      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != g_symbol)
         continue;
      if(HistoryDealGetInteger(ticket, DEAL_MAGIC) != InpMagic)
         continue;
      if(HistoryDealGetInteger(ticket, DEAL_ENTRY) == DEAL_ENTRY_IN)
         return true;
   }
   return false;
}

void Log(const string msg)
{
   if(InpVerbose)
      Print("[ORB] ", msg);
}

int OnInit()
{
   g_symbol = _Symbol;
   if(SymbolInfoDouble(g_symbol, SYMBOL_TRADE_CONTRACT_SIZE) <= 0.0)
   {
      Print("品种不可用: ", g_symbol);
      return INIT_FAILED;
   }
   if(!timing.Init(g_symbol, PERIOD_H1))
      return INIT_FAILED;

   trade.SetExpertMagicNumber((ulong)InpMagic);
   trade.SetDeviationInPoints((ulong)InpSlippagePts);
   trade.SetTypeFillingBySymbol(g_symbol);

   g_peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   PrintFormat("[ORB] 启动 %s magic=%s comp=%d exit=%d longOnly=%s risk=%.2f%% ddStop=%.1f%%",
               g_symbol, IntegerToString(InpMagic), InpComposition, InpExitHour,
               (InpLongOnly ? "Y" : "N"), InpRiskPct, InpDdStopPct);
   return INIT_SUCCEEDED;
}

void OnTick()
{
   if(!timing.Throttle(InpThrottleMs))
      return;

   //--- 每根 H1 收线评估一次（与回测一致：按 K 线收盘决策）
   if(!timing.IsNewBar())
      return;

   double rangeHigh, rangeLow;
   int barCount;
   if(!TodayRange(InpComposition, rangeHigh, rangeLow, barCount))
      return;

   int    exitHour = InpExitHour;
   double close1   = iClose(g_symbol, PERIOD_H1, 1);
   datetime t1     = iTime(g_symbol, PERIOD_H1, 1);
   MqlDateTime st;
   TimeToStruct(t1, st);
   bool fridayClose = (st.day_of_week == 5 && st.hour >= InpFridayExitHr);

   //--- 跨日：重置熔断计数、更新峰值、清掉遗留持仓（严格日内）
   datetime todayStart = (datetime)StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   if(todayStart != g_lastDay)
   {
      g_lastDay = todayStart;
      double equity = AccountInfoDouble(ACCOUNT_EQUITY);
      if(g_paused)
      {
         g_cooldownLeft--;
         if(g_cooldownLeft <= 0)
         {
            g_paused = false;
            g_peakEquity = equity;
            Log("回撤熔断结束，恢复交易");
         }
      }
      g_peakEquity = MathMax(g_peakEquity, equity);
      if(!g_paused && InpDdStopPct > 0.0 && equity <= g_peakEquity * (1.0 - InpDdStopPct / 100.0))
      {
         g_paused = true;
         g_cooldownLeft = InpDdCooldown;
         Log(StringFormat("触发回撤熔断: 净值 %.2f, 峰值 %.2f, 暂停 %d 个交易日", equity, g_peakEquity, InpDdCooldown));
      }
      if(HasPosition())
      {
         Log("跨日清仓（严格日内）");
         trade.PositionClose(g_symbol);
      }
   }

   //--- 离场
   if(HasPosition())
   {
      bool reverse = (close1 < rangeLow);
      if(reverse || st.hour >= exitHour || fridayClose)
      {
         if(trade.PositionClose(g_symbol))
            Log(StringFormat("离场 reason=%s price=%.3f",
                             (reverse ? "reverse" : (fridayClose ? "friday" : "eod")), close1));
      }
      return;
   }

   //--- 入场：区间定型后从下一根K线开始（与回测一致）
   if(g_paused || barCount < InpComposition + 1 || st.hour >= exitHour)
      return;
   if(close1 <= rangeHigh)
      return;
   if(!InpLongOnly && close1 < rangeLow)
      return;
   if(SymbolInfoInteger(g_symbol, SYMBOL_SPREAD) > InpMaxSpreadPts)
   {
      Log("点差过大，跳过");
      return;
   }
   if(TradedToday() || g_lastEntryDay == st.day)
      return;

   double width = rangeHigh - rangeLow;
   if(width <= 0.0)
      return;

   double equity   = AccountInfoDouble(ACCOUNT_EQUITY);
   double contract = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   double price    = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   double oz       = equity * InpRiskPct / 100.0 / width;
   oz = MathMin(oz, (double)InpMaxOz);
   oz = MathMin(oz, equity * InpMaxNotionalX / price);
   double lots = oz / contract;
   double step = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_STEP);
   double minLot = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   if(step > 0.0)
      lots = MathFloor(lots / step) * step;
   if(lots < minLot)
   {
      if(!InpForceMinLot)
      {
         Log("手数低于最小值，跳过");
         return;
      }
      lots = minLot;
      Log(StringFormat("算出手数低于最小值，按最小手数 %.2f 下单（注意风险会高于 %.2f%%）",
                       minLot, InpRiskPct));
   }

   if(trade.Buy(lots, g_symbol, 0.0, 0.0, 0.0, "XauOrb"))
   {
      g_lastEntryDay = st.day;
      Log(StringFormat("做多 %.2f 手(%.0f oz) 区间 %.3f~%.3f 宽度 %.3f",
                       lots, lots * contract, rangeLow, rangeHigh, width));
   }
   else
   {
      PrintFormat("[ORB] 开仓失败 ret=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}
