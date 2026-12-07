local _, ns = ...
local K = ns.Market
local attached

local function readable(value)
    return not (issecretvalue and issecretvalue(value))
end

local function comparison(ctx, id, house, unitPrice)
    local q = K.Quote(ctx, id, house)
    local delta = "—"
    if q.typical and q.typical > 0 then
        local percent = 100 * (unitPrice / q.typical - 1)
        local rounded = math.floor(math.abs(percent) + .5)
        delta = (rounded == 0 and "" or percent < 0 and "-" or "+") .. rounded .. "%"
    end
    return delta .. " " .. K.movementGrades[q.movement]
end

function ns.AttachAuctionatorTooltip(scope)
    local api = Auctionator and Auctionator.Tooltip
    if not api or attached == api or type(api.AddAuctionTip) ~= "function"
        or type(api.ShowTipWithPricingDBKey) ~= "function" then return end

    -- Auctionator supplies the amount when it adds the line, and the item link
    -- when it finishes pricing. A mailbox tooltip can contain several items.
    local pending = setmetatable({}, {__mode = "k"})
    scope:PostHook(api, "AddAuctionTip", function(tip, amount, countText, bound)
        pending[tip] = nil
        if bound or not readable(amount) or not ns.Model.Number(amount) or amount <= 0
            or (tip.IsForbidden and tip:IsForbidden()) or not tip.NumLines or not tip.GetName
            or not Auctionator.Config.Get(Auctionator.Config.Options.AUCTION_TOOLTIPS) then return end
        local name = tip:GetName()
        if not name then return end
        local index = tip:NumLines()
        local left, right = _G[name.."TextLeft"..index], _G[name.."TextRight"..index]
        local label = left and left:GetText()
        if not right or not readable(label) or label ~= Auctionator.Locales.Apply("AUCTION")..countText then return end
        local money = right:GetText()
        if readable(money) and type(money) == "string" then
            pending[tip] = {right = right, money = money, amount = amount, stack = countText ~= ""}
        end
    end)
    scope:PostHook(api, "ShowTipWithPricingDBKey", function(tip, _, link, count)
        local row = pending[tip]
        pending[tip] = nil
        if not row or not readable(link) or not link then return end
        local id = C_Item.GetItemInfoInstant(link)
        if not readable(id) or not ns.Model.Number(id) then return end
        local price = row.amount
        if row.stack then
            if not readable(count) or not ns.Model.Number(count) or count <= 0 then return end
            price = price / count
        end
        local ctx = K:Context(time())
        local faction = comparison(ctx, id, "faction", price)
        local neutral = comparison(ctx, id, "neutral", price)
        row.right:SetText(row.money.." (|cff69b5ff"..faction.."|r, |cffffd24d"..neutral.."|r)")
    end)
    attached = api
end
