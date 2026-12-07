-- House-scoped valuations. All money amounts are copper.
local _, ns = ...
local K, D, P, M = {}, ns.Data, ns.Prices, ns.Model
ns.Market = K
K.houses = {"faction", "neutral"}
K.labels = {neutral = "Blackwater", faction = "Faction"}
K.stages = {"Buy materials", "Craft", "List output", "Done"}

function K:State()
    if type(AuctionHouseProfitsPlanner) ~= "table" then AuctionHouseProfitsPlanner = {} end
    local s = AuctionHouseProfitsPlanner
    if type(s.jobs) ~= "table" then s.jobs = {} end
    return s
end

function K:Context(now)
    local data = AuctionHouseProfitsMarkets
    local houses = data and data.market == P:MarketKey("faction") and data.houses or {}
    local rules = ns.Rules(ns.App)
    local ctx = {now = now, catalog = data and data.catalog or ns.RecipeCatalog, public = houses,
        zone = data and data.timezone, books = {}, quotes = {faction = {}, neutral = {}},
        keep = {}, copper = ns.Post.CopperAllowed(), faction = UnitFactionGroup and UnitFactionGroup("player") or "Faction",
        rules = rules, budget = self:State().budget or 50000}
    for _, h in ipairs(self.houses) do
        ctx.books[h] = D:Market(h)
        ctx.keep[h] = 1 - M.CutRate(rules, h)
    end
    return ctx
end

function K.Name(c, id)
    local found = c.catalog.names[id]
    if found then return found end
    for _, h in ipairs(K.houses) do
        local market = c.public[h]
        local item = market and market.items[id]
        if item and item[1] then return item[1] end
    end
    local item = D:Item(id)
    return item and item.name or ("Item " .. id)
end

local function localMedian(book, id, now)
    local hourly, values = {}, {}
    for _, row in ipairs(book and book.history[id] or {}) do
        if row.t < now and row.t >= now - 7 * 86400 and row.p and row.q > 0 then
            hourly[math.floor(row.t / 3600)] = row.p
        end
    end
    for _, price in pairs(hourly) do values[#values + 1] = price end
    table.sort(values)
    local n = #values
    if n >= 8 then return (values[math.ceil(n/2)] + values[math.floor(n/2)+1])/2, n end
end

-- Grades describe movement of units across the whole house in the trailing 24h.
-- Keep partial windows conservative: do not project missing hours into sales.
K.movementGrades = {[0]="?", "D", "C", "B", "A"}
K.movementLabels = {[0]="Unrated", "D · Quiet", "C · Slow", "B · Steady", "A · Fast"}
function K.Movement(q)
    if not q.flowFresh or not q.hours or q.hours < 12 or not q.volume then return 0 end
    if q.volume == 0 then return 1 end
    if not q.avgListed or q.avgListed <= 0 or not q.activeHours then return 0 end
    local turnover = q.volume / q.avgListed
    if q.volume >= 24 and turnover >= 1 and q.activeHours >= q.hours / 2 then return 4 end
    if q.volume >= 6 and turnover >= .25 and q.activeHours >= q.hours / 4 then return 3 end
    return 2
end

function K.Quote(c, id, h)
    local found = c.quotes[h][id]
    if found then return found end
    local book, market = c.books[h], c.public[h]
    local scan = book and book.scans[id]
    local row = market and market.items[id]
    local q = {house = h}
    if row then
        q.ask, q.stock, q.typical, q.samples, q.volume, q.hours = row[2], row[3], row[4], row[5], row[6], row[7]
        q.longLow, q.longMarket, q.longDays = row[12], row[13], row[14]
        q.buyHour, q.sellHour, q.days, q.stamp = row[8], row[9], row[10], market.stamp
        q.avgListed, q.activeHours = row[15], row[16]
        q.saleDays, q.coveredDays, q.medianSold = row[17], row[18], row[19]
        q.source = "public snapshot"
        q.flowFresh = c.now - market.stamp <= 7200 and c.now >= market.stamp
        q.publicFresh = q.flowFresh
        if c.now - market.stamp > 7 * 86400 then q.typical, q.buyHour, q.sellHour = nil, nil, nil end
    end
    local full = book and book.auctionatorScan
    if full and (not q.stamp or full.time >= q.stamp) then
        local entry = full.items[id]
        q.ask, q.stock = entry and entry[1], entry and entry[2]
        q.stamp, q.source = full.time, "Auctionator full scan"
    end
    if scan and (not q.stamp or scan.time >= q.stamp) then
        q.ask, q.stock, q.stamp, q.source = nil, scan.qty, scan.time, "local scan"
        q.levels = scan.levels
        if (scan.qty or 0) > 0 then
            q.ask = scan.levels and M.LowestOther(scan.levels) or nil
            if not scan.levels then q.ask = scan.price end
        end
    end
    if not q.typical then
        q.typical, q.samples = localMedian(book, id, c.now)
        q.days = 7
    end
    if not q.typical and q.longMarket and q.flowFresh then
        q.typical, q.samples, q.dailyBasis = q.longMarket, q.longDays, true
    end
    q.fresh = q.stamp and c.now >= q.stamp and c.now - q.stamp <= 7200
    if not q.flowFresh and scan and c.now >= scan.time and c.now - scan.time <= 7200 and book.history[id] then
        local activity = M.Activity(book.history[id], c.now, 1)
        if activity.confident and activity.span > 0 then
            q.volume, q.hours = activity.bought, math.floor(activity.span / 3600)
            q.flowFresh, q.flowSource = true, "local order books"
            -- Local rescans can span hours, so they cannot establish hourly frequency.
            q.avgListed, q.activeHours = activity.avgQty, nil
        end
    end
    q.movement = K.Movement(q)
    q.demand = q.flowFresh and (q.volume or 0) > 0 and (q.hours or 0) >= 8
    if q.ask and q.typical then q.ratio = q.ask / q.typical end
    if q.ask and q.typical and q.fresh then
        q.target = M.PostablePrice(math.min(q.ask, q.typical), c.copper)
        if q.target > q.ask then q.target = nil end
    end
    if not q.fresh or not q.ask then q.action = "Refresh quote"
    elseif not q.ratio then q.action = "Gather history"
    elseif q.ratio <= .85 then q.action = q.demand and "Buy candidate" or "Cheap / thin demand"
    elseif q.ratio >= 1.15 then q.action = q.demand and "Sell if owned" or "High ask / thin demand"
    else q.action = "Hold" end
    c.quotes[h][id] = q
    return q
end

local function buyCost(q, count)
    if not q.fresh or not q.ask or (q.stock or 0) < count then return end
    if not q.levels then return q.ask * count end
    local left, total = count, 0
    for _, level in ipairs(q.levels) do
        local n = math.min(left, math.max(0, level.qty - (level.mine or 0)))
        total, left = total + level.price * n, left - n
        if left == 0 then return total end
    end
end

function K.Route(c, id)
    local best
    for i, h in ipairs(K.houses) do
        local dest = K.houses[3-i]
        local buy, sell = K.Quote(c, id, h), K.Quote(c, id, dest)
        if buy.fresh and buy.ask and sell.target and sell.demand then
            local gain = math.floor(sell.target * c.keep[dest]) - buy.ask
            if gain > 0 and buy.ask <= c.budget and (not best or gain > best.gain) then
                best = {from = h, to = dest, cost = buy.ask, target = sell.target, gain = gain, movement = sell.movement}
            end
        end
    end
    return best
end

function K.Vendor(c, id)
    local offers = ns.Analysis.Offers(c.rules, D:Vendors(id))
    for _, offer in ipairs(offers) do
        if not offer.vendor.limited then return offer.cost, offer.vendor.npc or "Vendor" end
    end
    return ns.Merchant:ReferenceCost(id)
end

local function sale(c, id, units)
    local best
    for _, h in ipairs(K.houses) do
        local q = K.Quote(c, id, h)
        if q.target and q.demand then
            local net = math.floor(q.target * units * c.keep[h])
            if not best or net > best.net then best = {house = h, net = net, target = q.target, hour = q.sellHour, movement = q.movement} end
        end
    end
    return best
end

function K.Craft(c, r, batches)
    local x = {materials = {}, cost = 0, raw = 0, qty = r[4] * batches}
    for _, input in ipairs(r[5]) do
        local id, units = input[1], input[2] * batches
        local vendor, source = K.Vendor(c, id)
        local mat = {id = id, units = units, cost = vendor and math.ceil(vendor * units), source = source}
        for _, h in ipairs(K.houses) do
            local q = K.Quote(c, id, h)
            local cost = buyCost(q, units)
            if cost and (not mat.cost or cost < mat.cost) then mat.cost, mat.source, mat.hour = cost, h, q.buyHour end
        end
        mat.sale = sale(c, id, units)
        x.materials[#x.materials + 1] = mat
        x.cost = x.cost and mat.cost and x.cost + mat.cost
        x.raw = x.raw and mat.sale and x.raw + mat.sale.net or nil
    end
    if #r[5] == 0 then x.cost, x.raw = nil, nil end
    if r[3] > 0 and x.qty > 0 then x.sale = sale(c, r[3], x.qty) end
    if x.cost and x.sale then
        x.gain = x.sale.net - x.cost
        x.floor = math.ceil((x.cost + 1) / (x.qty * c.keep[x.sale.house]))
        if not c.copper then x.floor = math.ceil(x.floor / 100) * 100 end
    end
    if r[3] == 0 then x.action = "Service / no auction output"
    elseif not x.cost then x.action = "Need material quotes"
    elseif x.raw and x.sale and x.raw >= x.sale.net then x.action = "Sell materials if owned"
    elseif not x.sale then x.action = x.raw and "Sell materials if owned" or "Hold / check demand"
    elseif x.gain <= 0 then x.action = "Hold / do not craft"
    elseif x.cost > c.budget then x.action = "Over budget"
    elseif not x.raw then x.action = "Craft margin only"
    else x.action = "Buy and craft" end
    return x
end

function K.Track(id)
    if type(id) ~= "number" or id <= 0 then return end
    if type(AuctionHouseProfitsTimingItems) ~= "table" then AuctionHouseProfitsTimingItems = {} end
    AuctionHouseProfitsTimingItems[id] = true
end

function K.SaveJob(id, batches, due, existing)
    if not id or batches < 1 or batches ~= math.floor(batches) or batches > 9999 then return end
    local jobs = K:State().jobs
    local job = existing or {stage = 1}
    job.id, job.batches, job.due = id, batches, due
    if not existing then jobs[#jobs+1] = job end
    return job
end

function K.Shopping()
    local lists = {}
    for _, list in ipairs(AUCTIONATOR_SHOPPING_LISTS or (P:Imported() or {}).lists or {}) do
        if type(list) == "table" and list.name and type(list.items) == "table" and not list.isTemporary then
            local terms = {}
            for _, raw in ipairs(list.items) do
                if type(raw) == "string" then
                    local api = Auctionator and Auctionator.API and Auctionator.API.v1
                    local ok, term = pcall(api and api.ConvertFromSearchString or function() end, "AuctionHouseProfits", raw)
                    local name = ok and type(term) == "table" and term.searchString or raw:gsub('^"(.-)"$', '%1')
                    if name and name ~= "" then terms[#terms+1] = name:lower() end
                end
            end
            lists[#lists+1] = {name = list.name, terms = terms}
        end
    end
    return lists
end

-- A custom recipe also covers new patches before the public catalog updates.
function K.AddRecipe(args)
    local prof, name, output, ingredients = args:match("^%s*([^|]-)%s*|%s*([^|]-)%s*|%s*([^|]-)%s*|%s*(.-)%s*$")
    local function pair(term)
        local id, n = term:match("^%s*(%d+)%s*x%s*(%d+)%s*$")
        return tonumber(id), tonumber(n)
    end
    if not prof or prof == "" or name == "" then return end
    local id, n = pair(output)
    if not id or n < 1 or ingredients == "" then return end
    local inputs, seen = {}, {}
    for term in (ingredients .. ","):gmatch("(.-),") do
        local mat, qty = pair(term)
        if not mat or mat < 1 or qty < 1 or seen[mat] then return end
        seen[mat] = true
        inputs[#inputs+1] = {mat, qty}
    end
    local state = K:State()
    state.custom = state.custom or {}
    local key = prof .. " / " .. name
    state.custom[key] = {name, prof, id, n, inputs}
    return key
end

-- Catalog recipe IDs and in-game recipe spell IDs need not match. Use the
-- profession and recipe names from the character's open profession book.
function K:ReadBook()
    local api = C_TradeSkillUI
    if (api and ((api.IsTradeSkillLinked and api.IsTradeSkillLinked()) or
        (api.IsTradeSkillGuild and api.IsTradeSkillGuild()))) or (IsTradeSkillLinked and IsTradeSkillLinked()) then
        return nil, "Open your own profession book."
    end
    local known, profession, rank = {}, nil, nil
    if api and api.GetBaseProfessionInfo and api.GetAllRecipeIDs and api.GetRecipeInfo then
        local info = api.GetBaseProfessionInfo()
        profession = info and (info.professionName or info.parentProfessionName)
        rank = info and info.skillLevel
        if profession then
            for _, id in ipairs(api.GetAllRecipeIDs() or {}) do
                local recipe = api.GetRecipeInfo(id)
                if recipe and recipe.learned and recipe.name then known[recipe.name] = true end
            end
        end
    elseif GetTradeSkillLine and GetNumTradeSkills and GetTradeSkillInfo then
        profession, rank = GetTradeSkillLine()
        for i=1,GetNumTradeSkills() or 0 do
            local name, kind = GetTradeSkillInfo(i)
            if name and kind and kind ~= "header" and kind ~= "subheader" then known[name] = true end
        end
    end
    if not profession or not next(known) then return nil, "Open your profession book, then click Read profession." end
    local state = self:State()
    state.books = state.books or {}
    state.books[profession] = {names = known, rank = rank}
    return profession
end
