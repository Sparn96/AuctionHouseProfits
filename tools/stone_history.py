"""Build optional US Normal Alliance/Blackwater hourly ask references for the Profits tab."""
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path
from time import sleep
from urllib.request import Request, urlopen
from zoneinfo import ZoneInfo

HOUSES = {"Alliance": "us-2-111", "Blackwater": "us-2-117"}
STONES = [2835, 2836, 2838, 7912, 12365, 3470, 3478, 3486, 7966, 12644,
          2862, 2863, 2871, 7964, 12404, 3239, 3240, 3241, 7965, 12643,
          18262, 211845, 234004]


def observations(item, house, epoch, through):
    url = f"https://auctionhouse.tk.gg/api/m/{HOUSES[house]}/item/{item}?hours=720"
    req = Request(url, headers={"User-Agent": "AuctionHouseProfits stone history"})
    with urlopen(req, timeout=35) as response:
        data = json.load(response)
    if data["house"]["key"] != HOUSES[house]:
        raise ValueError("Unexpected market in response")
    seen = {}
    for ms, ask in zip(data["series"]["t"], data["series"]["ask"], strict=True):
        if ms / 1000 > through or not ask or ask <= 0:
            continue
        day = int((ms / 1000 - epoch) // 86400)
        hours, prices = seen.setdefault(day, (set(), set()))
        hours.add(ms // 3600000)
        prices.add(int(ask))
    return seen


def write_visits(folder, epoch, path):
    # Keep local visit evidence separate so refreshing public prices preserves it.
    file = folder / "VisitHints.lua"
    if path is None:
        if not file.exists():
            file.write_text("-- No local visit hints.\n")
        return
    hints = {}
    for row in json.loads(path.read_text()):
        day = (int(row["time"]) - epoch) // 86400
        item, price = int(row["item"]), int(row["price"])
        if item <= 0 or price <= 0:
            raise ValueError("Expected a positive item ID and price in copper")
        flag = {"Alliance": 1, "Blackwater": 2}[row["house"]]
        prices = hints.setdefault(item, {}).setdefault(day, {})
        prices[price] = prices.get(price, 0) | flag
    lines = [f"if AuctionHouseProfitsReference.epoch == {epoch} then",
             "AuctionHouseProfitsReference.visitHints = {"]
    for item, days in sorted(hints.items()):
        lines.append(f"[{item}] = {{")
        for day, prices in sorted(days.items()):
            pairs = [f"[{p}]={f}" for p, f in sorted(prices.items())]
            lines.append(f"[{day}] = {{" + ",".join(pairs) + "},")
        lines.append("},")
    lines.extend(["}", "end"])
    temp = file.with_suffix(".tmp")
    temp.write_text("\n".join(lines) + "\n")
    temp.replace(file)


def build(out, zone, items, through, visits):
    epoch = int(datetime(2020, 1, 1, tzinfo=ZoneInfo(zone)).timestamp())
    lines = [f'AuctionHouseProfitsReference = {{ epoch = {epoch}, market = "1/PvE/Alliance", items = {{']
    for item in items:
        houses = {}
        for house in HOUSES:
            houses[house] = observations(item, house, epoch, through)
            sleep(0.25)
        lines.append(f"[{item}] = {{")
        for day in sorted(houses["Alliance"].keys() & houses["Blackwater"].keys()):
            a_hours, a_prices = houses["Alliance"][day]
            b_hours, b_prices = houses["Blackwater"][day]
            # Require several hours of listings in both markets. A missing house
            # or an isolated quote cannot distinguish them.
            if len(a_hours & b_hours) < 4:
                continue
            hints = []
            for flag, prices in ((1, a_prices - b_prices), (2, b_prices - a_prices)):
                hints.extend(f"[{price}]={flag}" for price in sorted(prices))
            lines.append(f"[{day}] = {{" + ",".join(hints) + "},")
        lines.append("},")
    lines.append("} }")
    folder = out / "AuctionHouseProfitsReference"
    folder.mkdir(parents=True, exist_ok=True)
    data = folder / "Reference.lua"
    tmp = data.with_suffix(".tmp")
    tmp.write_text("\n".join(lines) + "\n")
    tmp.replace(data)
    write_visits(folder, epoch, visits)
    (folder / "AuctionHouseProfitsReference.toc").write_text(
        "## Interface: 16001\n## Title: Auction House Profits |cffaaaaaa(Historical references)|r\n"
        "## Notes: US Normal hourly asking prices from auctionhouse.tk.gg.\nReference.lua\nVisitHints.lua\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="parent of AuctionHouseProfitsReference")
    parser.add_argument("--timezone", required=True, help="WoW client timezone, e.g. America/Los_Angeles")
    parser.add_argument("--through", type=int, default=int(datetime.now(timezone.utc).timestamp()),
                        help="ignore public snapshots after this Unix timestamp")
    parser.add_argument("items", type=int, nargs="*", help="item IDs (defaults to blacksmithing stones)")
    parser.add_argument("--visits", type=Path, help="optional local JSON observations with time, item, price and house")
    args = parser.parse_args()
    build(args.output, args.timezone, args.items or STONES, args.through, args.visits)
