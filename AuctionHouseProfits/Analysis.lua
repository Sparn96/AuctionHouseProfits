-- Turns recorded data + settings into numbers the views draw.
local _, ns = ...
local M, D, P, R = ns.Model, ns.Data, ns.Prices, ns.Merchant
local A = {}
ns.Analysis = A

local function readable(v) return not (issecretvalue and issecretvalue(v)) end

local function itemIDFromLink(text)
    local id = type(text) == "string" and text:match("item:(%d+)")
    return id and tonumber(id) or nil
end
A.ItemIDFromLink = itemIDFromLink

-- Item info requests we're waiting on, and IDs the client said don't exist.
A.requested, A.failed = {}, {}

-- Static info, preferring the live item cache over what we saved.
function A.Info(id)
    local saved = D:Item(id) or {}
    local live = not A.failed[id] and R.ItemInfo(id) or nil
    if not live and not A.failed[id] then A.requested[id] = true end
    local info = {}
    for k, v in pairs(saved) do info[k] = v end
    if live then for k, v in pairs(live) do info[k] = v end end
    info.id = id
    local catalog = AuctionHouseProfitsMarkets and AuctionHouseProfitsMarkets.catalog or ns.RecipeCatalog
    local feed=AuctionHouseProfitsMarkets
    local houses=feed and feed.market==P:MarketKey("faction") and feed.houses or {}
    local f=houses.faction and houses.faction.items[id]
    local b=houses.neutral and houses.neutral.items[id]
    info.name = info.name or catalog.names[id] or (f and f[1]) or (b and b[1]) or ("item:" .. id)
    if not M.Number(info.sellPrice) then
        info.sellPrice = catalog.sellback and catalog.sellback[id]
        if not info.sellPrice then
            local row = f or b
            info.sellPrice = row and row[11]
        end
    end
    info.sellKnown = M.Number(info.sellPrice)
    info.maxStack = M.Number(info.maxStack) and info.maxStack > 0 and info.maxStack or 1
    info.sellPrice = M.Number(info.sellPrice) and info.sellPrice or 0
    -- sellPrice still sets the AH deposit; vendorPays is what selling to one gets.
    info.vendorPays = M.VendorPays(id, info.sellPrice)
    return info
end

-- Game-computed deposit for a stack, when the AH is open. nil otherwise.
local function gameDeposit(id, durationIndex, quantity)
    if not P.ahOpen or not C_AuctionHouse or not C_AuctionHouse.CalculateCommodityDeposit then return nil end
    local ok, v = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, durationIndex, quantity)
    if ok and readable(v) and M.Number(v) and v > 0 then
        if C_AuctionHouse.SupportsCopperValues and not C_AuctionHouse.SupportsCopperValues() then
            v = math.ceil(v / 100) * 100 -- matches the Blizzard sell frame
        end
        return v
    end
end

-- The duration last picked on Blizzard's Sell page (a CVar), if enabled.
local function ahDuration(app)
    if not app:Get("durationFromAH") or not GetCVar then return nil end
    local ok, v = pcall(GetCVar, "auctionHouseDurationDropdown")
    v = ok and tonumber(v)
    return (v == 1 or v == 2 or v == 3) and v or nil
end
A.AHDuration = ahDuration

function A.BagCount(id)
    if C_Item and C_Item.GetItemCount then
        local ok, n = pcall(C_Item.GetItemCount, id, false, false, false)
        if ok and readable(n) and M.Number(n) then return n end
    end
    local n = 0
    if not C_Container or not C_Container.GetContainerNumSlots then return n end
    local last = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
    for bag = 0, last do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if type(info) == "table" and info.itemID == id then n = n + (M.Number(info.stackCount) and info.stackCount or 1) end
        end
    end
    return n
end

-- Every vendor seen selling an item, best first: cheapest at your standing
-- with each (as the game last reported it; the price may have been seen
-- before you ranked up), then the one you stand best with, then unlimited
-- stock, then the one seen most recently.
function A.Offers(rules, vendors)
    local list = {}
    for _, v in pairs(vendors or {}) do
        local current, seenAt = D:Standing(v.npc)
        local standing = current or v.reaction or 4
        local base = M.BaseUnitPrice(rules, v.price / v.qty, v.reaction or 4)
        list[#list + 1] = { vendor = v, standing = standing, standingTime = seenAt or v.time, base = base,
            cost = M.UnitCostAt(rules, base, standing) }
    end
    table.sort(list, function(a, b)
        if math.abs(a.cost - b.cost) > 1e-6 then return a.cost < b.cost end
        if a.standing ~= b.standing then return a.standing > b.standing end
        if (a.vendor.limited == true) ~= (b.vendor.limited == true) then return not a.vendor.limited end
        if (a.vendor.time or 0) ~= (b.vendor.time or 0) then return (a.vendor.time or 0) > (b.vendor.time or 0) end
        return (a.vendor.npc or "") < (b.vendor.npc or "")
    end)
    return list
end

-- Full analysis for one item.
function A.Item(app, id, now, marketContext)
    now = now or time()
    local rules = ns.Rules(app)
    local info = A.Info(id)
    local saved = D:Item(id)
    local plan = D:Plan(id)
    local offers = A.Offers(rules, D:Vendors(id))
    local pick = offers[1]
    local vendor = pick and pick.vendor

    local out = { id = id, info = info, rules = rules, vendor = vendor, offers = offers }
    if pick then
        out.observedUnit = vendor.price / vendor.qty
        out.baseUnit = pick.base
    end
    if not pick then out.referenceCost, out.costSource = R:ReferenceCost(id) end
    out.standing = pick and pick.standing or 4
    out.standingTime = pick and pick.standingTime
    out.costOverride = M.Number(plan.cost) and plan.cost or nil
    if out.costOverride then
        out.unitCost = out.costOverride
    elseif out.baseUnit then
        out.unitCost = M.UnitCostAt(rules, out.baseUnit, out.standing)
    else
        out.unitCost = out.referenceCost
    end

    out.stackSize = M.Number(plan.stackSize) and plan.stackSize >= 1 and math.floor(plan.stackSize) or info.maxStack
    out.stacks = M.Number(plan.stacks) and plan.stacks >= 1 and math.floor(plan.stacks) or app:Get("defaultStacks")
    out.duration = (plan.duration == 1 or plan.duration == 2 or plan.duration == 3) and plan.duration
        or ahDuration(app) or app:Get("duration")

    out.market = P:Resolve(id, info.link, app:Get("priceSource"), app:Get("scanFreshMinutes") * 60, now)
    out.prices = P:All(id, info.link, now)
    local scan = D:Scan(id)
    out.levels = scan and scan.levels and #scan.levels > 0 and scan.levels or nil
    out.levelsAge = out.levels and now - scan.time or nil
    out.listed = scan and scan.qty

    if marketContext then
        out.quotes = {}
        for _, house in ipairs(M.VENUES) do
            out.quotes[house] = ns.Market.Quote(marketContext, id, house)
        end
        local quote = out.quotes[P:ViewVenue()]
        if quote and quote.stamp and app:Get("priceSource") == "auto" and not (out.market and out.market.source == "manual") then
            out.market = quote and quote.ask and quote.fresh and {
                source = quote.source == "local scan" and "scan" or "house", label = "Market ask", price = quote.ask, age = now - quote.stamp,
            } or nil
            out.levels = quote and quote.fresh and quote.levels or nil
            out.levelsAge = out.levels and now - quote.stamp or nil
            out.listed = quote and quote.stock
        end
    end

    -- The price everything is evaluated at: yours, else 1c under the
    -- cheapest other seller, else the market price.
    local copper = ns.Post.CopperAllowed()
    out.undercut = M.Undercut(out.levels, copper)
    if M.Number(plan.price) and plan.price > 0 then
        out.price, out.priceKind = plan.price, "yours"
    elseif out.undercut then
        out.price, out.priceKind = out.undercut, "undercut"
    elseif out.market then
        out.price, out.priceKind = out.market.price, "market"
    end
    out.ahead = out.price and out.levels and M.AheadAt(out.levels, out.price) or nil
    out.history = D:History(id)
    out.activity = M.Activity(out.history, now, 7)
    out.listQty = out.stackSize * out.stacks
    out.paidUnit = D:PaidUnit(id)
    out.bagCount = A.BagCount(id)
    local sold, gross, profit, n, net = D:SalesFor(id, now - 7 * 86400)
    out.sales = n > 0 and { qty = sold, gross = gross, net=net, profit = profit, count = n } or nil

    local deposit = {
        faction = M.FormulaDeposit(rules, info.sellPrice, out.stackSize, out.duration, "faction"),
        neutral = M.FormulaDeposit(rules, info.sellPrice, out.stackSize, out.duration, "neutral"),
    }
    out.venue = P:ViewVenue()
    if P.venue and app:Get("useGameDeposit") then
        local g = gameDeposit(id, out.duration, out.stackSize)
        if g then
            deposit[P.venue] = g
            out.gameDepositVenue = P.venue
        end
    end
    out.deposit = deposit
    out.showNeutral = app:Get("showNeutral") or out.venue == "neutral" or (P.ahOpen and not out.venue)
    out.venuePrices = {}
    for _, venue in ipairs(M.VENUES) do
        local book = D:Scan(id, venue)
        local quote = out.quotes and out.quotes[venue]
        if out.priceKind == "yours" then
            out.venuePrices[venue] = out.price
        elseif quote then
            if quote.fresh and quote.ask then
                out.venuePrices[venue] = M.Undercut(quote.levels, copper) or quote.ask
            end
        elseif venue == out.venue and out.price then
            out.venuePrices[venue] = out.price
        elseif book and book.qty ~= 0 then
            out.venuePrices[venue] = M.Undercut(book.levels, copper) or book.price
        end
    end
    out.odds = M.Odds(app:Get("sellChance"), app:Get("maxListings"))

    if not out.unitCost then -- nothing to compare against yet
        out.positions = M.Positions(out.levels, nil, 13, copper)
        out.marketRows = M.MarketRows(out.levels, nil, out.price, out.listQty, 13, copper)
        return out
    end

    local function planFor(unitCost)
        return { stackSize = out.stackSize, stacks = out.stacks, unitCost = unitCost, vendorSellUnit = info.vendorPays,
            unsold = app:Get("unsold"), odds = out.odds, deposit = deposit, rules = rules }
    end
    out.plan = planFor(out.unitCost)
    local price = out.price
    out.positions = M.Positions(out.levels, out.plan, 13, copper)
    out.marketRows = M.MarketRows(out.levels, out.plan, price, out.listQty, 13, copper)
    for _, venue in ipairs(M.VENUES) do
        out[venue] = M.Evaluate(out.plan, venue, out.venuePrices[venue] or 0, true)
    end
    out.ladder = M.Ladder(out.plan, price)
    out.best = A.BestVenue(out)
    local current = out.venue and out.venuePrices[out.venue] and out[out.venue]
    out.perDay = current and M.ProfitPerDay(current.profitUnit, out.activity, out.listQty) or nil

    -- Same item bought at each standing (only when the cost came from a vendor).
    if out.baseUnit and not out.costOverride then
        out.byStanding = {}
        for _, s in ipairs(M.TIERS) do
            local p = planFor(M.UnitCostAt(rules, out.baseUnit, s.reaction))
            local row = { standing = s, unitCost = p.unitCost }
            if price then
                row.faction = M.Evaluate(p, "faction", price, true)
                row.neutral = M.Evaluate(p, "neutral", price, true)
            end
            out.byStanding[#out.byStanding + 1] = row
        end
    end
    return out
end

-- The venue whose numbers count: the better of the two when the neutral AH
-- is shown, else the faction AH.
function A.BestVenue(a)
    local faction = a.venuePrices.faction and a.faction
    local neutral = a.showNeutral and a.venuePrices.neutral and a.neutral
    if neutral and (not faction or neutral.profitUnit > faction.profitUnit) then return neutral end
    return faction
end

-- What a unit you're about to list cost you: what you paid, if we saw you
-- buy it, else the vendor/override cost.
function A.CostBasis(app, id, now)
    local paid = D:PaidUnit(id)
    if paid then return paid, "paid" end
    local a = A.Item(app, id, now)
    return a.unitCost, a.costOverride and "override" or (a.unitCost and "vendor" or nil)
end

-- One listing of qty units at price at the AH you're standing at, if it sells.
function A.Quote(app, id, qty, price, now)
    local a = A.Item(app, id, now)
    local unitCost, basis = A.CostBasis(app, id, now)
    local venue = a.venue
    if not venue then return { basis = basis }, a end
    local dep = gameDeposit(id, a.duration, qty)
        or M.FormulaDeposit(a.rules, a.info.sellPrice, qty, a.duration, venue)
    local q = M.Quote(qty, price, unitCost, M.CutRate(a.rules, venue), dep)
    q.venue, q.basis, q.duration = venue, basis, a.duration
    q.ahead = a.levels and M.AheadAt(a.levels, price) or nil
    return q, a
end

-- Light summary for list rows.
function A.Summary(app, id, now)
    local a = A.Item(app, id, now)
    local best = a.best
    return { id = id, name = a.info.name, icon = a.info.icon, quality = a.info.quality, link = a.info.link,
        hasVendor = a.vendor ~= nil or a.referenceCost ~= nil, unitCost = a.unitCost, market = a.price,
        profitUnit = best and best.profitUnit, margin = best and best.margin, npc = a.vendor and a.vendor.npc,
        activity = a.activity, perDay = a.perDay }
end

---------------------------------------------------------------------------
-- Item lists
---------------------------------------------------------------------------
local function bagItemIDs()
    local ids = {}
    if not C_Container or not C_Container.GetContainerNumSlots then return ids end
    local last = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
    for bag = 0, last do
        local slots = C_Container.GetContainerNumSlots(bag) or 0
        for slot = 1, slots do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if type(info) == "table" and readable(info.itemID) and M.Number(info.itemID) then ids[info.itemID] = true end
        end
    end
    return ids
end
A.BagItemIDs = bagItemIDs

-- How lists order. "day": profitable markets that move first, by profit per
-- day (profit/unit x what leaves the market daily); then profitable items we
-- haven't seen enough scans of, by profit/unit; then the rest. "unit": plain
-- profit per unit. "activity": busiest markets first.
local function before(av, bv)
    if av ~= nil and bv ~= nil and av ~= bv then return av > bv end
    if (av ~= nil) ~= (bv ~= nil) then return av ~= nil end
end
local function ranked(tier, value)
    return function(a, b)
        local at, bt = tier(a), tier(b)
        if at ~= bt then return at < bt end
        local r = before(value(a), value(b))
        if r ~= nil then return r end
        r = before(a.profitUnit, b.profitUnit)
        if r ~= nil then return r end
        return (a.name or "") < (b.name or "")
    end
end
local function profitable(r) return r.profitUnit ~= nil and r.profitUnit > 0 end
local SORTS = {
    day = ranked(function(r)
        if r.perDay and r.perDay > 0 then return 1 end
        return profitable(r) and 2 or 3
    end, function(r) return r.perDay and r.perDay > 0 and r.perDay or nil end),
    unit = ranked(function() return 1 end, function(r) return r.profitUnit end),
    activity = ranked(function(r) return r.activity and r.activity.level and 1 or 2 end, function(r)
        local act = r.activity
        return act and act.level and (act.level.rank * 1e9 + (act.demandPerDay or 0)) or nil
    end),
}
function A.Sorter(sort) return SORTS[sort] or SORTS.day end

-- Build a name-only index. Typing a query must not request client item data,
-- compute vendor costs or inspect the player's bags for the entire market.
function A.MarketNames(c)
    local names={}
    for id,name in pairs(c.catalog.names) do names[id]=name end
    for _,r in pairs(c.catalog.recipes or {}) do
        if r[3]>0 and not names[r[3]] then names[r[3]]=r[1] end
    end
    for _,h in ipairs(ns.Market.houses) do
        for id,row in pairs(c.public[h] and c.public[h].items or {}) do names[id]=row[1] or names[id] or false end
        local book=c.books[h]
        for id in pairs(book and book.scans or {}) do names[id]=names[id] or false end
        for id in pairs(book and book.auctionatorScan and book.auctionatorScan.items or {}) do names[id]=names[id] or false end
    end
    for id,item in pairs(D.db.items) do names[id]=item.name or names[id] or false end
    for _, source in ipairs({bagItemIDs(), D.db.manual, D.db.plans, D.db.auctionatorVendors or {}}) do
        for id in pairs(source) do names[id]=names[id] or false end
    end
    for _,sale in pairs(D.db.sales) do if sale.id then names[sale.id]=sale.name or names[sale.id] or false end end
    return names
end

function A.MarketList(query, now, salesOnly)
    local c=ns.Market:Context(now)
    local names=A.MarketNames(c)
    local q=query:lower():match("^%s*(.-)%s*$")
    local want=tonumber(q) or itemIDFromLink(query)
    if want and want>0 and want==math.floor(want) then names[want]=names[want] or ("item:"..want) end
    local house=P:ViewVenue()
    local results,sold={},{}
    if salesOnly then
        for _, sale in pairs(D.db.sales) do
            if sale.id then
                local total = sold[sale.id] or {time=0, qty=0, net=0}
                local r = M.SaleProfit(sale.gross, sale.qty, sale.unitCost, sale.cutRate, sale.fee)
                total.time = math.max(total.time, sale.time)
                total.qty, total.net = total.qty + sale.qty, total.net + r.net
                sold[sale.id] = total
            end
        end
    end
    for id,known in pairs(names) do
        local name=known or (C_Item.GetItemNameByID and C_Item.IsItemDataCachedByID and C_Item.IsItemDataCachedByID(id) and C_Item.GetItemNameByID(id)) or ("item:"..id)
        local lower=name:lower()
        if (not salesOnly or sold[id]) and (q=="" or id==want or lower:find(q,1,true)) then
            local quote=house and ns.Market.Quote(c,id,house) or {}
            local item=D.db.items[id] or {}
            local relevance=(id==want or lower==q) and 1 or lower:sub(1,#q)==q and 2 or 3
            results[#results+1]={id=id,name=name,link=item.link,icon=item.icon,quality=item.quality,
                lookup=true,market=quote.ask,movement=quote.movement or 0,volume=quote.flowFresh and quote.volume or 0,
                fresh=quote.fresh,relevance=relevance,sale=sold[id],soldAt=sold[id] and sold[id].time}
        end
    end
    table.sort(results,function(a,b)
        if a.relevance~=b.relevance then return a.relevance<b.relevance end
        if salesOnly and a.soldAt~=b.soldAt then return a.soldAt>b.soldAt end
        if a.volume~=b.volume then return a.volume>b.volume end
        if a.name~=b.name then return a.name<b.name end
        return a.id<b.id
    end)
    return results
end

-- filter: "vendor" | "bags" | "all" | "merchant"; query: name text, id or link.
function A.List(app, filter, query, merchantName, now, sort)
    local candidates = {}
    local db = D.db
    if filter == "bags" or filter == "all" then
        for id in pairs(bagItemIDs()) do candidates[id] = true end
    end
    if filter ~= "bags" and db then
        for id, item in pairs(db.items) do
            local vendors = D:Vendors(id)
            if filter == "all" or (next(vendors) and (filter ~= "merchant" or (merchantName and vendors[merchantName]))) then
                candidates[id] = true
            end
        end
        if filter == "vendor" or filter == "all" then
            for id in pairs(type(db.auctionatorVendors) == "table" and db.auctionatorVendors or {}) do candidates[id] = true end
        end
        if filter == "all" then
            local market = D:Market()
            for id in pairs(market and market.scans or {}) do candidates[id] = true end
            for id in pairs(db.manual) do candidates[id] = true end
        end
    end
    local q = type(query) == "string" and query:lower():gsub("^%s+", ""):gsub("%s+$", "") or ""
    local wantID = tonumber(q) or itemIDFromLink(query)
    if wantID and not candidates[wantID] then candidates[wantID] = true end
    local rows = {}
    for id in pairs(candidates) do
        local s = A.Summary(app, id, now)
        local keep = q == "" or id == wantID or (s.name and s.name:lower():find(q, 1, true))
        if keep then rows[#rows + 1] = s end
    end
    table.sort(rows, A.Sorter(sort))
    return rows
end
