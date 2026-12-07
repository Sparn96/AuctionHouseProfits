-- Seller invoices are evidence of a completed transaction, even when the
-- item has left the bags and Blizzard no longer shows a sold auction.
local _, ns = ...
local D,M=ns.Data,ns.Model
local Mail={}
ns.MailSales=Mail

local function number(n)
    return not (issecretvalue and issecretvalue(n)) and M.Number(n)
end

local function itemNames(now)
    local byName = {}
    for id, label in pairs(ns.Analysis.MarketNames(ns.Market:Context(now))) do
        if label then
            local key = label:lower()
            if byName[key] == nil then byName[key] = id else byName[key] = false end
        end
    end
    return byName
end

function Mail:Read(now)
    if not (GetInboxNumItems and GetInboxInvoiceInfo and GetInboxHeaderInfo) or D.readOnly then return end
    local owner=UnitGUID("player")
    if not owner then return end
    local seen, changed, byName={},false,nil
    for i=1,GetInboxNumItems() do
        local kind,name,_,gross,_,deposit,fee,_,_,_,qty=GetInboxInvoiceInfo(i)
        if kind=="seller" and type(name)=="string" and name~="" and number(gross) and gross>0
            and number(deposit) and deposit>=0 and number(fee) and fee>=0 and fee<=gross then
            local _,_,_,_,_,_,days=GetInboxHeaderInfo(i)
            qty=qty or 1
            if number(days) and days>=0 and number(qty) and qty>0 then
                local id=C_Item.GetItemInfoInstant(name)
                if not id then
                    byName = byName or itemNames(now)
                    id=byName[name:lower()] or nil
                end
                local expires=math.floor(now+days*86400+.5)
                local delivered = math.min(now, expires - 30 * 86400)
                local sale = {
                    owner = owner, id = id, name = name, gross = gross, qty = qty,
                    time = delivered, delivered = delivered, fee = fee, deposit = deposit,
                    expires = expires, receipt = table.concat({name, qty, gross, deposit, fee}, "/"),
                }
                if id then sale.unitCost=D:PaidUnit(id) or D:Plan(id).cost end
                if D:RecordInvoice(sale,seen) then changed=true end
            end
        end
    end
    return changed
end

function Mail:Attach(scope, publish)
    local open=false
    local function scan()
        if open and Mail:Read(time()) then publish() end
    end
    scope:Event("MAIL_SHOW",function()
        open=true; scan()
        scope:After(.5,"invoice-cache",scan)
    end)
    scope:Event("MAIL_INBOX_UPDATE",scan)
    scope:Event("MAIL_CLOSED",function() open=false end)
    if TakeInboxMoney then scope:PostHook("TakeInboxMoney",scan) end
end
