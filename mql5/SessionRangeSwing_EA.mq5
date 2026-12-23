//+------------------------------------------------------------------+
//| SessionRangeSwing_EA.mq5                                          |
//| Nasdaq CFD. M5 chart = Asia session, M1 chart = NY session.       |
//| Rules: docs/range-swing-system.md                                 |
//| All "points" inputs of this EA are INDEX points (price units).    |
//+------------------------------------------------------------------+
#property copyright "SessionRangeSwing EA"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>
#include <Trade\SymbolInfo.mqh>

CTrade        g_trade;
CPositionInfo g_posInfo;
CSymbolInfo   g_symbol;

enum ENUM_STOP_TYPE { STOP_NONE, STOP_WAIT_DAY, STOP_PERMANENT };
enum ENUM_SL_MODE   { SL_STRUCTURE, SL_FIXED };
enum ENUM_TP_MODE   { TP_RANGE, TP_RR };

//--- Strategy
input group "=== STRATEGY ==="
input bool   InpUseSetupA      = true;    // A: breakout -> pullback -> confirm
input bool   InpUseSetupB      = true;    // B: sweep at range edge
input bool   InpUseSetupC      = true;    // C: LH/HL outside range
input bool   InpAllowBuy       = true;
input bool   InpAllowSell      = true;
input int    InpPivotLen       = 3;       // M5 pivot bars each side
input double InpMinHeight      = 80.0;    // Minimum range height (index points)
input double InpWickPct        = 0.5;     // Rejection wick, share of candle
input double InpBodyPct        = 0.5;     // Follow-through body, share of candle
input double InpMinAtr         = 0.5;     // Minimum candle size (x ATR14)
input int    InpMaxWait        = 15;      // Breakout: max bars to wait for confirm
input double InpMinRR          = 2.0;     // Minimum reward / risk
input double InpEqTol          = 5.0;     // B: equal high/low tolerance (index points)
input double InpEdgeZone       = 0.25;    // B: HL/LH zone from the edge, share of height

input group "=== TIME ==="
input int    InpServerGMTWinter = 2;      // Broker server GMT offset in US winter
input bool   InpServerUSDST     = true;   // Server adds 1h during US DST
input int    InpAsiaStart       = 700;    // Asia entries, Bangkok HHMM
input int    InpAsiaEnd         = 900;
input int    InpNYStart         = 815;    // NY entries, Chicago HHMM
input int    InpNYEnd           = 950;

input group "=== STOP LOSS ==="
input ENUM_SL_MODE InpSLMode   = SL_STRUCTURE;
input double InpSL_Points      = 30.0;    // Used when SL mode = fixed
input double InpSL_MinPts      = 5.0;     // Skip trade if stop is smaller
input double InpSL_MaxPts      = 100.0;   // Skip trade if stop is larger
input double InpSL_Buffer      = 2.0;     // Buffer beyond confirm candle

input group "=== TAKE PROFIT ==="
input ENUM_TP_MODE InpTPMode   = TP_RANGE;
input bool   InpUsePartialTP   = false;   // Off = one target, as in the rules
input double InpTP1_RR         = 1.0;
input double InpTP2_RR         = 2.0;
input double InpTP3_RR         = 3.0;     // Final target when TP mode = RR
input double InpTP1_Pct        = 20.0;
input double InpTP2_Pct        = 40.0;
input bool   InpMoveToBreakeven = false;  // Breakeven after TP1
input double InpBE_Buffer      = 1.0;     // index points

input group "=== LOT SIZE ==="
input bool   InpUseRiskMgmt    = true;
input double InpRiskPercent    = 0.15;    // % of balance per trade
input double InpFixedLot       = 0.10;

input group "=== TRAILING STOP ==="
input bool   InpUseTrailing     = false;
input double InpTrailActivateRR = 2.0;
input double InpTrailLockRR     = 1.0;

input group "=== SL/TP GUARDIAN ==="
input bool   InpUseSLTPGuard   = true;
input int    InpSLTP_WindowSec = 60;
input int    InpSLTP_MaxRetry  = 5;

input group "=== COOLDOWN ==="
input bool   InpUseCooldown       = true;
input int    InpCooldownTP_Min    = 15;
input int    InpCooldownSL_Min    = 30;
input int    InpConsecSL_Cooldown = 60;

input group "-- [1] Max Trades/Day --"
input bool   InpUseMaxTrades   = true;
input int    InpMaxTradesDay   = 5;
input group "-- [2] Daily Profit % --"
input bool   InpUseDailyProfit = true;
input double InpDailyProfit_Pct = 2.0;
input group "-- [2b] Monthly Profit Lock --"
input bool   InpUseProfitLock  = true;
input double InpProfitLock_Pct = 10.0;
input group "-- [3] Daily DD % --"
input bool   InpUseDailyDD     = true;
input double InpDailyDD_Pct    = 1.5;
input group "-- [3b] Max DD % --"
input bool   InpUseMaxDD       = true;
input double InpMaxDD_Pct      = 2.5;     // 2.5% = 2,500; leaves room below a 3,000 limit
input double InpStartBalance   = 100000;  // Account starting balance, base of all % guards
input group "-- [6] Equity DD % --"
input bool   InpUseEquityDD    = true;
input double InpEquityDD_Pct   = 1.0;
input group "-- [7] Friday Close --"
input bool   InpUseFridayClose = true;
input int    InpFridayCloseHr  = 23;      // server time
input int    InpFridayCloseMin = 0;
input group "-- [8] Consecutive SL --"
input bool   InpUseConsecSL    = true;
input int    InpMaxConsecSL    = 2;

input group "=== GENERAL ==="
input int    InpMagicNumber = 20261223;
input int    InpSlippage    = 300;     // in _Point, not index points
input bool   InpShowPanel   = true;
input bool   InpAlerts      = true;

struct PartialTPTracker
{
   ulong  ticket;
   double entryPrice;
   double riskDist;
   double sl;
   double tp;
   double initialLots;
   bool   isSell;
   bool   tp1Closed;
   bool   tp2Closed;
   bool   beApplied;
   int    retry;
};
struct TrailState { ulong ticket; double entryPrice; double initialRisk; };
struct Signal     { bool valid; bool buy; double sl; double tp; string tag; };

PartialTPTracker g_ptp[];
TrailState       g_trails[];

int      g_atr = INVALID_HANDLE;
long     g_magic = 0;          // one magic per session so M5 and M1 never touch each other's trades
datetime g_lastBar = 0;
bool     g_isAsia = true;

double   g_top = 0, g_bot = 0;
long     g_rangeKey = -1;
int      g_upBars = -1, g_dnBars = -1;
bool     g_upPulled = false, g_dnPulled = false;
double   g_upExtreme = 0, g_dnExtreme = 0;

ENUM_STOP_TYPE g_stopType = STOP_NONE;
string   g_stopReason = "";
bool     g_profitLocked = false;
bool     g_fridayClosed = false;
double   g_base = 0, g_dayEq = 0, g_monthEq = 0, g_eqBase = 0;
int      g_dayStamp = 0, g_monthStamp = 0;
int      g_dayTrades = 0, g_consecSL = 0;
datetime g_cooldownUntil = 0;
string   g_cooldownReason = "";
ulong    g_openPosId = 0;
bool     g_baseOk = false;
string   g_status = "init";
string   g_lastTrade = "-";

//+------------------------------------------------------------------+
//| Time                                                              |
//+------------------------------------------------------------------+
datetime NthSunday(int year, int month, int nth)
{
   MqlDateTime d; ZeroMemory(d);
   d.year = year; d.mon = month; d.day = 1;
   datetime first = StructToTime(d);
   MqlDateTime f; TimeToStruct(first, f);
   int offset = (7 - f.day_of_week) % 7;
   return first + (offset + 7 * (nth - 1)) * 86400;
}

bool IsUSDST(datetime t)
{
   MqlDateTime d; TimeToStruct(t, d);
   return t >= NthSunday(d.year, 3, 2) && t < NthSunday(d.year, 11, 1);
}

datetime ToUTC(datetime server)
{
   int off = InpServerGMTWinter + ((InpServerUSDST && IsUSDST(server)) ? 1 : 0);
   return server - off * 3600;
}

datetime ToCT(datetime server)
{
   datetime utc = ToUTC(server);
   return utc - (IsUSDST(utc) ? 5 : 6) * 3600;
}

int MinuteOfDay(datetime t) { MqlDateTime d; TimeToStruct(t, d); return d.hour * 60 + d.min; }
int HHMM(int v)             { return (v / 100) * 60 + v % 100; }

bool InTradeWindow(datetime server)
{
   if(g_isAsia)
   {
      int m = MinuteOfDay(ToUTC(server) + 7 * 3600);   // Bangkok
      return m >= HHMM(InpAsiaStart) && m < HHMM(InpAsiaEnd);
   }
   int m = MinuteOfDay(ToCT(server));
   return m >= HHMM(InpNYStart) && m < HHMM(InpNYEnd);
}

// Tail of the previous session: NY for Asia, London for NY (Chicago time)
bool InRangeTail(datetime server)
{
   int m = MinuteOfDay(ToCT(server));
   if(g_isAsia) return m >= 13 * 60 && m < 16 * 60;
   return m >= 5 * 60 + 30 && m < 8 * 60 + 30;
}

bool MustBeFlat()
{
   int m = MinuteOfDay(ToCT(TimeCurrent()));
   if(g_isAsia) return m >= 22 * 60 || m < 17 * 60;
   return m >= 15 * 60 || m < 8 * 60;
}

//+------------------------------------------------------------------+
//| Range = last swing of the previous session, from M5 pivots        |
//+------------------------------------------------------------------+
bool IsPivot(const MqlRates &r[], int i, int len, bool isHigh)
{
   for(int k = 1; k <= len; k++)
   {
      if(isHigh  && (r[i].high <= r[i-k].high || r[i].high < r[i+k].high)) return false;
      if(!isHigh && (r[i].low  >= r[i-k].low  || r[i].low  > r[i+k].low))  return false;
   }
   return true;
}

// false = M5 data not ready, try again on the next bar
bool BuildRange(datetime windowStart)
{
   g_top = 0; g_bot = 0;
   MqlRates r[]; ArraySetAsSeries(r, true);
   int n = CopyRates(_Symbol, PERIOD_M5, 1, 1500, r);   // r[0] = last closed M5 bar
   if(n < 100) return false;

   double highs[], lows[];
   datetime newest = 0;
   for(int i = InpPivotLen; i < n - InpPivotLen; i++)
   {
      // only pivots already confirmed when the window opened
      if(r[i-InpPivotLen].time + 300 > windowStart) continue;
      if(!InRangeTail(r[i].time)) continue;
      // one session tail only; 80 hours covers the weekend gap
      if(newest == 0 && windowStart - r[i].time > 80 * 3600) return true;
      if(newest != 0 && newest - r[i].time > 12 * 3600) break;

      bool ph = IsPivot(r, i, InpPivotLen, true);
      bool pl = IsPivot(r, i, InpPivotLen, false);
      if((ph || pl) && newest == 0) newest = r[i].time;
      if(ph) { int s = ArraySize(highs); ArrayResize(highs, s + 1); highs[s] = r[i].high; }
      if(pl) { int s = ArraySize(lows);  ArrayResize(lows,  s + 1); lows[s]  = r[i].low;  }
   }

   int nH = ArraySize(highs), nL = ArraySize(lows);
   if(nH == 0 || nL == 0) return true;
   double t = highs[0], b = lows[0];
   // widen to earlier swings until the box is tall enough
   for(int k = 1; t - b < InpMinHeight && k < MathMax(nH, nL); k++)
   {
      if(k < nH) t = MathMax(t, highs[k]);
      if(k < nL) b = MathMin(b, lows[k]);
   }
   if(t - b < InpMinHeight) return true;
   g_top = t; g_bot = b;
   PrintFormat("[Range] top=%.2f bottom=%.2f", g_top, g_bot);
   return true;
}

//+------------------------------------------------------------------+
//| Signals from the last closed bar                                  |
//+------------------------------------------------------------------+
void LastTwoPivots(const MqlRates &r[], int n, bool isHigh, double &p1, double &p2)
{
   p1 = 0; p2 = 0;
   for(int i = 3; i < MathMin(n - 3, 60); i++)     // recent swings only
   {
      if(!IsPivot(r, i, 3, isHigh)) continue;
      double v = isHigh ? r[i].high : r[i].low;
      if(p1 == 0) p1 = v;
      else { p2 = v; return; }
   }
}

void SetSignal(Signal &s, bool buy, double sl, double tp, string tag)
{
   s.valid = true; s.buy = buy; s.sl = sl; s.tp = tp; s.tag = tag;
}

// Evaluates the closed bar at 'shift' (1 = last closed bar)
Signal CheckSignal(int shift)
{
   Signal s; s.valid = false; s.buy = false; s.sl = 0; s.tp = 0; s.tag = "";

   MqlRates r[]; ArraySetAsSeries(r, true);
   int n = CopyRates(_Symbol, _Period, shift, 250, r);   // r[0] = bar at shift
   double atr[];
   if(n < 20 || CopyBuffer(g_atr, 0, shift, 1, atr) != 1) return s;
   if(g_top <= 0 || !InTradeWindow(r[0].time)) return s;

   MqlRates c = r[0], p = r[1];
   double height = g_top - g_bot, mid = (g_top + g_bot) / 2.0;
   double rng  = c.high - c.low;
   double body = MathAbs(c.close - c.open);
   double lowWick = MathMin(c.open, c.close) - c.low;
   double upWick  = c.high - MathMax(c.open, c.close);
   bool green = c.close > c.open, red = c.close < c.open;
   bool big = rng > 0 && rng >= InpMinAtr * atr[0];

   bool bullPin = green && c.low < p.low   && lowWick >= InpWickPct * rng;
   bool bearPin = red   && c.high > p.high && upWick  >= InpWickPct * rng;
   bool bullFollow = green && p.close < p.open && c.close > p.high && body >= InpBodyPct * rng;
   bool bearFollow = red   && p.close > p.open && c.close < p.low  && body >= InpBodyPct * rng;
   bool bullOk = big && (bullPin || bullFollow);
   bool bearOk = big && (bearPin || bearFollow);

   // --- A: body breaks out, pullback, confirm
   bool aLong = false, aShort = false;
   if(g_upBars >= 0)
   {
      g_upBars++;
      if(red) g_upPulled = true;
      if(g_upPulled) g_upExtreme = (g_upExtreme == 0) ? c.low : MathMin(g_upExtreme, c.low);
      if(c.close < mid || g_upBars > InpMaxWait) g_upBars = -1;
      else if(g_upPulled && bullOk) { aLong = true; g_upBars = -1; }
   }
   else if(green && c.close > g_top && p.close <= g_top)
   { g_upBars = 0; g_upPulled = false; g_upExtreme = 0; }

   if(g_dnBars >= 0)
   {
      g_dnBars++;
      if(green) g_dnPulled = true;
      if(g_dnPulled) g_dnExtreme = MathMax(g_dnExtreme, c.high);
      if(c.close > mid || g_dnBars > InpMaxWait) g_dnBars = -1;
      else if(g_dnPulled && bearOk) { aShort = true; g_dnBars = -1; }
   }
   else if(red && c.close < g_bot && p.close >= g_bot)
   { g_dnBars = 0; g_dnPulled = false; g_dnExtreme = 0; }

   if(InpUseSetupA && aLong)  { SetSignal(s, true,  g_upExtreme - InpSL_Buffer, g_top + height, "A"); return s; }
   if(InpUseSetupA && aShort) { SetSignal(s, false, g_dnExtreme + InpSL_Buffer, g_bot - height, "A"); return s; }

   // --- B: sweep of a range edge, close back inside
   if(InpUseSetupB && big && bearPin && c.high >= g_top && c.close < g_top)
   { SetSignal(s, false, c.high + InpSL_Buffer, g_bot, "B"); return s; }
   if(InpUseSetupB && big && bullPin && c.low <= g_bot && c.close > g_bot)
   { SetSignal(s, true, c.low - InpSL_Buffer, g_top, "B"); return s; }

   double h1, h2, l1, l2;
   LastTwoPivots(r, n, true,  h1, h2);
   LastTwoPivots(r, n, false, l1, l2);

   // --- B: LH/EQH near the top, HL/EQL near the bottom, inside the range
   if(InpUseSetupB && bearOk && h2 > 0 && c.close < g_top && c.close > mid &&
      h1 <= g_top && h1 >= g_top - InpEdgeZone * height &&
      (h1 <= h2 + InpEqTol || MathMax(c.high, p.high) >= g_top - InpEdgeZone * height) && MathMax(c.high, p.high) <= h1 + InpEqTol)
   { SetSignal(s, false, MathMax(h1, MathMax(c.high, p.high)) + InpSL_Buffer, g_bot, "B"); return s; }
   if(InpUseSetupB && bullOk && l2 > 0 && c.close > g_bot && c.close < mid &&
      l1 >= g_bot && l1 <= g_bot + InpEdgeZone * height &&
      (l1 >= l2 - InpEqTol || MathMin(c.low, p.low) <= g_bot + InpEdgeZone * height) && MathMin(c.low, p.low) >= l1 - InpEqTol)
   { SetSignal(s, true, MathMin(l1, MathMin(c.low, p.low)) - InpSL_Buffer, g_top, "B"); return s; }

   // --- C: lower high formed above the range / higher low formed below it
   if(InpUseSetupC)
   {
      if(bearOk && c.low > g_top && h2 > g_top && h1 > g_top && h1 < h2 && MathMax(c.high, p.high) <= h2)
      { SetSignal(s, false, MathMax(c.high, p.high) + InpSL_Buffer, g_bot, "C"); return s; }
      if(bullOk && c.high < g_bot && l2 > 0 && l2 < g_bot && l1 < g_bot && l1 > l2 && MathMin(c.low, p.low) >= l2)
      { SetSignal(s, true, MathMin(c.low, p.low) - InpSL_Buffer, g_top, "C"); return s; }
   }
   return s;
}

// Builds the box once per window and replays earlier window bars, so a late
// start or restart ends in the same state as running from the window open
void UpdateRange()
{
   MqlRates r[]; ArraySetAsSeries(r, true);
   if(CopyRates(_Symbol, _Period, 0, 250, r) < 2) return;
   if(!InTradeWindow(r[0].time)) return;
   int first = 0;
   while(first + 1 < ArraySize(r) && InTradeWindow(r[first + 1].time) && r[first].time - r[first + 1].time < 3600) first++;
   datetime start = r[first].time;
   long key = (long)(ToCT(start) / 86400);
   if(key == g_rangeKey) return;
   if(BarsCalculated(g_atr) < ArraySize(r)) { g_top = 0; g_bot = 0; g_lastBar = 0; return; }   // ATR not ready: retry
   g_upBars = -1; g_dnBars = -1;
   if(!BuildRange(start)) { g_lastBar = 0; return; }
   g_rangeKey = key;
   for(int shift = first; shift >= 2; shift--) CheckSignal(shift);
}

//+------------------------------------------------------------------+
//| Positions and orders                                              |
//+------------------------------------------------------------------+
ulong FindPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(g_posInfo.SelectByIndex(i) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == g_magic)
         return g_posInfo.Ticket();
   return 0;
}

void CloseAllNow(string reason)
{
   if(FindPosition() == 0) return;
   Print("CloseAll: ", reason);
   for(int i = PositionsTotal() - 1; i >= 0; i--)
      if(g_posInfo.SelectByIndex(i) && g_posInfo.Symbol() == _Symbol && g_posInfo.Magic() == g_magic)
         g_trade.PositionClose(g_posInfo.Ticket());
}

double RoundToTick(double price)
{
   double tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tick > 0) price = MathRound(price / tick) * tick;
   return NormalizeDouble(price, _Digits);
}

double NormalizeLots(double lots)
{
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double mx   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0) step = 0.01;
   return NormalizeDouble(MathMin(mx, MathFloor(lots / step + 1e-9) * step), 2);
}

// Returns 0 when the smallest lot would risk more than allowed
double CalcAutoLot(bool buy, double entry, double sl)
{
   double lots = InpFixedLot;
   if(InpUseRiskMgmt)
   {
      double loss = 0;
      if(!OrderCalcProfit(buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL, _Symbol, 1.0, entry, sl, loss) || loss >= 0) return 0;
      lots = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPercent / 100.0 / MathAbs(loss);
   }
   lots = NormalizeLots(lots);
   return lots < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN) ? 0 : lots;
}

void Register(ulong ticket, double entry, double sl, double tp, double lots, bool isSell)
{
   int n = ArraySize(g_ptp); ArrayResize(g_ptp, n + 1);
   g_ptp[n].ticket = ticket; g_ptp[n].entryPrice = entry; g_ptp[n].riskDist = MathAbs(entry - sl);
   g_ptp[n].sl = sl; g_ptp[n].tp = tp; g_ptp[n].initialLots = lots; g_ptp[n].isSell = isSell;
   g_ptp[n].tp1Closed = false; g_ptp[n].tp2Closed = false; g_ptp[n].beApplied = false; g_ptp[n].retry = 0;

   int m = ArraySize(g_trails); ArrayResize(g_trails, m + 1);
   g_trails[m].ticket = ticket; g_trails[m].entryPrice = entry; g_trails[m].initialRisk = MathAbs(entry - sl);
}

// Initial risk, lots and TP progress of the open trade, for restarts
void SaveTracker(int i)
{
   GVSaveS("tkt",  (double)g_ptp[i].ticket);
   GVSaveS("risk", g_ptp[i].riskDist);
   GVSaveS("lots", g_ptp[i].initialLots);
   GVSaveS("tp1",  g_ptp[i].tp1Closed);
   GVSaveS("tp2",  g_ptp[i].tp2Closed);
}

void EvaluateEntries(const Signal &s)
{
   if(g_profitLocked) return;
   if(!s.valid || FindPosition() != 0) return;
   if(InpUseCooldown && TimeCurrent() < g_cooldownUntil) return;
   if((s.buy && !InpAllowBuy) || (!s.buy && !InpAllowSell)) return;

   g_symbol.RefreshRates();
   double price = s.buy ? g_symbol.Ask() : g_symbol.Bid();
   int dir = s.buy ? 1 : -1;
   double sl = (InpSLMode == SL_FIXED) ? price - dir * InpSL_Points : s.sl;
   // chart bars are bid prices, a sell stop triggers on ask
   if(!s.buy && InpSLMode == SL_STRUCTURE) sl += g_symbol.Ask() - g_symbol.Bid();
   double risk = dir * (price - sl);
   if(risk < InpSL_MinPts || risk > InpSL_MaxPts)
   { g_status = "skip: stop size " + DoubleToString(risk, 1); return; }

   double tp = (InpTPMode == TP_RR) ? price + dir * risk * InpTP3_RR : s.tp;
   double reward = dir * (tp - price);
   if(reward / risk < InpMinRR) { g_status = "skip: RR " + DoubleToString(reward / risk, 2); return; }

   double minStop = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(risk < minStop || reward < minStop) return;

   sl = RoundToTick(sl);
   tp = RoundToTick(tp);
   double lots = CalcAutoLot(s.buy, price, sl);
   if(lots <= 0) { g_status = "skip: min lot exceeds risk"; return; }

   string comment = "SRS_" + s.tag;
   bool sent = s.buy ? g_trade.Buy(lots, _Symbol, 0, sl, tp, comment)
                     : g_trade.Sell(lots, _Symbol, 0, sl, tp, comment);
   uint rc = g_trade.ResultRetcode();
   if(!sent || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_DONE_PARTIAL && rc != TRADE_RETCODE_PLACED))
   { g_status = "order fail: " + g_trade.ResultRetcodeDescription(); return; }

   ulong ticket = FindPosition();
   if(ticket == 0) ticket = g_trade.ResultOrder();
   if(PositionSelectByTicket(ticket))
   { price = PositionGetDouble(POSITION_PRICE_OPEN); lots = PositionGetDouble(POSITION_VOLUME); }
   Register(ticket, price, sl, tp, lots, !s.buy);
   g_openPosId = ticket;
   SaveTracker(ArraySize(g_ptp) - 1);
   g_dayTrades++;
   g_lastTrade = StringFormat("%s %s @ %.2f SL %.2f TP %.2f lot %.2f",
                              s.tag, s.buy ? "BUY" : "SELL", price, sl, tp, lots);
   g_status = "entered";
   if(InpUseCooldown) SetCooldownMinutes(InpCooldownTP_Min, "ENTRY");
   if(InpAlerts) Alert(_Symbol, " ", g_lastTrade);
}

//+------------------------------------------------------------------+
//| Exit management                                                   |
//+------------------------------------------------------------------+
void CleanupTrackers()
{
   for(int i = ArraySize(g_ptp) - 1; i >= 0; i--)
      if(!PositionSelectByTicket(g_ptp[i].ticket)) ArrayRemove(g_ptp, i, 1);
   for(int i = ArraySize(g_trails) - 1; i >= 0; i--)
      if(!PositionSelectByTicket(g_trails[i].ticket)) ArrayRemove(g_trails, i, 1);
}

void CheckSLTPGuard()
{
   for(int i = 0; i < ArraySize(g_ptp); i++)
   {
      if(!PositionSelectByTicket(g_ptp[i].ticket)) continue;
      double sl = PositionGetDouble(POSITION_SL), tp = PositionGetDouble(POSITION_TP);
      if(sl != 0 && tp != 0) continue;
      bool expired = TimeCurrent() - (datetime)PositionGetInteger(POSITION_TIME) > InpSLTP_WindowSec;
      if(expired || g_ptp[i].retry >= InpSLTP_MaxRetry)
      {
         if(sl == 0) g_trade.PositionClose(g_ptp[i].ticket);   // never run without a stop
         continue;
      }
      g_ptp[i].retry++;
      if(g_trade.PositionModify(g_ptp[i].ticket, sl != 0 ? sl : g_ptp[i].sl, tp != 0 ? tp : g_ptp[i].tp))
         Print("SL/TP restored #", g_ptp[i].ticket);
      else if(g_ptp[i].retry >= InpSLTP_MaxRetry)
         Alert("SL/TP still missing #", g_ptp[i].ticket);
   }
}

void ManageTrailing()
{
   for(int i = 0; i < ArraySize(g_trails); i++)
   {
      if(!PositionSelectByTicket(g_trails[i].ticket)) continue;
      bool buy = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
      int dir = buy ? 1 : -1;
      double price = SymbolInfoDouble(_Symbol, buy ? SYMBOL_BID : SYMBOL_ASK);
      double risk = g_trails[i].initialRisk;
      if(dir * (price - g_trails[i].entryPrice) < InpTrailActivateRR * risk) continue;
      double newSL = RoundToTick(price - dir * InpTrailLockRR * risk);
      double curSL = PositionGetDouble(POSITION_SL);
      if(curSL != 0 && dir * (newSL - curSL) <= _Point) continue;
      g_trade.PositionModify(g_trails[i].ticket, newSL, PositionGetDouble(POSITION_TP));
   }
}

// Breakeven once TP1 distance is reached, with or without partial closes
void ManageBreakeven()
{
   for(int i = 0; i < ArraySize(g_ptp); i++)
   {
      if(g_ptp[i].beApplied || !PositionSelectByTicket(g_ptp[i].ticket)) continue;
      int dir = g_ptp[i].isSell ? -1 : 1;
      double price = SymbolInfoDouble(_Symbol, g_ptp[i].isSell ? SYMBOL_ASK : SYMBOL_BID);
      if(dir * (price - g_ptp[i].entryPrice) < g_ptp[i].riskDist * InpTP1_RR) continue;
      double be = RoundToTick(g_ptp[i].entryPrice - dir * InpBE_Buffer);
      if(dir * (be - PositionGetDouble(POSITION_SL)) <= 0 ||
         g_trade.PositionModify(g_ptp[i].ticket, be, PositionGetDouble(POSITION_TP)))
         g_ptp[i].beApplied = true;
   }
}

// TP1 / TP2 close a share; the final target closes everything left
void ManagePartialTPs()
{
   for(int i = 0; i < ArraySize(g_ptp); i++)
   {
      if(!PositionSelectByTicket(g_ptp[i].ticket)) continue;
      int dir = g_ptp[i].isSell ? -1 : 1;
      double price = SymbolInfoDouble(_Symbol, g_ptp[i].isSell ? SYMBOL_ASK : SYMBOL_BID);
      double gain = dir * (price - g_ptp[i].entryPrice);
      double risk = g_ptp[i].riskDist;
      double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);

      if(g_ptp[i].tp > 0 && dir * (price - g_ptp[i].tp) >= 0) { g_trade.PositionClose(g_ptp[i].ticket); continue; }

      if(!g_ptp[i].tp1Closed && gain >= risk * InpTP1_RR)
      {
         double v = NormalizeLots(g_ptp[i].initialLots * InpTP1_Pct / 100.0);
         if(v < vmin || g_trade.PositionClosePartial(g_ptp[i].ticket, v))
         {
            g_ptp[i].tp1Closed = true;
            SaveTracker(i);
         }
      }
      else if(g_ptp[i].tp1Closed && !g_ptp[i].tp2Closed && gain >= risk * InpTP2_RR)
      {
         double v = NormalizeLots(g_ptp[i].initialLots * InpTP2_Pct / 100.0);
         if(v < vmin || g_trade.PositionClosePartial(g_ptp[i].ticket, v)) { g_ptp[i].tp2Closed = true; SaveTracker(i); }
      }
   }
}

//+------------------------------------------------------------------+
//| Cooldown and closed-trade handling                                |
//+------------------------------------------------------------------+
void SetCooldownMinutes(int minutes, string reason)
{
   datetime until = TimeCurrent() + minutes * 60;
   if(until <= g_cooldownUntil) return;
   g_cooldownUntil = until;
   g_cooldownReason = reason;
   GVSaveS("cooldown", (double)until);
}

void CheckTradeClose()
{
   if(g_openPosId == 0 || PositionSelectByTicket(g_openPosId)) return;
   if(!HistorySelectByPosition(g_openPosId)) return;
   double pnl = 0; bool closed = false;
   for(int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong tk = HistoryDealGetTicket(i);
      pnl += HistoryDealGetDouble(tk, DEAL_PROFIT) + HistoryDealGetDouble(tk, DEAL_SWAP)
           + HistoryDealGetDouble(tk, DEAL_COMMISSION);
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(tk, DEAL_ENTRY) == DEAL_ENTRY_OUT) closed = true;
   }
   if(!closed) return;
   g_openPosId = 0;
   GVSaveS("tkt", 0);

   if(InpUseCooldown)
      SetCooldownMinutes(pnl >= 0 ? InpCooldownTP_Min : InpCooldownSL_Min, pnl >= 0 ? "TP" : "SL");

   // [8] consecutive losses: cooldown only, never stops the day
   if(pnl >= 0) { g_consecSL = 0; GVSaveS("consecSL", 0); return; }
   g_consecSL++;
   if(InpUseConsecSL && g_consecSL >= InpMaxConsecSL)
   {
      SetCooldownMinutes(InpConsecSL_Cooldown, "ConsecSL");
      g_consecSL = 0;
   }
   GVSaveS("consecSL", g_consecSL);
}

//+------------------------------------------------------------------+
//| Guards, with state that survives a restart                        |
//+------------------------------------------------------------------+
string GVName(string key)
{
   return "SRS_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "_" + IntegerToString(InpMagicNumber) + "_" + key;
}
void   GVSave(string key, double v) { GlobalVariableSet(GVName(key), v); GlobalVariablesFlush(); }
double GVLoad(string key, double def) { return GlobalVariableCheck(GVName(key)) ? GlobalVariableGet(GVName(key)) : def; }
// per-session keys (the guard keys above are shared by both charts)
string SKey(string key) { return key + (g_isAsia ? "_A" : "_N"); }
void   GVSaveS(string key, double v) { GVSave(SKey(key), v); }
double GVLoadS(string key, double def) { return GVLoad(SKey(key), def); }

// Picks up a stop or lock set by the other chart
void SyncShared()
{
   if(GVLoad("perm", 0) > 0 && g_stopType != STOP_PERMANENT) { g_stopType = STOP_PERMANENT; g_stopReason = "Max DD (shared)"; }
   else if(g_stopType == STOP_NONE && g_dayStamp > 0 && (int)GVLoad("waitDay", 0) == g_dayStamp)
   { g_stopType = STOP_WAIT_DAY; g_stopReason = "daily stop (shared)"; }
   if((int)GVLoad("monthStamp", 0) == g_monthStamp && GVLoad("locked", 0) > 0) g_profitLocked = true;
}

int CountTodayEntries(datetime dayStart)
{
   if(!HistorySelect(dayStart, TimeCurrent() + 60)) return 0;
   int c = 0;
   for(int i = 0; i < HistoryDealsTotal(); i++)
   {
      ulong tk = HistoryDealGetTicket(i);
      if(HistoryDealGetString(tk, DEAL_SYMBOL) == _Symbol &&
         (HistoryDealGetInteger(tk, DEAL_MAGIC) == InpMagicNumber ||
          HistoryDealGetInteger(tk, DEAL_MAGIC) == InpMagicNumber + 1) &&
         (ENUM_DEAL_ENTRY)HistoryDealGetInteger(tk, DEAL_ENTRY) == DEAL_ENTRY_IN) c++;
   }
   return c;
}

void CheckDayRollover()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(eq <= 0 || bal <= 0) return;
   MqlDateTime d; TimeToStruct(TimeCurrent(), d);
   int day = d.year * 10000 + d.mon * 100 + d.day;
   int month = d.year * 100 + d.mon;
   if(TimeCurrent() <= 0 || day < (int)GVLoad("dayStamp", 0)) return;   // server clock not ready
   bool newDay = day != g_dayStamp;

   if(month != g_monthStamp)
   {
      // the other chart may already have opened this month
      if((int)GVLoad("monthStamp", 0) == month)
      { g_monthEq = GVLoad("monthEq", eq); g_profitLocked = GVLoad("locked", 0) > 0; }
      else
      { g_monthEq = eq; g_profitLocked = false; GVSave("locked", 0); }
      g_monthStamp = month;
      GVSave("monthEq", g_monthEq); GVSave("monthStamp", month);
   }
   if(newDay)
   {
      if((int)GVLoad("dayStamp", 0) == day) g_dayEq = GVLoad("dayEq", eq);
      else { g_dayEq = eq; GVSave("waitDay", 0); }
      // this chart's loss streak and cooldown belong to one day
      if((int)GVLoadS("day", 0) != day)
      { GVSaveS("consecSL", 0); GVSaveS("cooldown", 0); GVSaveS("day", day); }
      g_dayStamp = day; g_eqBase = eq;
      g_consecSL = (int)GVLoadS("consecSL", 0); g_cooldownUntil = (datetime)GVLoadS("cooldown", 0);
      g_fridayClosed = false;
      if(g_stopType == STOP_WAIT_DAY) { g_stopType = STOP_NONE; g_stopReason = ""; }
      d.hour = 0; d.min = 0; d.sec = 0;
      g_dayTrades = CountTodayEntries(StructToTime(d));
      // MT5 drops global variables unused for 4 weeks, so rewrite them daily
      // data first, stamp last: the other chart trusts data once it sees the stamp
      GVSave("dayEq", g_dayEq); GVSave("dayStamp", day);
      GVSave("monthEq", g_monthEq); GVSave("locked", g_profitLocked); GVSave("monthStamp", g_monthStamp);
      if(g_stopType == STOP_PERMANENT) GVSave("perm", 1);
   }
}

void SetWaitDay(string reason)
{
   if(g_stopType != STOP_NONE) return;
   g_stopType = STOP_WAIT_DAY; g_stopReason = reason;
   GVSave("waitDay", g_dayStamp);
   Print("WAIT NEXT DAY: ", reason);
   if(InpAlerts) Alert("Stopped for today: ", reason);
}

void SetPermanentStop(string reason)
{
   if(g_stopType != STOP_PERMANENT)
   {
      Print("PERMANENT STOP: ", reason);
      if(InpAlerts) Alert("PERMANENT STOP: ", reason);
   }
   g_stopType = STOP_PERMANENT; g_stopReason = reason;
   GVSave("perm", 1);
   CloseAllNow(reason);
}

// Runs every tick; day and month results include floating P/L
// The balance can read 0 right after a terminal start, so test it on ticks
bool BaseIsValid()
{
   if(g_baseOk) return true;
   double bal = AccountInfoDouble(ACCOUNT_BALANCE);
   if(bal <= 0) return false;
   if(bal < g_base * 0.8 || bal > g_base * 1.5)
   { g_status = "BLOCKED: set InpStartBalance to this account's starting balance"; return false; }
   g_baseOk = true;
   return true;
}

void CheckAllGuards()
{
   if(!BaseIsValid()) return;
   if(g_stopType == STOP_PERMANENT) { CloseAllNow("permanent stop"); return; }
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double dayPct   = (eq - g_dayEq)   / g_base * 100.0;
   double monthPct = (eq - g_monthEq) / g_base * 100.0;

   if(InpUseProfitLock && !g_profitLocked && monthPct >= InpProfitLock_Pct)   // [2b]
   { g_profitLocked = true; GVSave("locked", 1); Print("Monthly profit locked"); }
   if(InpUseMaxDD && (g_base - eq) / g_base * 100.0 >= InpMaxDD_Pct)          // [3b]
   { SetPermanentStop("Max DD"); return; }
   if(g_stopType == STOP_WAIT_DAY) { CloseAllNow(g_stopReason); return; }
   if(InpUseDailyDD && dayPct <= -InpDailyDD_Pct)                             // [3]
   { SetWaitDay("Daily DD"); CloseAllNow("Daily DD"); return; }
   if(InpUseDailyProfit && dayPct >= InpDailyProfit_Pct)                      // [2]
   { SetWaitDay("Daily profit target"); CloseAllNow("Daily profit target"); return; }
   // [1] blocks new entries only; the open trade keeps running (see OnTick)

   if(InpUseEquityDD && g_eqBase > 0 && FindPosition() != 0 &&                // [6]
      (g_eqBase - eq) / g_eqBase * 100.0 >= InpEquityDD_Pct)
   { CloseAllNow("Equity DD"); if(FindPosition() == 0) g_eqBase = AccountInfoDouble(ACCOUNT_EQUITY); }
}

void CheckFridayClose()                                                        // [7]
{
   MqlDateTime d; TimeToStruct(TimeCurrent(), d);
   g_fridayClosed = d.day_of_week == 5 &&
                    d.hour * 60 + d.min >= InpFridayCloseHr * 60 + InpFridayCloseMin;
   if(g_fridayClosed) CloseAllNow("Friday close");
}

//+------------------------------------------------------------------+
//| Panel                                                             |
//+------------------------------------------------------------------+
string Flag(bool on) { return on ? "on " : "off "; }

void DrawPanel()
{
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double base = g_base > 0 ? g_base : eq;
   string p = "";
   p += "SessionRangeSwing EA | " + _Symbol + " | " + (g_isAsia ? "ASIA (M5)" : "NY (M1)") + "\n";
   p += "Window: " + (InTradeWindow(TimeCurrent()) ? "OPEN" : "closed") + "\n";
   p += "Range: " + (g_top > 0 ? DoubleToString(g_bot, 2) + " - " + DoubleToString(g_top, 2) : "none") + "\n";
   p += "Equity: " + DoubleToString(eq, 2) + "\n";
   p += "[1] Trades " + Flag(InpUseMaxTrades) + IntegerToString(g_dayTrades) + "/" + IntegerToString(InpMaxTradesDay) + "\n";
   p += "[2] Day result " + Flag(InpUseDailyProfit) + DoubleToString((eq - g_dayEq) / base * 100.0, 2)
        + "% (target " + DoubleToString(InpDailyProfit_Pct, 2) + "%)\n";
   p += "[2b] Month " + Flag(InpUseProfitLock) + DoubleToString((eq - g_monthEq) / base * 100.0, 2)
        + "% / " + DoubleToString(InpProfitLock_Pct, 2) + "% " + (g_profitLocked ? "LOCKED" : "") + "\n";
   p += "[3] Daily DD " + Flag(InpUseDailyDD) + DoubleToString(InpDailyDD_Pct, 2) + "%\n";
   p += "[3b] Max DD " + Flag(InpUseMaxDD) + DoubleToString(MathMax(0.0, (base - eq) / base * 100.0), 2)
        + "% / " + DoubleToString(InpMaxDD_Pct, 2) + "%\n";
   p += "[6] Equity DD " + Flag(InpUseEquityDD) + DoubleToString(InpEquityDD_Pct, 2) + "%\n";
   p += "[7] Friday " + Flag(InpUseFridayClose) + (g_fridayClosed ? "CLOSED" : "") + "\n";
   p += "[8] Consec SL " + Flag(InpUseConsecSL) + IntegerToString(g_consecSL) + "/" + IntegerToString(InpMaxConsecSL) + "\n";
   p += "Cooldown " + Flag(InpUseCooldown) + "TP " + IntegerToString(InpCooldownTP_Min) + " / SL "
        + IntegerToString(InpCooldownSL_Min) + " / ConsecSL " + IntegerToString(InpConsecSL_Cooldown) + " min\n";
   p += "Cooldown now: " + (TimeCurrent() < g_cooldownUntil
        ? IntegerToString((long)(g_cooldownUntil - TimeCurrent())) + "s " + g_cooldownReason : "none") + "\n";
   p += "Last: " + g_lastTrade + "\n";
   p += "Status: " + (g_stopType != STOP_NONE ? "STOP - " + g_stopReason : g_status);
   Comment(p);
}

// Re-attaches to a trade this EA is not tracking (restart, late position sync)
void Reattach()
{
   ulong tk = FindPosition();
   if(tk == 0 || !PositionSelectByTicket(tk)) return;
   double sl = PositionGetDouble(POSITION_SL);
   double open = PositionGetDouble(POSITION_PRICE_OPEN);
   bool isSell = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_SELL;
   if(sl == 0) { CloseAllNow("open trade without a stop"); return; }   // retried next tick
   g_openPosId = tk;
   Register(tk, open, sl, PositionGetDouble(POSITION_TP), PositionGetDouble(POSITION_VOLUME), isSell);
   if((ulong)GVLoadS("tkt", 0) != tk) return;
   int i = ArraySize(g_ptp) - 1;
   g_ptp[i].riskDist    = GVLoadS("risk", g_ptp[i].riskDist);
   g_ptp[i].initialLots = GVLoadS("lots", g_ptp[i].initialLots);
   g_ptp[i].tp1Closed   = GVLoadS("tp1", 0) > 0;
   g_ptp[i].tp2Closed   = GVLoadS("tp2", 0) > 0;
   g_trails[ArraySize(g_trails) - 1].initialRisk = g_ptp[i].riskDist;
}

//+------------------------------------------------------------------+
int OnInit()
{
   if(_Period != PERIOD_M5 && _Period != PERIOD_M1)
   { Alert("Attach to M5 (Asia) or M1 (NY)"); return INIT_FAILED; }
   if(InpTP1_Pct <= 0 || InpTP2_Pct <= 0 || InpTP1_Pct + InpTP2_Pct >= 100.0)
   { Alert("TP1_Pct and TP2_Pct must be > 0 and total < 100"); return INIT_FAILED; }
   if(InpUseProfitLock && InpUseDailyProfit && InpProfitLock_Pct <= InpDailyProfit_Pct)
   { Alert("ProfitLock must be greater than DailyProfit"); return INIT_FAILED; }
   if(InpSL_MinPts >= InpSL_MaxPts || InpSL_Points < InpSL_MinPts || InpSL_Points > InpSL_MaxPts)
   { Alert("SL_Points must be inside [SL_MinPts, SL_MaxPts]"); return INIT_FAILED; }
   if(InpPivotLen < 1 || !g_symbol.Name(_Symbol)) return INIT_FAILED;

   g_isAsia = (_Period == PERIOD_M5);
   g_magic = InpMagicNumber + (g_isAsia ? 0 : 1);
   g_atr = iATR(_Symbol, _Period, 14);
   if(g_atr == INVALID_HANDLE) return INIT_FAILED;

   g_trade.SetExpertMagicNumber(g_magic);
   g_trade.SetDeviationInPoints(InpSlippage);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.LogLevel(LOG_LEVEL_ERRORS);

   // each tester run starts clean
   if(MQLInfoInteger(MQL_TESTER)) GlobalVariablesDeleteAll(GVName(""));

   g_base         = InpStartBalance;
   if(g_base <= 0) { Alert("InpStartBalance must be > 0"); return INIT_FAILED; }
   // a corrected start balance clears a stop that was saved with the wrong one
   if(GVLoad("base", g_base) != g_base) { GVSave("perm", 0); GVSave("waitDay", 0); }
   GVSave("base", g_base);
   g_baseOk = false;
   g_dayStamp     = (int)GVLoad("dayStamp", 0);
   g_dayEq        = GVLoad("dayEq", 0);
   g_monthStamp   = (int)GVLoad("monthStamp", 0);
   g_monthEq      = GVLoad("monthEq", 0);
   g_profitLocked = GVLoad("locked", 0) > 0;
   g_eqBase       = AccountInfoDouble(ACCOUNT_EQUITY);
   if(GVLoad("perm", 0) > 0) { g_stopType = STOP_PERMANENT; g_stopReason = "Max DD (saved)"; }
   else if(g_dayStamp > 0 && (int)GVLoad("waitDay", 0) == g_dayStamp) { g_stopType = STOP_WAIT_DAY; g_stopReason = "saved"; }
   g_consecSL      = (int)GVLoadS("consecSL", 0);
   g_cooldownUntil = (datetime)GVLoadS("cooldown", 0);
   g_dayStamp = 0;                                  // force a reload through the rollover
   CheckDayRollover();
   SyncShared();

   datetime today = TimeCurrent() - TimeCurrent() % 86400;
   g_dayTrades = CountTodayEntries(today);

   // a trade that closed while the terminal was off is counted on the first tick
   g_openPosId = (ulong)GVLoadS("tkt", 0);
   // the first tick builds the range and replays; a stale bar is never traded
   g_lastBar = 0;
   Print("=== SessionRangeSwing EA v1.0 ===");
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(g_atr != INVALID_HANDLE) IndicatorRelease(g_atr);
   Comment("");
}

void OnTick()
{
   CheckDayRollover();
   SyncShared();
   // trade count includes the other chart
   g_dayTrades = CountTodayEntries(TimeCurrent() - TimeCurrent() % 86400);
   if(InpUseFridayClose) CheckFridayClose();
   CheckAllGuards();
   if(MustBeFlat()) CloseAllNow("session end");

   CleanupTrackers();
   if(InpUseSLTPGuard) CheckSLTPGuard();
   if(InpUseTrailing)  ManageTrailing();
   if(InpUsePartialTP) ManagePartialTPs();
   if(InpMoveToBreakeven) ManageBreakeven();
   CheckTradeClose();
   if(ArraySize(g_ptp) == 0 && FindPosition() != 0) Reattach();

   datetime bar = (datetime)SeriesInfoInteger(_Symbol, _Period, SERIES_LASTBAR_DATE);
   if(bar != g_lastBar)
   {
      bool fresh = TimeCurrent() - bar <= 15;   // act only near the bar open
      if(g_lastBar != 0 && bar - g_lastBar > PeriodSeconds()) g_rangeKey = -1;   // bars missed: rebuild
      g_lastBar = bar;
      UpdateRange();
      Signal s = CheckSignal(1);  // always run so the breakout state stays current
      bool maxed = InpUseMaxTrades && g_dayTrades >= InpMaxTradesDay;
      if(fresh && g_baseOk && g_stopType == STOP_NONE && !g_fridayClosed && !maxed && !MustBeFlat())
         EvaluateEntries(s);
   }
   if(InpShowPanel) DrawPanel();
}

double OnTester()
{
   double net    = TesterStatistics(STAT_PROFIT);
   double gp     = TesterStatistics(STAT_GROSS_PROFIT);
   double gl     = MathAbs(TesterStatistics(STAT_GROSS_LOSS));
   double dd     = TesterStatistics(STAT_EQUITY_DDREL_PERCENT);
   double trades = TesterStatistics(STAT_TRADES);
   double won    = TesterStatistics(STAT_PROFIT_TRADES);
   if(trades < 20 || net <= 0 || gl <= 0 || dd >= 25.0) return 0;
   double pf = gp / gl; if(pf < 1.0) return 0;
   double rf = dd > 0 ? net / dd : net;
   return rf * pf * MathMax(0.5, 1.0 + (won / trades - 0.40)) * MathExp(-3.0 * dd / 100.0);
}
//+------------------------------------------------------------------+
