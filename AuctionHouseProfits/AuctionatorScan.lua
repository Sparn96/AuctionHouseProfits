local _, ns = ...
local P, D, M = ns.Prices, ns.Data, ns.Model
local attachedBus

local function positive(n)
    return not (issecretvalue and issecretvalue(n)) and M.Number(n) and n > 0
end

local function aggregate(rows, replicate)
    local items = {}
    for _, row in ipairs(rows) do
        local id, unit, qty
        if replicate then
            local info = row.replicateInfo
            if info and positive(info[3]) and positive(info[10]) then
                id, qty, unit = info[17], info[3], math.ceil(info[10] / info[3])
            end
        else
            id, qty, unit = row.itemKey and row.itemKey.itemID, row.totalQuantity, row.minPrice
        end
        if positive(id) and positive(qty) and positive(unit) then
            local existing = items[id]
            if existing then
                existing[1], existing[2] = math.min(existing[1], unit), existing[2] + qty
            else
                items[id] = {unit, qty}
            end
        end
    end
    return items
end

-- Register only for full scans. Auctionator also emits database-change events
-- for ordinary searches and those callbacks carry no auction house or full book.
function ns.AttachAuctionatorScans(onUpdate)
    local bus = Auctionator and Auctionator.EventBus
    if not bus or bus == attachedBus or type(bus.Register) ~= "function" then return end
    if not (Auctionator.FullScan and Auctionator.FullScan.Events and
            Auctionator.IncrementalScan and Auctionator.IncrementalScan.Events) then return end
    for _, mode in ipairs({"FullScan", "IncrementalScan"}) do
        local events = Auctionator[mode].Events
        local replicate = mode == "FullScan"
        local outstanding, venue, stamp = 0, nil, nil
        local listener = {}
        function listener:ReceiveEvent(event, rows)
            if event == events.ScanStart then
                outstanding = outstanding + 1
                -- Completion can arrive after leaving the house. Overlapping
                -- scans of the same kind lack a request ID, so skip both.
                venue = nil
                if outstanding == 1 then
                    venue = P.venue or P:DetectVenue()
                    stamp = time()
                end
                return
            end
            outstanding = math.max(0, outstanding - 1)
            local house = venue
            venue = nil
            if event ~= events.ScanComplete or not house or type(rows) ~= "table" or D.readOnly then return end
            local book = D:Market(house, true)
            if not book or (book.auctionatorScan and book.auctionatorScan.time > stamp) then return end
            local items = aggregate(rows, replicate)
            book.auctionatorScan = {time=stamp, items=items}
            D:Touch()
            onUpdate()
        end
        bus:Register(listener, {events.ScanStart, events.ScanFailed, events.ScanComplete})
    end
    attachedBus = bus
end
