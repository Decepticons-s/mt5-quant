//+------------------------------------------------------------------+
//|                                                  SymbolTools.mqh |
//|  品种工具：实时点差 / 最小止损距离 / 手数规范化 / 可交易性         |
//+------------------------------------------------------------------+
#ifndef __UTILS_SYMBOL_TOOLS_MQH__
#define __UTILS_SYMBOL_TOOLS_MQH__

double ST_Point(const string symbol)
{
   return SymbolInfoDouble(symbol, SYMBOL_POINT);
}

int ST_Digits(const string symbol)
{
   return (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
}

//--- 实时点差(点)。行情不可用时退回 SYMBOL_SPREAD
int ST_SpreadPoints(const string symbol)
{
   double point = ST_Point(symbol);
   double ask   = SymbolInfoDouble(symbol, SYMBOL_ASK);
   double bid   = SymbolInfoDouble(symbol, SYMBOL_BID);
   if(point > 0.0 && ask > 0.0 && bid > 0.0 && ask >= bid)
      return (int)MathRound((ask - bid) / point);
   return (int)SymbolInfoInteger(symbol, SYMBOL_SPREAD);
}

//--- 经纪商要求的最小止损/止盈距离(价格单位)。0 表示无限制
double ST_MinStopDistance(const string symbol)
{
   long stops  = SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freeze = SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   long level  = (stops > freeze) ? stops : freeze;
   if(level <= 0)
      return 0.0;
   return (double)level * ST_Point(symbol);
}

double ST_LotStep(const string symbol)
{
   double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
   return (step > 0.0) ? step : 0.01;
}

int ST_LotDigits(const string symbol)
{
   double step = ST_LotStep(symbol);
   if(step >= 1.0)
      return 0;
   if(step >= 0.1)
      return 1;
   if(step >= 0.01)
      return 2;
   return 3;
}

//--- 手数规范化(向下取整到 step)。forceMin=true 时不足最小手数按最小手数补齐(会放大风险)
double ST_NormalizeLots(const string symbol, const double lots, const bool forceMin)
{
   double minLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
   double step   = ST_LotStep(symbol);
   double v = MathFloor(lots / step + 1e-9) * step;
   if(v < minLot)
      v = (forceMin ? minLot : 0.0);
   if(maxLot > 0.0 && v > maxLot)
      v = maxLot;
   if(v <= 0.0)
      return 0.0;
   return NormalizeDouble(v, ST_LotDigits(symbol));
}

//--- 品种当前是否允许下单
bool ST_Tradable(const string symbol)
{
   long mode = SymbolInfoInteger(symbol, SYMBOL_TRADE_MODE);
   return (mode != SYMBOL_TRADE_MODE_DISABLED && mode != SYMBOL_TRADE_MODE_CLOSEONLY);
}

//--- 从"进场价"出发需要保留的最小止损距离(价格单位)
//    买入以 Ask 成交、止损被经纪商对照 Bid 校验，卖出反之，故需额外加一个点差
double ST_MinStopDistanceFromEntry(const string symbol)
{
   double minDist = ST_MinStopDistance(symbol);
   if(minDist <= 0.0)
      return 0.0;
   return minDist + (double)ST_SpreadPoints(symbol) * ST_Point(symbol);
}

//--- 给定方向的 SL/TP 是否满足经纪商最小距离(0 表示不设)
//    保守校验：SL 对照最不利的一侧(买单看 Bid / 卖单看 Ask)
bool ST_StopsValid(const string symbol, const ENUM_ORDER_TYPE type,
                   const double sl, const double tp)
{
   double minDist = ST_MinStopDistance(symbol);
   if(minDist <= 0.0)
      return true;
   double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0)
      return true;

   if(type == ORDER_TYPE_BUY)
   {
      if(sl > 0.0 && bid - sl < minDist)
         return false;
      if(tp > 0.0 && tp - ask < minDist)
         return false;
   }
   else
   {
      if(sl > 0.0 && sl - ask < minDist)
         return false;
      if(tp > 0.0 && bid - tp < minDist)
         return false;
   }
   return true;
}

#endif
