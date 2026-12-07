-- Lua 5.1. Run against your own WoW-written SavedVariables and installed
-- Auctionator LibCBOR. The generated companion file stays on your computer.
local source, lib, output, pool, market = unpack(arg)
assert(market, "usage: lua5.1 import_auctionator.lua Auctionator.lua LibCBOR.lua PrivateAuctionator.lua 'PvE Alliance' '1/PvE/Alliance'")
local env = {}
setfenv(assert(loadfile(source)), env)()
local cbor = assert(loadfile(lib))()
local root = assert(env.AUCTIONATOR_PRICE_DATABASE[pool], "Auctionator market pool missing")
local temp = output .. ".tmp"
local f = assert(io.open(temp, "wb"))
local nItems, nDays, nVendors, nPosts, nLists = 0,0,0,0,0
local function num(v) return type(v) == "number" and v >= 0 and v < math.huge end
local function idOf(k)
    local id = tonumber(k)
    if id and num(id) and id > 0 and math.floor(id) == id then return id end
end
local epoch = os.time({year=2020,month=1,day=1,hour=0})
f:write("-- Private Auctionator import. Do not publish.\nAuctionHouseProfitsImported={market=",string.format("%q",market),",epoch=",epoch,",items={\n")
local function visit(data)
    if type(data) == "string" then data = cbor.decode2(data) end
    assert(type(data) == "table", "Unknown Auctionator storage format")
    if data.serialized then
        for _,part in ipairs(data) do visit(part) end
        return
    end
    for key, r in pairs(data) do
        local id=idOf(key)
        if id and type(r) == "string" then r=cbor.decode2(r) end
        if id and type(r)=="table" and type(r.h)=="table" and num(r.m) then
            f:write("[",id,"]={",r.m,",{")
            local days={}
            for d in pairs(r.h) do if tonumber(d) then days[#days+1]=d end end
            table.sort(days,function(a,b) return tonumber(a)>tonumber(b) end)
            for _,d in ipairs(days) do
                local hi,lo,qty=r.h[d],r.l and r.l[d] or r.h[d], r.a and r.a[d]
                if num(hi) and num(lo) then
                    f:write("{",tonumber(d),",",lo,",",hi,",",num(qty) and tostring(qty) or "nil","},")
                    nDays=nDays+1
                end
            end
            f:write("}},\n"); nItems=nItems+1
        end
    end
end
visit(root)
f:write("},vendors={\n")
for key,value in pairs(env.AUCTIONATOR_VENDOR_PRICE_CACHE or {}) do
    local id=idOf(key)
    if id and num(value) and value>0 then f:write("[",id,"]=",value,",\n"); nVendors=nVendors+1 end
end
f:write("},postings={\n")
for key,rows in pairs(env.AUCTIONATOR_POSTING_HISTORY or {}) do
    local id=idOf(key)
    if id and type(rows)=="table" then
        f:write("[",id,"]={")
        for _,r in ipairs(rows) do
            if num(r.time) and num(r.price) and num(r.quantity) then
                f:write("{",r.time,",",r.price,",",r.quantity,"},"); nPosts=nPosts+1
            end
        end
        f:write("},\n")
    end
end
f:write("},lists={\n")
for _,l in ipairs(env.AUCTIONATOR_SHOPPING_LISTS or {}) do
    if type(l.name)=="string" and type(l.items)=="table" and not l.isTemporary then
        f:write("{name=",string.format("%q",l.name),",items={")
        for _,term in ipairs(l.items) do if type(term)=="string" then f:write(string.format("%q",term),",") end end
        f:write("}},\n"); nLists=nLists+1
    end
end
f:write("}}\n"); assert(f:close())
assert(loadfile(temp))
assert(os.rename(temp,output))
print(string.format("Imported %d item IDs, %d item-days, %d vendor unit costs, %d postings and %d shopping lists",nItems,nDays,nVendors,nPosts,nLists))
