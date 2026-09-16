//+------------------------------------------------------------------+
//|                                                  RiskManager.mqh |
//|  风控：手数计算 / 点差过滤 / 持仓与频率限制 / 日内亏损熔断        |
//+------------------------------------------------------------------+
#ifndef __RISK_MANAGER_MQH__
#define __RISK_MANAGER_MQH__

class CRiskManager
{
private:
   string   m_symbol;
   long     m_magic;
   double   m_riskPercent;
   double   m_fixedLots;
   int      m_slPoints;
   int      m_tpPoints;
   int      m_maxSpreadPoints;
   int      m_maxDailyTrades;
   int      m_maxPositions;
   double   m_maxDailyLossPct;

   datetime m_dayStart;
   int      m_dayEntries;
   double   m_dayProfitCache;
   ulong    m_dayProfitAtMs;

public:
   CRiskManager()
   {
      m_symbol          = "";
      m_magic           = 0;
      m_riskPercent     = 1.0;
      m_fixedLots       = 0.0;
      m_slPoints        = 0;
      m_tpPoints        = 0;
      m_maxSpreadPoints = 0;
      m_maxDailyTrades  = 0;
      m_maxPositions    = 0;
      m_maxDailyLossPct = 0.0;
      m_dayStart        = 0;
      m_dayEntries      = 0;
      m_dayProfitCache  = 0.0;
      m_dayProfitAtMs   = 0;
   }

   bool Init(const string symbol, const long magic, const double riskPercent, const double fixedLots,
             const int slPoints, const int tpPoints, const int maxSpreadPoints,
             const int maxDailyTrades, const int maxPositions, const double maxDailyLossPct)
   {
      if(symbol == "" || SymbolInfoDouble(symbol, SYMBOL_POINT) <= 0.0)
         return false;
      m_symbol          = symbol;
      m_magic           = magic;
      m_riskPercent     = riskPercent;
      m_fixedLots       = fixedLots;
      m_slPoints        = slPoints;
      m_tpPoints        = tpPoints;
      m_maxSpreadPoints = maxSpreadPoints;
      m_maxDailyTrades  = maxDailyTrades;
      m_maxPositions    = maxPositions;
      m_maxDailyLossPct = maxDailyLossPct;
      m_dayStart        = 0;
      m_dayEntries      = 0;
      m_dayProfitCache  = 0.0;
      m_dayProfitAtMs   = 0;
      return true;
   }

   string Symbol() const          { return m_symbol; }
   double Point() const           { return SymbolInfoDouble(m_symbol, SYMBOL_POINT); }
   int    SpreadPoints() const    { return (int)SymbolInfoInteger(m_symbol, SYMBOL_SPREAD); }
   int    StopLossPoints() const  { return m_slPoints; }
   int    TakeProfitPoints() const{ return m_tpPoints; }

   bool SpreadOK() const
   {
      return (m_maxSpreadPoints <= 0 || SpreadPoints() <= m_maxSpreadPoints);
   }

   //--- 手数：固定手数优先，否则按风险%与止损距离反推
   double CalcLots() const
   {
      if(m_fixedLots > 0.0)
         return NormalizeLots(m_fixedLots);
      if(m_slPoints <= 0)
         return 0.0;

      double tickValue = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_VALUE);
      double tickSize  = SymbolInfoDouble(m_symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickValue <= 0.0 || tickSize <= 0.0)
         return 0.0;

      double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
      double riskMoney  = balance * m_riskPercent / 100.0;
      double lossPerLot = (m_slPoints * Point() / tickSize) * tickValue;
      if(lossPerLot <= 0.0)
         return 0.0;
      return NormalizeLots(riskMoney / lossPerLot);
   }

   double NormalizeLots(double lots) const
   {
      double minLot = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MIN);
      double maxLot = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_MAX);
      double step   = SymbolInfoDouble(m_symbol, SYMBOL_VOLUME_STEP);
      if(step <= 0.0)
         step = 0.01;
      lots = MathFloor(lots / step) * step;
      if(lots < minLot)
         lots = minLot;
      if(lots > maxLot)
         lots = maxLot;
      int digits = (step >= 1.0) ? 0 : ((step >= 0.1) ? 1 : ((step >= 0.01) ? 2 : 3));
      return NormalizeDouble(lots, digits);
   }

   int CountPositions() const
   {
      int count = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         if(PositionGetString(POSITION_SYMBOL) == m_symbol &&
            PositionGetInteger(POSITION_MAGIC) == m_magic)
            count++;
      }
      return count;
   }

   datetime TodayStart() const
   {
      return (datetime)StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   }

   int CountEntriesToday() const
   {
      if(!HistorySelect(TodayStart(), (datetime)(TimeCurrent() + 60)))
         return 0;
      int count = 0;
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0)
            continue;
         if(HistoryDealGetString(ticket, DEAL_SYMBOL) != m_symbol)
            continue;
         if(HistoryDealGetInteger(ticket, DEAL_MAGIC) != m_magic)
            continue;
         if(HistoryDealGetInteger(ticket, DEAL_ENTRY) == DEAL_ENTRY_IN)
            count++;
      }
      return count;
   }

   double CalcProfitToday() const
   {
      if(!HistorySelect(TodayStart(), (datetime)(TimeCurrent() + 60)))
         return 0.0;
      double profit = 0.0;
      int total = HistoryDealsTotal();
      for(int i = 0; i < total; i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0)
            continue;
         if(HistoryDealGetString(ticket, DEAL_SYMBOL) != m_symbol)
            continue;
         if(HistoryDealGetInteger(ticket, DEAL_MAGIC) != m_magic)
            continue;
         profit += HistoryDealGetDouble(ticket, DEAL_PROFIT)
                 + HistoryDealGetDouble(ticket, DEAL_SWAP)
                 + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
      }
      return profit;
   }

   //--- 是否允许开新仓（每个 tick 调用；历史查询已做缓存）
   bool CanOpen()
   {
      datetime today = TodayStart();
      if(today != m_dayStart)
      {
         m_dayStart       = today;
         m_dayEntries     = CountEntriesToday();
         m_dayProfitCache = 0.0;
         m_dayProfitAtMs  = 0;
      }

      if(!SpreadOK())
         return false;
      if(m_maxPositions > 0 && CountPositions() >= m_maxPositions)
         return false;
      if(m_maxDailyTrades > 0 && m_dayEntries >= m_maxDailyTrades)
         return false;

      if(m_maxDailyLossPct > 0.0)
      {
         ulong now = GetTickCount64();
         if(now - m_dayProfitAtMs >= 1000)
         {
            m_dayProfitCache = CalcProfitToday();
            m_dayProfitAtMs  = now;
         }
         double balance = AccountInfoDouble(ACCOUNT_BALANCE);
         if(balance > 0.0 && m_dayProfitCache <= -balance * m_maxDailyLossPct / 100.0)
            return false;
      }
      return true;
   }

   //--- 开仓成交后由 EA 调用，维护当日计数
   void OnEntryFilled()
   {
      m_dayEntries++;
   }
};

#endif
