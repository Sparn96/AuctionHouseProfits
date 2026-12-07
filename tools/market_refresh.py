"""Refresh the WoW Forever market and profession planner companion."""
import argparse
from collections import defaultdict
from datetime import datetime
import json
import math
import os
import re
import sqlite3
from itertools import groupby
from pathlib import Path
from statistics import median
import tempfile
import time
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

ROOT = "https://auctionhouse.tk.gg/api/"
HOUSES = {"faction": "us-2-111", "neutral": "us-2-117"}


def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        f.write(data.encode())
    os.replace(f.name, path)


def fetch(cache, endpoint, ttl):
    path = cache / (endpoint.replace("/", "_").replace("?", "_") + ".json")
    if path.exists() and time.time() - path.stat().st_mtime < ttl:
        return json.loads(path.read_bytes())
    with urlopen(Request(ROOT + endpoint, headers={"User-Agent": "WoW-Forever-AuctionHouseProfits"}), timeout=40) as response:
        data = response.read().decode()
    result = json.loads(data)
    atomic(path, data)
    return result


def lua(value):
    if value is None:
        return "nil"
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, (int, float)):
        if not math.isfinite(value):
            raise ValueError("Non-finite number")
        return str(value)
    if isinstance(value, list):
        return "{" + ",".join(lua(v) for v in value) + "}"
    return "{\n" + ",\n".join(f"[{lua(k)}]={lua(v)}" for k, v in value.items()) + "\n}"


def catalog(data):
    # A recipe ID identifies a process; multiple recipes may produce the same item.
    return {"recipes": {r["id"]: [r["name"], r["prof"], r["item"] or 0, r["qty"], r["r"]]
                        for r in data["recipes"]},
            "names": {int(k): x["name"] for k, x in data["items"].items() if x.get("name")},
            "sellback": {int(k): x["sell"] for k, x in data["items"].items() if x.get("sell") is not None},
            "vendors": {int(k): v for k, v in data["vendor"].items() if v > 0}}


def windows(series, zone):
    bins = defaultdict(list)
    for ts, ask, sold in zip(series["t"], series["ask"], series["sold"], strict=True):
        dt = datetime.fromtimestamp(ts / 1000, zone)
        bins[dt.hour // 4].append((dt.date(), ask, sold))
    def candidates(column, measure):
        result = []
        for slot, rows in bins.items():
            values = [(r[0], r[column]) for r in rows if r[column] is not None and
                      (column == 2 or r[column] > 0)]
            if len({d for d, v in values}) >= 3 and len(values) >= 8:
                result.append((measure([v for d, v in values]), slot))
        return result
    buy = candidates(1, median)
    sell = candidates(2, lambda v: sum(v) / len(v))
    def best(rows, pick):
        if len(rows) < 2 or min(rows)[0] == max(rows)[0]:
            return None
        value, slot = pick(rows)
        return slot * 4 if sum(v == value for v, _ in rows) == 1 else None
    return best(buy, min), best(sell, max)


def reference(series, zone):
    prices = [p for p in series["ask"] if p and p > 0]
    buy, sell = windows(series, zone)
    days = len({datetime.fromtimestamp(t / 1000, zone).date() for t in series["t"]})
    return (round(median(prices)) if len(prices) >= 8 else None, len(prices), buy, sell, days, sum(v is not None for v in series["sold"]))


def archive_references(path, market, end, zone):
    if not path:
        return {}
    result = {}
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True) as db:
        def series_by_item(query):
            rows = db.execute(query, (market, end - 30 * 86400000, end))
            for ident, group in groupby(rows, key=lambda r: r[0]):
                series = {"t": [], "ask": [], "sold": []}
                for _, timestamp, ask, sold in group:
                    series["t"].append(timestamp)
                    series["ask"].append(ask)
                    series["sold"].append(sold)
                if series["t"][-1] >= end - 86400000:
                    yield ident, reference(series, zone)

        result.update(series_by_item(
            "SELECT item_id,t,ask,sold FROM hourly WHERE market=? AND t BETWEEN ? AND ? ORDER BY item_id,t"))
        bulk = db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='bulk_quotes'").fetchone()
        if bulk:
            # Variant listings have their own keys. Only compare a plain item with itself.
            for ident, summary in series_by_item(
                    "SELECT item_id,t,ask,NULL FROM bulk_quotes WHERE market=? AND t BETWEEN ? AND ? "
                    "AND item_key=CAST(item_id AS TEXT) ORDER BY item_id,t"):
                previous = result.get(ident)
                if summary[0] is not None and (not previous or (summary[4], summary[1]) > (previous[4], previous[1])):
                    mid, count, buy, _, days, _ = summary
                    result[ident] = mid, count, buy, previous[3] if previous else None, days, previous[5] if previous else 0
    return result


def daily_references(path, market, end):
    if not path:
        return {}
    result = {}
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True) as db:
        if not db.execute("SELECT 1 FROM sqlite_master WHERE name='umbral_daily'").fetchone():
            return {}
        # Exclude the partial current UTC day.
        closed = end // 86400000 * 86400000
        rows = db.execute("SELECT item_id,low,market_price FROM umbral_daily WHERE market=? AND d>=? AND d<? "
                          "ORDER BY item_id,d", (market, closed - 90 * 86400000, closed))
        for ident, group in groupby(rows, key=lambda r: r[0]):
            pairs = [(low, value) for _, low, value in group if low and low > 0 and value and value > 0]
            if len(pairs) >= 7:
                result[ident] = [round(median(x[0] for x in pairs)), round(median(x[1] for x in pairs)), len(pairs)]
    return result


def sales_week(observations, end):
    day = 86400000
    closed = end // day
    by_day = defaultdict(list)
    for timestamp, sold in observations:
        date = timestamp // day
        if closed - 7 <= date < closed and sold is not None:
            by_day[date].append(sold)
    totals = [sum(hours) for hours in by_day.values() if len(hours) >= 18]
    if len(totals) >= 3:
        return [sum(total > 0 for total in totals), len(totals), median(totals)]


def archived_sales_weeks(path, market, end):
    if not path:
        return {}
    closed = end // 86400000 * 86400000
    with sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True) as db:
        rows = db.execute("SELECT item_id,t,sold FROM hourly WHERE market=? AND t>=? AND t<? "
                          "ORDER BY item_id,t", (market, closed - 7*86400000, closed))
        result = {}
        for ident, group in groupby(rows, key=lambda row: row[0]):
            week = sales_week(((t, sold) for _, t, sold in group), end)
            if week:
                result[ident] = week
        return result


def summarize(data, refs, daily, weeks):
    fields = data["f"]
    result = {}
    for item in data["items"]:
        ident = item["id"]
        m = dict(zip(fields, item["o"], strict=True))
        prices = [p for p in item["s"] if p and p > 0]
        fallback = (round(median(prices)) if len(prices) >= 8 else None, len(prices), None, None, 1, 0)
        historical = refs.get(ident)
        typical, samples, buy, sell, days, _ = historical if historical and historical[0] else fallback
        volumes = item.get("v") or []
        observed = [v for v in volumes if v is not None]
        active = sum(v > 0 for v in observed)
        if not observed or sum(observed) != m["vol24"] or active > (m["flowHours"] or 0):
            active = None
        result[ident] = [item.get("name"), m["ask"], m["listed"], typical, samples, m["vol24"],
                         m["flowHours"], buy, sell, days, item.get("sell"), *daily.get(ident, [None]*3),
                         m.get("avgListed24"), active, *weeks.get(ident, [])]
    return {"stamp": data["t"] // 1000, "items": result}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("addons", type=Path, nargs="?", help="WoW Forever Interface/AddOns directory")
    p.add_argument("--item", type=int, action="append", default=[], help="load seven-day timing for this ID; repeatable")
    p.add_argument("--recipe", action="append", default=[], help="load timing for recipe ID or exact name and its inputs")
    p.add_argument("--history", type=Path, help="optional two-house SQLite archive containing hourly market/item_id/t/ask/sold")
    p.add_argument("--timezone", default="America/Los_Angeles")
    p.add_argument("--cache", type=Path, default=Path.home() / ".cache" / "auctionhouseprofits")
    p.add_argument("--export-catalog", type=Path, help="also regenerate the bundled Recipes.lua")
    args = p.parse_args()
    config_path = args.cache / "locations.json"
    config = json.loads(config_path.read_text()) if config_path.exists() else {}
    if args.addons is None:
        if config.get("addons"):
            args.addons = Path(config["addons"])
        else:
            steam = Path.home() / ".local/share/Steam/steamapps/compatdata"
            found = list(steam.glob("*/pfx/drive_c/Program Files (x86)/World of Warcraft/_forever_/Interface/AddOns"))
            if len(found) != 1:
                p.error("Pass your WoW Forever Interface/AddOns directory on the first run.")
            args.addons = found[0]
    if not args.history and config.get("history") and Path(config["history"]).is_file():
        args.history = Path(config["history"])
    data = catalog(fetch(args.cache, "recipes", 7 * 86400))
    if args.export_catalog:
        atomic(args.export_catalog, "-- Generated from auctionhouse.tk.gg/api/recipes\nlocal _, ns = ...\nns.RecipeCatalog = " + lua(data) + "\n")
    watch = args.cache / "timing-items.json"
    ids = set(json.loads(watch.read_text()) if watch.exists() else []) | set(args.item)
    # Only the planner's explicit timing watchlist, never execute SavedVariables.
    accounts = args.addons.parent.parent / "WTF" / "Account"
    for saved in accounts.glob("*/SavedVariables/AuctionHouseProfits.lua"):
        block = re.search(rb"(?m)^AuctionHouseProfitsTimingItems\s*=\s*\{([^}]*)}", saved.read_bytes())
        if block:
            ids.update(int(k) for k in re.findall(rb"\[(\d+)\]\s*=\s*true", block[1]))
    for value in args.recipe:
        matches = [r for i, r in data["recipes"].items() if str(i) == value or r[0].casefold() == value.casefold()]
        if not matches:
            p.error("Unknown recipe: " + value)
        for _, _, product, _, reagents in matches:
            if product:
                ids.add(product)
            ids.update(i for i, n in reagents)
    zone = ZoneInfo(args.timezone)
    houses = {}
    for house, key in HOUSES.items():
        overview = fetch(args.cache, "m/" + key, 3600)
        if overview["house"]["key"] != key:
            raise ValueError("Unexpected market")
        refs = archive_references(args.history, key, overview["t"], zone)
        weeks = archived_sales_weeks(args.history, key, overview["t"])
        for ident in sorted(ids):
            if ident not in refs or refs[ident][1] < 48 or refs[ident][4] < 4 or refs[ident][5] < 48:
                endpoint = f"m/{key}/item/{ident}?hours=168"
                series = fetch(args.cache, endpoint, 3600)["series"]
                if series["t"] and series["t"][-1] >= overview["t"] - 86400000:
                    if ident not in weeks:
                        week = sales_week(zip(series["t"], series["sold"], strict=True), overview["t"])
                        if week:
                            weeks[ident] = week
                    fetched = reference(series, zone)
                    existing = refs.get(ident)
                    if existing and existing[0] and existing[4] > fetched[4]:
                        refs[ident] = (*existing[:3], fetched[3], existing[4], fetched[5])
                    else:
                        refs[ident] = fetched
        houses[house] = summarize(overview, refs, daily_references(args.history, key, overview["t"]), weeks)
    dst = args.addons / "AuctionHouseProfitsMarkets"
    atomic(dst / "Markets.lua", "AuctionHouseProfitsMarkets = " + lua({
        "market": "1/PvE/Alliance", "timezone": args.timezone, "houses": houses, "catalog": data}) + "\n")
    if not (dst / "PrivateAuctionator.lua").exists():
        atomic(dst / "PrivateAuctionator.lua", "-- Optional local Auctionator import.\n")
    atomic(dst / "AuctionHouseProfitsMarkets.toc", "## Interface: 16001\n## Title: Auction House Profits Market Data\n## Notes: Data by Umbral Market (https://umbralmarket.com/forever), MarketGhoul and auctionhouse.tk.gg\nMarkets.lua\nPrivateAuctionator.lua\n")
    atomic(watch, json.dumps(sorted(ids)))
    atomic(config_path, json.dumps({"addons": str(args.addons.resolve()),
                                   "history": str(args.history.resolve()) if args.history else None}))
    print(f"Updated {dst} with {len(data['recipes'])} recipes, {len(ids)} tracked timing items")


if __name__ == "__main__":
    main()
