//+------------------------------------------------------------------+
//|                                                       Timing.mqh |
//|  新K线判定与调用节流                                              |
//+------------------------------------------------------------------+
#ifndef __UTILS_TIMING_MQH__
#define __UTILS_TIMING_MQH__

class CTiming
{
private:
   string          m_symbol;
   ENUM_TIMEFRAMES m_tf;
   datetime        m_lastBarTime;
   ulong           m_lastThrottleMs;

public:
   CTiming()
   {
      m_symbol         = "";
      m_tf             = PERIOD_CURRENT;
      m_lastBarTime    = 0;
      m_lastThrottleMs = 0;
   }

   bool Init(const string symbol, const ENUM_TIMEFRAMES tf)
   {
      m_symbol         = symbol;
      m_tf             = tf;
      m_lastBarTime    = 0;
      m_lastThrottleMs = 0;
      return (m_symbol != "" && m_tf != PERIOD_CURRENT);
   }

   datetime ServerTime() const { return TimeCurrent(); }

   //--- 是否出现新K线（首次调用视为新K线，用于 OnTick 里每根K线只算一次）
   bool IsNewBar()
   {
      datetime t = (datetime)SeriesInfoInteger(m_symbol, m_tf, SERIES_LASTBAR_DATE);
      if(t == 0 || t == m_lastBarTime)
         return false;
      m_lastBarTime = t;
      return true;
   }

   //--- 节流：距上次放行不足 minMs 毫秒则返回 false。minMs=0 为不限流
   bool Throttle(const int minMs)
   {
      ulong now = GetTickCount64();
      if(now - m_lastThrottleMs < (ulong)minMs)
         return false;
      m_lastThrottleMs = now;
      return true;
   }
};

#endif
