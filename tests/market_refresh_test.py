"""Regression checks for price provenance, partial days and trading windows."""
import sqlite3
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from market_refresh import archive_references, daily_references, reference, summarize, sales_week


class MarketHistoryTest(unittest.TestCase):
    def test_activity_keeps_missing_hours_distinct_from_no_sales(self):
        fields = ["ask", "listed", "vol24", "flowHours", "avgListed24"]
        item = {"id": 7, "s": [], "v": [3, None, 0, 2], "o": [800, 10, 5, 3, 12]}
        data = {"t": 9000, "f": fields, "items": [item]}
        row = summarize(data, {}, {}, {7: [4, 6, 7.5]})["items"][7]
        self.assertEqual(row[11:], [None, None, None, 12, 2, 4, 6, 7.5])
        item["v"] = [None, 0]
        self.assertIsNone(summarize(data, {}, {}, {})["items"][7][15])

    def test_week_excludes_today_and_days_with_sparse_flow(self):
        day, hour = 86400000, 3600000
        rows = [(d*day+h*hour, sold) for d, hours, sold in
                [(2,24,100), (3,18,0), (4,18,1), (7,17,10), (9,24,2), (10,23,20)]
                for h in range(hours)]
        rows.append((7*day+17*hour,None))
        self.assertEqual(sales_week(rows,10*day+23*hour), [2,3,18])
        self.assertIsNone(sales_week(rows[:24],10*day))

    def test_windows_use_repeated_dates_and_observed_sales(self):
        zone = ZoneInfo("America/Los_Angeles")
        start = datetime(2026, 12, 1, tzinfo=zone)
        series = {"t": [], "ask": [], "sold": []}
        for hour in range(96):
            when = start + timedelta(hours=hour)
            series["t"].append(int(when.timestamp()*1000))
            series["ask"].append(30 if 4 <= when.hour < 8 else 50)
            series["sold"].append(9 if 16 <= when.hour < 20 else 1)
        self.assertEqual(reference(series, zone), (50, 96, 4, 16, 4, 96))
        series["sold"] = [None]*96
        self.assertIsNone(reference(series, zone)[3])
        for key in series:
            series[key] = series[key][:24]
        self.assertIsNone(reference(series, zone)[2])

    def test_archive_filters_market_variant_and_partial_day(self):
        day = 86400000
        end = int(datetime(2026, 12, 7, 12, tzinfo=timezone.utc).timestamp()*1000)
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)/"history.sqlite3"
            with sqlite3.connect(path) as conn:
                conn.executescript("""
                    CREATE TABLE hourly(market,item_id,t,ask,sold);
                    CREATE TABLE bulk_quotes(market,item_id,item_key,t,ask);
                    CREATE TABLE umbral_daily(market,item_id,d,low,market_price);
                """)
                for i in range(10):
                    t = end-i*3600000
                    conn.execute("INSERT INTO bulk_quotes VALUES('A',1,'1',?,100)", (t,))
                    conn.execute("INSERT INTO bulk_quotes VALUES('A',1,'1:variant',?,9000)", (t,))
                    conn.execute("INSERT INTO bulk_quotes VALUES('B',1,'1',?,8000)", (t,))
                for i in range(8):
                    conn.execute("INSERT INTO umbral_daily VALUES('A',1,?,?,?)",
                                 ((end//day-i)*day,1 if i==0 else 110,1 if i==0 else 160))
            ref = archive_references(path, "A", end, ZoneInfo("UTC"))[1]
            self.assertEqual((ref[0],ref[1],ref[3],ref[5]),(100,10,None,0))
            self.assertEqual(daily_references(path, "A", end), {1:[110,160,7]})


if __name__ == "__main__":
    unittest.main()
