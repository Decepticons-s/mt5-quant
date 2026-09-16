import os

from AlgorithmImports import *


def data_path(*parts):
    """LEAN 容器内的数据目录（自定义数据必须用绝对路径，相对路径会找不到文件）。"""
    try:
        base = Globals.DataFolder
    except NameError:
        base = "/Lean/Data"
    return os.path.join(base, *parts)


class Mt5Bar(PythonData):
    """MT5 导出的 K 线 CSV（列: time,open,high,low,close,tick_volume,spread,real_volume）。

    数据文件放 <工作区>/data/mt5/XAUUSD_H1.csv（由 python/research/export_mt5_history.py 生成）。
    时间列是券商服务器时间，这里原样使用（未做时区换算）。
    """

    def GetSource(self, config, date, is_live_mode):
        return SubscriptionDataSource(
            data_path("mt5", "XAUUSD_H1_long.csv"),
            SubscriptionTransportMedium.LocalFile,
            FileFormat.Csv,
        )

    def Reader(self, config, line, date, is_live_mode):
        if not line or line.startswith("time"):
            return None
        parts = line.split(",")
        if len(parts) < 7:
            return None
        bar = Mt5Bar()
        bar.Symbol = config.Symbol
        bar.Time = datetime.strptime(parts[0], "%Y-%m-%d %H:%M:%S")
        bar.EndTime = bar.Time + timedelta(hours=1)
        bar.Value = float(parts[4])
        bar["open"] = float(parts[1])
        bar["high"] = float(parts[2])
        bar["low"] = float(parts[3])
        bar["close"] = float(parts[4])
        bar["tick_volume"] = float(parts[5])
        bar["spread"] = float(parts[6])
        return bar
