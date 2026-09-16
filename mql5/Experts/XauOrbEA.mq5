//+------------------------------------------------------------------+
//|                                                     XauOrbEA.mq5 |
//|  XAUUSD H1 开盘区间突破（研究版策略的实盘实现）                     |
//|  研究对应: lean/XauOrbDemo + python/research/orb_backtest.py       |
//|  逻辑: 当日首根 H1 定区间 -> 定型后突破入场 -> 区间止损 -> 日内离场 |
//+------------------------------------------------------------------+
#property copyright "MT5量化"
#property version   "1.10"

#include <Trade/Trade.mqh>
#include <Utils/Timing.mqh>
#include <Utils/SymbolTools.mqh>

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
input long   InpMagic         = 20260901; // 魔数
input int    InpSlippagePts   = 50;       // 允许滑点(点)
input int    InpThrottleMs    = 500;      // OnTick 节流(毫秒)
input bool   InpVerbose       = true;     // 日志

CTrade  trade;
CTiming timing;

string   g_symbol = "";
bool     g_usePersist = true;    // 测试器里不读写全局变量，避免污染
datetime g_lastDay = 0;          // 已处理的交易日
double   g_peakEquity = 0.0;
bool     g_paused = false;
int      g_cooldownLeft = 0;
datetime g_lastEntryDay = 0;     // 已开仓的日期(按服务器日)
double   g_slPrice = 0.0;        // 当前持仓的计划止损价(重启后补挂用)

//+------------------------------------------------------------------+
//| 工具                                                              |
//+------------------------------------------------------------------+
datetime ServerDayStart()
{
   return (datetime)StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
}

void Log(const string msg)
{
   if(InpVerbose)
      Print("[ORB] ", msg);
}

//--- 状态持久化：EA 重载/终端重启后仍保留峰值、熔断与入场锁
string StateKey(const string key)
{
   return "ORB_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "_"
          + g_symbol + "_" + IntegerToString(InpMagic) + "_" + key;
}

void SaveState()
{
   if(!g_usePersist)
      return;
   GlobalVariableSet(StateKey("peak"),      g_peakEquity);
   GlobalVariableSet(StateKey("paused"),    g_paused ? 1.0 : 0.0);
   GlobalVariableSet(StateKey("cool"),      (double)g_cooldownLeft);
   GlobalVariableSet(StateKey("lastday"),   (double)g_lastDay);
   GlobalVariableSet(StateKey("lastentry"), (double)g_lastEntryDay);
   GlobalVariableSet(StateKey("slprice"),   g_slPrice);
}

void LoadState()
{
   if(!g_usePersist)
      return;
   if(GlobalVariableCheck(StateKey("peak")))
      g_peakEquity = GlobalVariableGet(StateKey("peak"));
   if(GlobalVariableCheck(StateKey("paused")))
      g_paused = (GlobalVariableGet(StateKey("paused")) > 0.5);
   if(GlobalVariableCheck(StateKey("cool")))
      g_cooldownLeft = (int)GlobalVariableGet(StateKey("cool"));
   if(GlobalVariableCheck(StateKey("lastday")))
      g_lastDay = (datetime)GlobalVariableGet(StateKey("lastday"));
   if(GlobalVariableCheck(StateKey("lastentry")))
      g_lastEntryDay = (datetime)GlobalVariableGet(StateKey("lastentry"));
   if(GlobalVariableCheck(StateKey("slprice")))
      g_slPrice = GlobalVariableGet(StateKey("slprice"));
}

//--- 查找本 EA 在图上品种的持仓，返回方向/开仓价/当前止损
bool FindOurPosition(ulong &ticket, int &type, double &openPrice, double &sl)
{
   ticket    = 0;
   type      = -1;
   openPrice = 0.0;
   sl        = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != g_symbol)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic)
         continue;
      ticket    = t;
      type      = (int)PositionGetInteger(POSITION_TYPE);
      openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      sl        = PositionGetDouble(POSITION_SL);
      return true;
   }
   return false;
}

bool TradedToday()
{
   datetime today = ServerDayStart();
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

//--- 当日已收线 H1 根数 + 区间高低
//    区间定义与回测一致：只取当日最旧的 composition 根K线，之后冻结不再扩张
bool TodayRange(int composition, double &rangeHigh, double &rangeLow, int &barCount)
{
   rangeHigh = -DBL_MAX;
   rangeLow  = DBL_MAX;
   barCount  = 0;
   datetime today = ServerDayStart();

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

//+------------------------------------------------------------------+
//| 参数校验                                                          |
//+------------------------------------------------------------------+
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

   g_usePersist = (MQLInfoInteger(MQL_TESTER) == 0);
   LoadState();
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(g_peakEquity < equity)
      g_peakEquity = equity;

   if(!ST_Tradable(g_symbol))
      Print("警告: 品种当前不可交易 ", g_symbol);

   PrintFormat("[ORB] 启动 %s magic=%s comp=%d exit=%d longOnly=%s risk=%.2f%% ddStop=%.1f%%",
               g_symbol, IntegerToString(InpMagic), InpComposition, InpExitHour,
               (InpLongOnly ? "Y" : "N"), InpRiskPct, InpDdStopPct);
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   SaveState();
}

//+------------------------------------------------------------------+
//| 跨日：熔断维护 + 严格日内清仓                                     |
//| 必须在区间判定之前调用，否则开盘前无区间时会漏掉清仓/熔断          |
//+------------------------------------------------------------------+
void OnNewTradingDay(const datetime todayStart)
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
   if(!g_paused && InpDdStopPct > 0.0 && g_peakEquity > 0.0 &&
      equity <= g_peakEquity * (1.0 - InpDdStopPct / 100.0))
   {
      g_paused = true;
      g_cooldownLeft = InpDdCooldown;
      Log(StringFormat("触发回撤熔断: 净值 %.2f, 峰值 %.2f, 暂停 %d 个交易日",
                       equity, g_peakEquity, InpDdCooldown));
   }

   ulong ticket;
   int   type;
   double openPrice, sl;
   if(FindOurPosition(ticket, type, openPrice, sl))
   {
      Log("跨日清仓（严格日内）");
      if(trade.PositionClose(ticket))
      {
         g_slPrice = 0.0;
         SaveState();
      }
      else
         PrintFormat("[ORB] 跨日平仓失败 ret=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
   SaveState();
}

//+------------------------------------------------------------------+
//| 保护性止损补挂：EA 重启/旧仓位遗留时，若持仓没有止损则补上         |
//| 优先用开仓时记录的计划止损价，其次用当日区间宽度按开仓价推算        |
//+------------------------------------------------------------------+
void EnsureStopLoss(const ulong ticket, const int posType, const double openPrice,
                    const bool haveRange, const double rangeLow, const double rangeHigh)
{
   double desired = g_slPrice;
   if(desired <= 0.0 && haveRange)
   {
      double width = rangeHigh - rangeLow;
      if(width > 0.0)
         desired = (posType == POSITION_TYPE_BUY) ? openPrice - width : openPrice + width;
   }
   if(desired <= 0.0)
      return;

   ENUM_ORDER_TYPE type = (posType == POSITION_TYPE_BUY) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0)
      return;

   //--- 止损已落到价格错误的一侧时，用区间宽度重算
   if((type == ORDER_TYPE_BUY && desired >= bid) || (type == ORDER_TYPE_SELL && desired <= ask))
   {
      if(!haveRange)
         return;
      double width = rangeHigh - rangeLow;
      if(width <= 0.0)
         return;
      desired = (type == ORDER_TYPE_BUY) ? openPrice - width : openPrice + width;
   }

   double minDist = ST_MinStopDistanceFromEntry(g_symbol);
   if(minDist > 0.0)
   {
      //--- 太近则向外推到合规距离（宁可有止损，也不要裸仓）
      if(type == ORDER_TYPE_BUY && bid - desired < minDist)
         desired = bid - minDist;
      if(type == ORDER_TYPE_SELL && desired - ask < minDist)
         desired = ask + minDist;
   }
   desired = NormalizeDouble(desired, ST_Digits(g_symbol));

   if(!ST_StopsValid(g_symbol, type, desired, 0.0))
   {
      Log(StringFormat("补挂止损 %s 不满足最小距离，暂缓", DoubleToString(desired, ST_Digits(g_symbol))));
      return;
   }
   double tp = 0.0;
   if(PositionSelectByTicket(ticket))
      tp = PositionGetDouble(POSITION_TP);
   if(trade.PositionModify(ticket, desired, tp))
   {
      g_slPrice = desired;
      SaveState();
      Log(StringFormat("已为持仓 #%s 补挂止损 %s",
                       IntegerToString(ticket), DoubleToString(desired, ST_Digits(g_symbol))));
   }
   else
      PrintFormat("[ORB] 补挂止损失败 #%s ret=%u %s",
                  IntegerToString(ticket), trade.ResultRetcode(), trade.ResultRetcodeDescription());
}

//+------------------------------------------------------------------+
//| 入场：按有效止损距离定仓并挂真实保护性止损                        |
//+------------------------------------------------------------------+
void TryEnter(const int side, const double width)
{
   ENUM_ORDER_TYPE type = (side > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double entryPrice = (side > 0) ? SymbolInfoDouble(g_symbol, SYMBOL_ASK)
                                  : SymbolInfoDouble(g_symbol, SYMBOL_BID);
   if(entryPrice <= 0.0)
   {
      Log("行情不可用，跳过");
      return;
   }

   double contract = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   if(contract <= 0.0)
      return;

   //--- 止损=区间宽度；不足经纪商最小距离时按最小距离，并据此重新定仓以保持风险%
   double slDistance = width;
   double minStop    = ST_MinStopDistanceFromEntry(g_symbol);
   if(minStop > 0.0 && slDistance < minStop)
   {
      slDistance = minStop;
      Log(StringFormat("区间宽度 %.3f 小于最小止损距离 %.3f，按最小距离定仓", width, minStop));
   }

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double oz = equity * InpRiskPct / 100.0 / slDistance;
   oz = MathMin(oz, (double)InpMaxOz);
   oz = MathMin(oz, equity * InpMaxNotionalX / entryPrice);

   double lots = ST_NormalizeLots(g_symbol, oz / contract, InpForceMinLot);
   if(lots <= 0.0)
   {
      Log("手数为0，跳过(检查净值/区间宽度/最小手数)");
      return;
   }
   double minLot = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   if(InpForceMinLot && lots <= minLot + 1e-9 && equity > 0.0)
   {
      double actualRisk = lots * contract * slDistance / equity * 100.0;
      Log(StringFormat("按最小手数 %.2f 下单，实际风险约 %.2f%%", minLot, actualRisk));
   }

   int    digits = ST_Digits(g_symbol);
   double sl = (side > 0) ? entryPrice - slDistance : entryPrice + slDistance;
   sl = NormalizeDouble(sl, digits);

   if(!ST_StopsValid(g_symbol, type, sl, 0.0))
   {
      Log("止损价不满足经纪商最小距离，跳过");
      return;
   }

   bool ok = (side > 0) ? trade.Buy(lots, g_symbol, 0.0, sl, 0.0, "XauOrb")
                        : trade.Sell(lots, g_symbol, 0.0, sl, 0.0, "XauOrb");
   if(ok)
   {
      g_lastEntryDay = ServerDayStart();
      g_slPrice      = sl;
      SaveState();
      Log(StringFormat("%s %.2f 手(%.0f oz) 入场=%.3f 止损=%.3f 区间宽 %.3f",
                       (side > 0 ? "做多" : "做空"), lots, lots * contract, entryPrice, sl, width));
   }
   else
   {
      PrintFormat("[ORB] 开仓失败 ret=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
}

//+------------------------------------------------------------------+
//| 主循环                                                            |
//+------------------------------------------------------------------+
void OnTick()
{
   if(!timing.Throttle(InpThrottleMs))
      return;

   //--- 每根 H1 收线评估一次（与回测一致：按 K 线收盘决策）
   if(!timing.IsNewBar())
      return;

   datetime barTime = iTime(g_symbol, PERIOD_H1, 1);
   double   close1  = iClose(g_symbol, PERIOD_H1, 1);
   if(barTime <= 0 || close1 <= 0.0)
      return;

   MqlDateTime st;
   TimeToStruct(barTime, st);

   //--- 1) 跨日维护：先于区间判定
   datetime todayStart = ServerDayStart();
   if(todayStart != g_lastDay)
      OnNewTradingDay(todayStart);

   //--- 2) 当日区间
   double rangeHigh = 0.0, rangeLow = 0.0;
   int    barCount  = 0;
   bool   haveRange = TodayRange(InpComposition, rangeHigh, rangeLow, barCount);

   bool eod         = (st.hour >= InpExitHour);
   bool fridayClose = (st.day_of_week == 5 && st.hour >= InpFridayExitHr);

   //--- 3) 持仓管理（按真实方向判定反向信号）
   ulong  ticket;
   int    posType;
   double posOpen, posSl;
   if(FindOurPosition(ticket, posType, posOpen, posSl))
   {
      //--- 没有止损的仓位（EA 重启、旧版本遗留）先补挂保护性止损
      if(posSl <= 0.0)
         EnsureStopLoss(ticket, posType, posOpen, haveRange, rangeLow, rangeHigh);

      bool reverse = haveRange &&
                     ((posType == POSITION_TYPE_BUY  && close1 < rangeLow) ||
                      (posType == POSITION_TYPE_SELL && close1 > rangeHigh));
      if(reverse || eod || fridayClose)
      {
         if(trade.PositionClose(ticket))
         {
            g_slPrice = 0.0;
            SaveState();
            Log(StringFormat("离场 reason=%s price=%.3f",
                             (reverse ? "reverse" : (fridayClose ? "friday" : "eod")), close1));
         }
         else
            PrintFormat("[ORB] 平仓失败 ret=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      }
      return;
   }

   //--- 4) 入场
   if(g_paused)
      return;
   if(!haveRange || barCount < InpComposition + 1)
      return;
   if(eod || fridayClose)
      return;
   if(todayStart == g_lastEntryDay || TradedToday())
      return;
   if(!ST_Tradable(g_symbol))
   {
      Log("品种当前不可交易，跳过");
      return;
   }
   int spread = ST_SpreadPoints(g_symbol);
   if(spread > InpMaxSpreadPts)
   {
      Log(StringFormat("点差过大(%d点)，跳过", spread));
      return;
   }

   int side = 0;
   if(close1 > rangeHigh)
      side = 1;
   else if(!InpLongOnly && close1 < rangeLow)
      side = -1;
   if(side == 0)
      return;

   double width = rangeHigh - rangeLow;
   if(width <= 0.0)
      return;

   TryEnter(side, width);
}
