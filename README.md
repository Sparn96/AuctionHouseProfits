# Auction House Profits: WoW Forever add-on

Source for the `AuctionHouseProfits` add-on. The folder players install is
[`AuctionHouseProfits/`](AuctionHouseProfits/README.md), which also has the
player-facing description.

## Layout

| Path | What it is |
| --- | --- |
| `AuctionHouseProfits/` | The add-on, exactly as it ships. TOC load order is authoritative. |
| `AuctionHouseProfits/Snipe.lua`, `SnipePanel.lua` | Vendor sniper: full scan, live checks, one-press buying (protected calls run only from the Buy button or key bindings in `Bindings.xml`). |
| `AuctionHouseProfits/Earnings.lua` | What the add-on has made you, from the per-day ledger in `Data.lua` (`ledger`, kept for good). |
| `AuctionHouseProfits/Libs/SomethingNeedDoing/` | Vendored framework, pinned by `UPSTREAM.json`. Don't edit; update from upstream. |
| `tests/model_test.lua` | Pure math tests. |
| `tests/runtime_test.lua` | Loads the whole add-on against a WoW mock and drives merchant, window, AH tab and price-check flows. |
| `tests/snd_wow.lua` | WoW boundary mock from SomethingNeedDoing v0.5.2, extended in `runtime_test.lua`. |
| `tools/check.sh` | Syntax check, tests, then package. |
| `media/logo.png` | CurseForge project logo (source: `media/logo.svg.html`). |
| `tools/package.py` | Verifies versions and pinned hashes, builds `dist/AuctionHouseProfits-<version>.zip`. |

## Develop

```sh
LUA=/path/to/lua5.1 LUAC=/path/to/luac5.1 sh tools/check.sh
```

To try it in game, copy or symlink `AuctionHouseProfits/` into the WoW: Forever
`Interface/AddOns/` folder and restart the client. A `/reload` isn't enough for a
newly added add-on.

The mock tests prove wiring and math, not rendering, taint or exact layout. Check those in game.

## Market prices, spreads and craft planning

Open **Profits → Markets**, or type `/ahp markets` from anywhere. The gold budget starts at 5g and is saved per character. Open **Details** for timing, price history, budget and refresh controls. On the Profits tab, hover over either house card to see its deposit, margin and ROI. Use **Scan here** at either house to update the selected item, or every input and output of the selected recipe. **Refresh view** reranks the list.

- In **Profits**, search by partial item name, ID or item link. Press Enter to open the first match, including items you no longer own. **My sales** lists recent sold items and revenue after auction fees. Open the mailbox so Profits can read completed seller invoices. Refunded deposits are excluded from revenue. An unknown cost still allows the addon to show revenue. Profit requires a cost basis. Mail collected before any addon recorded the sale cannot be reconstructed from asking prices.
- **Markets** ranks positive Alliance/Blackwater resale spreads per unit within budget. Search any item or select an Auctionator shopping list. Each house shows the current unit ask, median hourly ask, premium or discount, inferred sales and quote age. Enter any listing price in copper to compare it with both houses. A 15% discount flags a buy candidate and a 15% premium flags a potential sale when there is recent demand. A route uses the lower of the destination ask and historical median, rounded to a postable price, then subtracts the destination cut and purchase price. Verify the listing in game before buying.
- **Recipes** searches across professions and ranks actionable crafts by estimated margin per craft. The detail compares buying each reagent, selling owned reagents raw, and selling the complete output after the destination house cut. It honors reagent counts and output yield. Public cheapest asks are unit estimates. Local order books can cost a batch across several price levels. Vendor purchase prices are eligible for sourcing. A service without a tradeable output can be costed and scheduled. Open your own profession book, select **My learned recipes**, and click **Read profession** for the **My learned recipes** filter. To enter a missing recipe, use `/ahp recipe Cooking | My recipe | 12345x2 | 111x3,222x1` with actual item IDs. An output of `0x1` represents a service.
- **Schedule** saves each job, batch size, due time and progress for your character. Choose **Schedule…** on a recipe, enter the batch count and local due time, then click **Schedule**. Select a saved job to update it, advance from buying through crafting and listing, or remove it. Scheduling also requests deeper timing data for its inputs and output.
- **Auctionator** supplies cached vendor purchase costs, item price history, posting history and shopping-list search terms. Imported vendor prices already reflect the price seen and receive no additional reputation discount. Merchant observations take precedence. Vendor payout is displayed separately. Unknown payouts remain unknown. The optional private Auctionator import makes item histories, vendor costs, lists and postings available after disabling Auctionator. Its Lua file belongs only in your local market-data companion. Personal postings are asking prices. Daily Auctionator prices retain their original pooled-house provenance.

### Which items move

Open **Profits → Markets**. The list defaults to profitable flips ranked by the destination’s movement grade, then by profit per unit. Use the dropdown above the list to rank all items on **Alliance** or **Blackwater** independently, or to sort flips by profit alone. **Recipes** grades the output at the suggested selling house and shows both houses’ movement and batch margins.

| Grade | Inferred units sold in 24h | Units sold / average units listed | Share of observed hours with sales |
| --- | ---: | ---: | ---: |
| A · Fast | ≥24 | ≥1× | ≥½ |
| B · Steady | ≥6 | ≥¼× | ≥¼ |
| C · Slow | Positive sales below one or more B thresholds | | |
| D · Quiet | Zero measured sales | | |
| ? · Unrated | Stale snapshot, fewer than 12 observed hours, or missing evidence | | |

A and B require all three conditions. Grades describe the house-wide market at prevailing prices. Your price, competition and stack size affect whether your listing sells. For items with hourly history, the detail also reports days with sales and median units per covered day across the last seven complete UTC dates. At least three dates with 18 measured hours each are required. A batch larger than the destination’s observed 24-hour volume gets a warning.

On Auctionator’s **Auction** tooltip line, the coin amount is Auctionator’s own price. Blue shows the latest faction unit ask relative to that house’s typical price. Yellow shows the same comparison for Blackwater. A minus sign means below typical. Each letter is the house’s movement grade. A dash means there is no fresh ask or baseline, and a question mark means activity is unrated. Baselines use the base item ID.

Profits records completed Auctionator full scans (browse and replicate) for the identified house where the scan began. The newest house-specific full scan, individual search, or public quote supplies the ask. A full scan contributes asking prices and listed quantities. Movement grades still require measured market activity. Older Auctionator daily prices remain pooled.

### Refresh the public market data

Run `python3 tools/market_refresh.py` in this checkout and use `/reload` in WoW. On the first run the updater can discover a single Steam Forever install, or pass the path to `_forever_/Interface/AddOns`. Restart the client if the newly installed **Auction House Profits Market Data** companion does not appear. Public prices are scoped to US Normal Alliance and Blackwater. The recipe catalog and local house scans also work without the companion. The updater uses Python 3.10+ with a system timezone database.

Select **Details → Track timing** on any item or recipe. A reload or logout writes the watchlist for the updater. Use `--recipe "Solid Sharpening Stone"` or `--item 7912` to seed timing directly. The updater caches the two full market overviews for an hour and the recipe catalog for a week. For archived public item histories, pass `--history /path/to/forever-us-normal.sqlite3`; the updater remembers the file. It derives baselines and timing windows for archived items with current coverage, then fetches seven days for tracked items still lacking coverage.

For a local Auctionator import, use Lua 5.1 with `tools/import_auctionator.lua` and supply, in order, your WoW-written Auctionator SavedVariables file, the installed Auctionator `Libs/LibCBOR/LibCBOR.lua`, the destination `AuctionHouseProfitsMarkets/PrivateAuctionator.lua`, the source pool (such as `PvE Alliance`), and the matching Profits region/ruleset/faction key (such as `1/PvE/Alliance`). The importer reads ordinary item IDs and keeps asking prices and posted quantities separate from sales. Public refreshes preserve this private file.

Where the archive has at least seven complete trading days, the market detail also shows the median daily low and the median of the daily market valuations, with the number of observed days. [Data by Umbral Market](https://umbralmarket.com/forever) and [MarketGhoul](https://marketghoul.com/).

The baseline is a median of at least eight sampled asks. The SQLite archive can supply both hourly observations and coarser base-item price samples. Only a series with observed sales contributes to selling windows. Standard market feeds cover up to 24 hours, tracked histories up to seven days, and archives up to 30 days. Buy windows compare median asks and sell windows compare inferred sales per observed hour in four-hour blocks in the selected timezone (Pacific by default). A block needs at least eight observations across three dates and a second qualified block for comparison. The planner suppresses tied or insufficient timing signals. Ranked routes require quotes no more than two hours old and positive inferred sales with at least eight observed flow hours. Estimates exclude travel and forfeited deposits. Supply, realized selling price and fill time can change. [Market data and methodology](https://auctionhouse.tk.gg/data/)

## Auctionator history and auction houses

Select an item in **Profits → Auctionator daily** to see the low and high of the cheapest listings Auctionator observed each day and the largest quantity listed. Use **Older** for previous days. **Local scans** shows the price and volume history for the current house.

This fork keeps new Profits scans by region, ruleset and auction house. It recognizes Blackwater auctioneers, including Quickcoin, and the known auction house maps. If the house is unidentified, use `/ahp house neutral` or `/ahp house faction` while the auction house is open. The choice lasts for that visit. Each profit card uses that house's saved listings, or your explicit asking price when set. Old Profits scans and Auctionator daily records have no house tag.

### Optional historical house hints for US Normal Alliance

With Python 3.10+, run the following to build the companion addon. Set the output to your client’s AddOns directory and use the timezone of the computer that recorded your Auctionator scans.

```sh
python3 tools/stone_history.py "/path/to/_forever_/Interface/AddOns" --timezone America/Los_Angeles
```

The tool reads 30 days of public hourly asking prices for blacksmithing stones. It can also take item IDs after the output path, before the timezone option. Re-run it to refresh the reference and reload the game UI. A newly added companion may require a client restart to appear in the AddOns list.

**A?** or **B?** beside a daily low or high means only Alliance or only Blackwater had that exact asking price in the available hourly snapshots on that Auctionator day. Both markets must have listings in at least four common hourly windows. A locally matched visit can supply a more specific hint for the same item, day and price. Use `--visits FILE` for a JSON array of `time` (Unix seconds), `item` (ID), `price` (unit copper) and `house` (Alliance or Blackwater). These hints survive subsequent public-data refreshes. A/B? indicates evidence for both. Prices can change between snapshots, extrema may come from different scans, and a blank means unresolved. These hints are for reading the history and never set a posting price or contribute to estimated sales. [Public hourly market data](https://auctionhouse.tk.gg/data/)

## Release

Releases are automatic from an annotated tag on `main`:

1. Bump `## Version` in the TOC and `VERSION` in `Core.lua`, and add a matching `## x.y.z` section to `CHANGELOG.md`.
2. Merge to `main`, then tag and push:
   ```sh
   git tag -a v0.1.1 -m "Auction House Profits 0.1.1"
   git push origin v0.1.1
   ```
3. **Release addon** runs the tests and builds the zip. It publishes a GitHub Release, then uploads
   the same zip to CurseForge for WoW Forever 1.60.1. `vX.Y.Z-alpha.N` and `-beta.N` tags upload as
   alpha and beta files.

CurseForge project: [Auction House Profits (1801565)](https://authors.curseforge.com/#/projects/1801565/files).
Uploads need `## X-Curse-Project-ID` in the TOC and the `CF_API_TOKEN` repository secret
(CurseForge → Author Settings → API Tokens). If either is missing, the
GitHub Release still publishes and the workflow warns that CurseForge was skipped. After fixing
it, re-run **Release addon** with the same tag.

A `curseforge-upload-pending.json` asset on a GitHub Release means an upload started but wasn't
confirmed. Check the project's files on CurseForge before deleting that asset and retrying. This
stops a re-run from uploading the same version twice. The upload API only confirms CurseForge
accepted the file; moderation approval shows on the author dashboard.
