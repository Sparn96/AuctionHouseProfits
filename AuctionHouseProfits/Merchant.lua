-- Records what merchants charge, and your reputation standing with each
-- merchant, so costs follow the discount you actually get.
local _, ns = ...
local M, D = ns.Model, ns.Data
local R = {}
ns.Merchant = R

local function readable(v) return not (issecretvalue and issecretvalue(v)) end

local function itemInfo(id)
    if not C_Item or not C_Item.GetItemInfo then return nil end
    local name, link, quality, _, _, _, _, maxStack, _, icon, sellPrice = C_Item.GetItemInfo(id)
    if not name then return nil end
    return { name = name, link = link, quality = quality, maxStack = maxStack, icon = icon, sellPrice = sellPrice }
end
R.ItemInfo = itemInfo

-- Auctionator caches the discounted unit price charged for unlimited stock.
-- Preserve the price as seen without applying a second reputation discount.
function R:ImportVendorCache()
    local source = AUCTIONATOR_VENDOR_PRICE_CACHE or (ns.Prices:Imported() or {}).vendors
    if not D.db or D.readOnly or type(source) ~= "table" then return end
    local prices = {}
    for key, value in pairs(source) do
        local id = tonumber(key)
        if id and id > 0 and id == math.floor(id) and M.Number(value) and value > 0 then prices[id] = value end
    end
    D.db.auctionatorVendors = prices
    D:Touch()
end

function R:ReferenceCost(id)
    local cached = D.db and D.db.auctionatorVendors
    local value = type(cached) == "table" and cached[id]
    if not value then
        local imported = ns.Prices:Imported()
        value = imported and imported.vendors[id]
    end
    if M.Number(value) and value > 0 then return value, "Auctionator vendor" end
    local catalog = AuctionHouseProfitsMarkets and AuctionHouseProfitsMarkets.catalog or ns.RecipeCatalog
    if catalog and catalog.vendors[id] then return catalog.vendors[id], "Vendor catalog" end
end

local function merchantItem(i)
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
        local info = C_MerchantFrame.GetItemInfo(i)
        if type(info) == "table" then return info end
    end
    if GetMerchantItemInfo then -- older clients
        local name, texture, cost, qty, available, purchasable, usable, extended = GetMerchantItemInfo(i)
        if not name then return nil end
        return { name = name, texture = texture, price = cost, stackCount = qty, numAvailable = available,
            isPurchasable = purchasable, isUsable = usable, hasExtendedCost = extended }
    end
end

local function itemIDAt(i)
    local id = GetMerchantItemID and GetMerchantItemID(i)
    if not id and C_MerchantFrame and C_MerchantFrame.GetItemID then id = C_MerchantFrame.GetItemID(i) end
    if M.Number(id) and id > 0 then return id end
    local link = GetMerchantItemLink and GetMerchantItemLink(i)
    if readable(link) and type(link) == "string" then
        local linked = tonumber(link:match("item:(%d+)"))
        if linked then return linked end
    end
    if link and C_Item and C_Item.GetItemInfoInstant then
        id = C_Item.GetItemInfoInstant(link)
        if M.Number(id) and id > 0 then return id end
    end
end

-- Scan the open merchant. Returns how many items were recorded, and the
-- ids whose item info was not cached yet (retry when it arrives).
function R:Scan(now)
    local numItems = GetMerchantNumItems or (C_MerchantFrame and C_MerchantFrame.GetNumItems)
    if not numItems then return 0, {} end
    local reaction = UnitReaction and UnitReaction("npc", "player")
    if not readable(reaction) or not M.STANDING_BY_REACTION[reaction] then reaction = 4 end
    local npc = UnitName and UnitName("npc")
    if not readable(npc) then npc = nil end
    local zone = GetRealZoneText and GetRealZoneText() or nil
    if npc then D:SetStanding(npc, reaction, now) end
    local recorded, missing, ratios = 0, {}, {}
    local count = numItems() or 0
    for i = 1, count do
        local info = merchantItem(i)
        local id = itemIDAt(i)
        if info and id and readable(info.price) and M.Number(info.price) and info.price > 0 and not info.hasExtendedCost then
            local qty = M.Number(info.stackCount) and info.stackCount > 0 and info.stackCount or 1
            D:RecordVendor(id, {
                price = info.price, qty = qty, reaction = reaction, npc = npc, zone = zone,
                limited = M.Number(info.numAvailable) and info.numAvailable >= 0 or nil, time = now,
            })
            local static = itemInfo(id)
            if static then
                D:RememberInfo(id, static)
                local r = M.SampleRatio(info.price / qty, static.sellPrice)
                if r then ratios[id] = r end
            else
                D:RememberInfo(id, { name = info.name, icon = info.texture })
                missing[#missing + 1] = id
            end
            recorded = recorded + 1
        end
    end
    D:AddRatios(reaction, ratios, now)
    return recorded, missing, reaction
end

-- Refresh your standing with a vendor you've shopped at when you target or
-- mouse over them, so reaching Honored shows up without another visit.
function R:CheckUnit(unit, now)
    if not UnitName or not UnitReaction then return false end
    if UnitIsPlayer and UnitIsPlayer(unit) then return false end
    local npc = UnitName(unit)
    if not readable(npc) or not D:IsVendor(npc) then return false end
    local reaction = UnitReaction(unit, "player")
    if not readable(reaction) then return false end
    return D:SetStanding(npc, reaction, now)
end

---------------------------------------------------------------------------
-- Purchases: what you actually paid, for profit on later sales.
-- BuyMerchantItem is post-hooked; the purchase only counts once your money
-- drops by about the expected amount (so failed buys are never recorded).
---------------------------------------------------------------------------
R.pending = {}

local function money() return GetMoney and GetMoney() or nil end

function R:OnBuy(index, quantity, now)
    local info, id = merchantItem(index), itemIDAt(index)
    if not info or not id or info.hasExtendedCost or not readable(info.price) or not M.Number(info.price) or info.price <= 0 then return end
    local stack = M.Number(info.stackCount) and info.stackCount > 0 and info.stackCount or 1
    local units = M.Number(quantity) and quantity > 0 and quantity or stack
    local unit = info.price / stack
    if #self.pending == 0 then self.money = money() end
    self.pending[#self.pending + 1] = { id = id, units = units, unit = unit, time = GetTime and GetTime() or 0, now = now }
end

function R:OnMoney()
    local current, before = money(), self.money
    self.money = current
    if not current or not before or current >= before or #self.pending == 0 then return end
    local spent, clock = before - current, GetTime and GetTime() or 0
    for i = #self.pending, 1, -1 do
        if clock - self.pending[i].time > 10 then table.remove(self.pending, i) end
    end
    for i, p in ipairs(self.pending) do
        -- Units from the money that left, in case the client counts stacks differently.
        local units = math.floor(spent / p.unit + 0.5)
        if units >= 1 and math.abs(units * p.unit - spent) <= math.max(1, units) then
            D:RecordPurchase(p.id, units, spent, p.now)
            table.remove(self.pending, i)
            return true
        end
    end
end

---------------------------------------------------------------------------
-- Buying more than a stack at once (200 thread is ten purchases of 20).
-- One purchase at a time: the next goes once the money for the last one has
-- left, so the vendor never gets more than one request ahead. Stops on any
-- error the game shows meanwhile (bags full, not enough money), if the
-- merchant closes, or if a purchase gets no answer.
---------------------------------------------------------------------------
R.BUY_TIMEOUT, R.BUY_GAP = 3, 0.1
R.after = function() end -- Core wires the timer scope
R.onChange, R.onEnd = nil, nil

local function clock() return GetTime and GetTime() or 0 end
local function changed() if R.onChange then R.onChange() end end

-- Units of an item your bags can still take: empty slots in bags that can
-- hold it, plus the room left on stacks you already have. nil if unknown.
function R:Room(id)
    local info = itemInfo(id)
    if not info or not M.Number(info.maxStack) or info.maxStack < 1 then return nil end
    if not C_Container or not C_Container.GetContainerNumFreeSlots or not C_Container.GetContainerNumSlots then return nil end
    local stack, family = info.maxStack, GetItemFamily and GetItemFamily(id) or 0
    local room = 0
    for bag = 0, NUM_BAG_SLOTS or 4 do
        local free, bagType = C_Container.GetContainerNumFreeSlots(bag)
        local fits = not M.Number(bagType) or bagType == 0
            or (M.Number(family) and bit and bit.band and bit.band(family, bagType) ~= 0)
        if M.Number(free) and free > 0 and fits then room = room + free * stack end
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local it = C_Container.GetContainerItemInfo(bag, slot)
            if it and it.itemID == id and M.Number(it.stackCount) and it.stackCount < stack then
                room = room + stack - it.stackCount
            end
        end
    end
    return room
end

-- What the merchant's item at `index` sells as: nil and why if it can't be
-- bought in bulk here (things that cost items or tokens keep Blizzard's box).
function R:Offer(index)
    local info, id = merchantItem(index), itemIDAt(index)
    if not info or not id then return nil, "That item isn't for sale here." end
    if info.hasExtendedCost then return nil, "Only items sold for gold." end
    if not readable(info.price) or not M.Number(info.price) or info.price <= 0 then return nil, "Only items sold for gold." end
    local per = M.Number(info.stackCount) and info.stackCount > 0 and info.stackCount or 1
    local most = GetMerchantItemMaxStack and GetMerchantItemMaxStack(index)
    local static = itemInfo(id)
    local stack = static and M.Number(static.maxStack) and static.maxStack or nil
    if not M.Number(most) or most < per then most = math.max(per, stack or per) end
    local stock = M.Number(info.numAvailable) and info.numAvailable >= 0 and info.numAvailable or nil
    return { index = index, id = id, name = info.name or (static and static.name), icon = info.texture or (static and static.icon),
        link = GetMerchantItemLink and GetMerchantItemLink(index), per = per, most = most, price = info.price,
        stock = stock, stack = stack }
end

-- What buying `want` units of the item at `index` would come to.
function R:Plan(index, want)
    local o, why = self:Offer(index)
    if not o then return nil, why end
    local plan, short = M.VendorBuyPlan(want, o.per, o.most, o.price, o.stock, money(), self:Room(o.id))
    if not plan then
        if short == "gold" then return nil, "Not enough gold.", o end
        if short == "bags" then return nil, "No room in your bags.", o end
        if short == "stock" then return nil, "Sold out.", o end
        return nil, "Type how many to buy.", o
    end
    return plan, nil, o
end

function R:IsBuying() return self.buying ~= nil end

function R:BuyMany(index, want)
    if self.buying then return false, "Already buying." end
    local plan, why, o = self:Plan(index, want)
    if not plan then return false, why end
    self.buying = { index = index, id = o.id, name = o.name, calls = plan.calls, step = 1, units = plan.units,
        asked = want, cost = plan.cost, short = plan.short, bought = 0, spent = 0 }
    self.last = nil
    self:BuyStep()
    return true
end

function R:EndBuy(why)
    local b = self.buying
    if not b then return end
    self.buying = nil
    b.why = why
    self.last = b
    if self.onEnd then self.onEnd(b) end
    changed()
end

function R:BuyStep()
    local b = self.buying
    if not b then return end
    local units = b.calls[b.step]
    if not units then return self:EndBuy() end
    if itemIDAt(b.index) ~= b.id then return self:EndBuy("The merchant's list changed.") end
    local info = merchantItem(b.index)
    if info and M.Number(info.numAvailable) and info.numAvailable == 0 then return self:EndBuy("Sold out.") end
    b.before, b.waiting, b.sent = money(), units, clock()
    changed()
    BuyMerchantItem(b.index, units)
    self.after(self.BUY_TIMEOUT, "merchant-buy-timeout", function()
        if self.buying == b and b.waiting then self:EndBuy("The vendor didn't answer.") end
    end)
end

-- PLAYER_MONEY: the purchase in flight went through.
function R:BuyAnswered()
    local b = self.buying
    if not b or not b.waiting then return end
    local now = money()
    if not now or not b.before or now >= b.before then return end
    b.bought, b.spent = b.bought + b.waiting, b.spent + (b.before - now)
    b.waiting, b.step = nil, b.step + 1
    if b.stop then return self:EndBuy("Stopped.") end
    changed()
    self.after(self.BUY_GAP, "merchant-buy-step", function() if self.buying == b then self:BuyStep() end end)
end

-- UI_ERROR_MESSAGE while a purchase is in flight: the game refused it.
function R:BuyRefused(message)
    local b = self.buying
    if not b or not b.waiting then return end
    self:EndBuy(type(message) == "string" and readable(message) and message ~= "" and message or "The vendor refused.")
end

-- Stop after the purchase in flight (if any) is answered.
function R:StopBuying()
    local b = self.buying
    if not b then return end
    if b.waiting then b.stop = true; changed() else self:EndBuy("Stopped.") end
end

function R:MerchantClosed()
    if self.buying then self:EndBuy("The merchant closed.") end
end
