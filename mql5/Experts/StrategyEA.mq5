//+------------------------------------------------------------------+
//|                                                    StrategyEA.mq5 |
//|  纯 MQL5 策略模板：信号 -> 风控 -> 执行                            |
//|  换策略只改 Signal()；参数在输入里调，回测前用 .set 保存           |
//+------------------------------------------------------------------+
#property copyright "MT5量化"
#property version   "1.10"

#include <Trade/Trade.mqh>
#include <Utils/Timing.mqh>
#include <Utils/SymbolTools.mqh>
#include <Risk/RiskManager.mqh>

input group "=== 标的与周期 ==="
input string          InpSymbol     = "";        // 交易品种(空=图表品种)
input ENUM_TIMEFRAMES InpTF         = PERIOD_M5; // 信号周期
input int             InpThrottleMs = 200;       // OnTick 节流(毫秒), 0=不限

input group "=== 信号(示例EMA) ==="
input int InpFastMA = 10; // 快线
input int InpSlowMA = 30; // 慢线

input group "=== 风控 ==="
input double InpRiskPercent     = 1.0;  // 每单风险(%)
input double InpFixedLots       = 0.0;  // 固定手数(>0 覆盖风险模型)
input int    InpStopLossPts     = 300;  // 止损(点)
input int    InpTakeProfitPts   = 600;  // 止盈(点)
input int    InpMaxSpreadPts    = 30;   // 最大点差(点)
input int    InpSlippagePts     = 30;   // 允许滑点(点)
input int    InpMaxPositions    = 1;    // 最大持仓数
input int    InpMaxDailyTrades  = 50;   // 每日最大开仓次数
input double InpMaxDailyLossPct = 3.0;  // 日内最大亏损(%余额), 0=关闭
input bool   InpCloseOnDailyLoss = true; // 触发日内亏损上限时平掉持仓并停止当天交易
input bool   InpForceMinLot      = true; // 手数低于最小值时按最小手数下单(会放大风险)

input group "=== 系统 ==="
input long InpMagic   = 20260916; // 魔数
input bool InpVerbose = true;     // 详细日志

CTrade       trade;
CTiming      timing;
CRiskManager risk;

string g_symbol = "";
int    g_fastMA = INVALID_HANDLE;
int    g_slowMA = INVALID_HANDLE;

void Log(const string msg)
{
   if(InpVerbose)
      Print("[EA] ", msg);
}

int OnInit()
{
   g_symbol = (InpSymbol == "") ? _Symbol : InpSymbol;
   if(!SymbolSelect(g_symbol, true))
   {
      Print("品种不可用: ", g_symbol);
      return INIT_FAILED;
   }
   if(!timing.Init(g_symbol, InpTF))
      return INIT_FAILED;
   if(!risk.Init(g_symbol, InpMagic, InpRiskPercent, InpFixedLots,
                 InpStopLossPts, InpTakeProfitPts, InpMaxSpreadPts,
                 InpMaxDailyTrades, InpMaxPositions, InpMaxDailyLossPct))
      return INIT_FAILED;
   risk.SetForceMinLot(InpForceMinLot);

   g_fastMA = iMA(g_symbol, InpTF, InpFastMA, 0, MODE_EMA, PRICE_CLOSE);
   g_slowMA = iMA(g_symbol, InpTF, InpSlowMA, 0, MODE_EMA, PRICE_CLOSE);
   if(g_fastMA == INVALID_HANDLE || g_slowMA == INVALID_HANDLE)
   {
      Print("指标句柄创建失败");
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber((ulong)InpMagic);
   trade.SetDeviationInPoints((ulong)InpSlippagePts);
   trade.SetTypeFillingBySymbol(g_symbol);

   if(!ST_Tradable(g_symbol))
      Print("警告: 品种当前不可交易 ", g_symbol);

   PrintFormat("[EA] 启动 symbol=%s tf=%s magic=%s", g_symbol, EnumToString(InpTF), IntegerToString(InpMagic));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(g_fastMA != INVALID_HANDLE)
      IndicatorRelease(g_fastMA);
   if(g_slowMA != INVALID_HANDLE)
      IndicatorRelease(g_slowMA);
}

void OnTick()
{
   if(!timing.Throttle(InpThrottleMs))
      return;

   bool canOpen = risk.CanOpen();
   if(risk.DailyLossHit())
   {
      if(InpCloseOnDailyLoss)
         CloseAllPositions();
      return;
   }
   if(!canOpen)
      return;

   int sig = Signal();
   if(sig > 0)
      Open(ORDER_TYPE_BUY);
   else if(sig < 0)
      Open(ORDER_TYPE_SELL);
}

//--- 信号：示例=EMA 金叉/死叉，新K线只判一次
int Signal()
{
   if(!timing.IsNewBar())
      return 0;

   double fast[], slow[];
   // CopyBuffer 索引: [0]=最近收盘K线, [1]=再前一根
   if(CopyBuffer(g_fastMA, 0, 1, 2, fast) < 2)
      return 0;
   if(CopyBuffer(g_slowMA, 0, 1, 2, slow) < 2)
      return 0;

   if(fast[1] <= slow[1] && fast[0] > slow[0])
      return 1;
   if(fast[1] >= slow[1] && fast[0] < slow[0])
      return -1;
   return 0;
}

void CloseAllPositions()
{
   bool closed = false;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != g_symbol)
         continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic)
         continue;
      if(trade.PositionClose(ticket))
         closed = true;
      else
         PrintFormat("[EA] 风控平仓失败 #%s ret=%u %s",
                     IntegerToString(ticket), trade.ResultRetcode(), trade.ResultRetcodeDescription());
   }
   if(closed)
      Log("触发日内亏损熔断，已平掉持仓");
}

void Open(const ENUM_ORDER_TYPE type)
{
   int    digits = ST_Digits(g_symbol);
   double point  = ST_Point(g_symbol);
   double price  = (type == ORDER_TYPE_BUY) ? SymbolInfoDouble(g_symbol, SYMBOL_ASK)
                                            : SymbolInfoDouble(g_symbol, SYMBOL_BID);
   if(price <= 0.0)
   {
      Log("行情不可用，跳过");
      return;
   }
   if(!ST_Tradable(g_symbol))
   {
      Log("品种当前不可交易，跳过");
      return;
   }

   //--- 止损距离不足经纪商最小距离时放宽，并按实际距离重新定仓
   double minStop      = ST_MinStopDistance(g_symbol);
   double minStopEntry = ST_MinStopDistanceFromEntry(g_symbol);
   double slDist       = (double)InpStopLossPts * point;
   double rawSlDist    = slDist;
   if(InpStopLossPts > 0 && minStopEntry > 0.0 && slDist < minStopEntry)
   {
      slDist = minStopEntry;
      Log(StringFormat("止损距离 %.3f 小于经纪商最小距离 %.3f，按最小距离定仓", rawSlDist, minStopEntry));
   }

   double lots = risk.CalcLotsAtDistance(slDist);
   if(lots <= 0.0)
   {
      Log("手数为 0，跳过(检查余额/止损设置/品种最小手数)");
      return;
   }

   double sl = 0.0, tp = 0.0;
   if(InpStopLossPts > 0)
      sl = (type == ORDER_TYPE_BUY) ? price - slDist : price + slDist;
   if(InpTakeProfitPts > 0)
   {
      double tpDist = (double)InpTakeProfitPts * point;
      if(minStop > 0.0 && tpDist < minStop)
         tpDist = minStop;
      tp = (type == ORDER_TYPE_BUY) ? price + tpDist : price - tpDist;
   }
   sl = NormalizeDouble(sl, digits);
   tp = NormalizeDouble(tp, digits);

   if(!ST_StopsValid(g_symbol, type, sl, tp))
   {
      Log("止损/止盈不满足经纪商最小距离，跳过");
      return;
   }

   bool ok = (type == ORDER_TYPE_BUY)
             ? trade.Buy(lots, g_symbol, 0.0, sl, tp, "StrategyEA")
             : trade.Sell(lots, g_symbol, 0.0, sl, tp, "StrategyEA");

   if(!ok)
   {
      PrintFormat("[EA] 下单失败 ret=%u %s", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return;
   }
   risk.OnEntryFilled();
   PrintFormat("[EA] %s %.2f手 @%s sl=%s tp=%s",
               (type == ORDER_TYPE_BUY ? "BUY" : "SELL"), lots,
               DoubleToString(trade.ResultPrice(), digits),
               DoubleToString(sl, digits), DoubleToString(tp, digits));
}
