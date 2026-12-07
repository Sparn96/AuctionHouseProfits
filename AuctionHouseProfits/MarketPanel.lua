local _, ns = ...
local K, U = ns.Market, ns.UI
local V = {mode = "Markets", page = 1, query = ""}
ns.MarketPanel = V
local ROWS = 11
local money = U.Money
local function movementLine(q)
    if not q.flowFresh then return "Movement unrated · refresh market data" end
    local detail = "Movement "..K.movementLabels[q.movement]
    if q.volume ~= nil then detail = detail.." · "..q.volume.." inferred units sold in 24h" end
    if q.activeHours and q.hours then
        detail = detail..string.format(" · sales in %d/%d hours",q.activeHours,q.hours)
    elseif q.hours then
        detail = detail.." · "..q.hours.." observed hours"
    end
    if q.flowSource then detail = detail.." · "..q.flowSource end
    return detail
end
local function weeklyLine(q)
    if q.coveredDays and q.publicFresh then
        return string.format("Past week · sales on %d/%d covered days · median %g units/day",q.saleDays,q.coveredDays,q.medianSold)
    end
end
local function label(c, h) return h == "faction" and c.faction or K.labels[h] or h end
local function clockWindow(h)
    return h and string.format("%02d:00–%02d:00", h, (h+4)%24) or "more history needed"
end
local function field(parent, x, y, w, value)
    local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    e:SetSize(w, 23); e:SetPoint("TOPLEFT", x, y); e:SetAutoFocus(false); e:SetText(value)
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return e
end
local function button(parent, x, y, width, title, action)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, 23); b:SetPoint("TOPLEFT", x, y); b:SetText(title); b:SetScript("OnClick", action)
    return b
end
local function text(parent, x, y, width, style)
    local t = parent:CreateFontString(nil,"OVERLAY",style or "GameFontHighlightSmall")
    t:SetPoint("TOPLEFT",x,y); t:SetWidth(width); t:SetJustifyH("LEFT"); t:SetJustifyV("TOP")
    return t
end
local function matches(str, q) return str:lower():find(q,1,true) ~= nil end

function V:Build()
    if self.frame then return end
    local w = CreateFrame("Frame","AuctionHouseProfitsMarketPlanner",UIParent,"BackdropTemplate")
    self.frame = w
    w:SetSize(850,460); w:SetPoint("CENTER"); w:SetFrameStrata("DIALOG"); w:SetClampedToScreen(true)
    ns.App.ui:Style(w,"dialog")
    w:EnableMouse(true); w:SetMovable(true); w:RegisterForDrag("LeftButton")
    w:SetScript("OnDragStart",w.StartMoving); w:SetScript("OnDragStop",w.StopMovingOrSizing)
    if UISpecialFrames then table.insert(UISpecialFrames,"AuctionHouseProfitsMarketPlanner") end
    local close = CreateFrame("Button",nil,w,"UIPanelCloseButton"); close:SetPoint("TOPRIGHT",-3,-3)
    self.tabs = {}
    for i, name in ipairs({"Markets","Recipes","Schedule"}) do
        self.tabs[name] = button(w,16+(i-1)*91,-13,86,name,function()
            V.mode, V.page, V.selected, V.job, V.query, V.filterIndex = name,1,nil,nil,"",0
            V.expanded,V.editing=false,false
            V.search:SetText(""); V:Refresh()
        end)
    end
    self.readBook = button(w,299,-13,133,"Read profession",function()
        local profession,err=K:ReadBook()
        if profession then
            V.filterIndex,V.query,V.selected,V.job,V.page=1,"",nil,nil,1
            V.search:SetText(""); V:Refresh()
        else V.status:SetText(err); V.status:Show() end
    end)
    self.scan=button(w,442,-13,110,"Scan here",function()
        if not ns.Prices.ahOpen or not ns.Prices.venue or not V.selected then return end
        local r=V.mode~="Markets" and V:Recipe(V.selected)
        if r then
            local ids={}
            for _,mat in ipairs(r[5]) do ids[#ids+1]=mat[1] end
            if r[3]>0 then ids[#ids+1]=r[3] end
            ns.Prices:StartQueue(ids)
        else
            local ok,why=ns.Prices:Scan(V.selected)
            if not ok then V.status:SetText(why); V.status:Show() end
        end
    end)
    self.budgetLabel=text(w,565,-20,75)
    self.budgetLabel:SetText("Budget (g)")
    self.budget = field(w,636,-14,48,tostring(K:State().budget and K:State().budget/10000 or 5))
    local function apply()
        local n = tonumber(V.budget:GetText())
        if n and n >= 0 and n <= 10000000 then K:State().budget = math.floor(n * 10000) end
        V.budget:SetText(tostring((K:State().budget or 50000)/10000)); V.budget:ClearFocus(); V:Refresh()
    end
    self.budget:SetScript("OnEnterPressed",apply)
    self.refresh=button(w,694,-13,88,"Refresh",apply)
    self.more=button(w,725,-47,104,"Details",function()
        V.expanded=not V.expanded
        V:Detail()
    end)
    text(w,16,-55,45):SetText("Search")
    self.search = field(w,66,-47,192,"")
    self.search:SetScript("OnTextChanged",function(box,user)
        if not user or not C_Timer or not C_Timer.After then return end
        local value=box:GetText()
        C_Timer.After(.25,function()
            if V.frame:IsShown() and box:GetText()==value and V.query~=value:lower() then
                V.query,V.page,V.selected,V.job=value:lower(),1,nil,nil
                V:Refresh()
            end
        end)
    end)
    self.search:SetScript("OnEnterPressed",function(box)
        V.query = (box:GetText() or ""):lower(); V.page, V.selected, V.job = 1,nil,nil
        box:ClearFocus(); V:Refresh()
    end)
    self.filter = CreateFrame("DropdownButton",nil,w,"WowStyle1DropdownTemplate")
    self.filter:SetSize(170,23); self.filter:SetPoint("TOPLEFT",270,-47)
    self.filter:SetupMenu(function(_,root)
        for i,choice in ipairs(V.choices or {}) do
            root:CreateRadio(choice,function() return V.filterIndex==i-1 end,function()
                V.filterIndex,V.selected,V.job,V.page=i-1,nil,nil,1; V:Refresh()
            end)
        end
    end)
    self.track = button(w,449,-47,107,"Track timing",function()
        local r = V.mode ~= "Markets" and V.selected and V:Recipe(V.selected)
        if r then
            K.Track(r[3]); for _,mat in ipairs(r[5]) do K.Track(mat[1]) end
        else K.Track(V.selected) end
        V:Detail()
    end)
    self.status = text(w,563,-53,156)
    self.listHeader = text(w,16,-83,300,"GameFontNormal")
    self.sortBy = CreateFrame("DropdownButton",nil,w,"WowStyle1DropdownTemplate")
    self.sortBy:SetSize(303,22); self.sortBy:SetPoint("TOPLEFT",16,-74)
    self.sortBy:SetupMenu(function(_,root)
        for i,choice in ipairs(V.sortChoices) do
            root:CreateRadio(choice,function() return V.sortIndex==i end,function()
                V.sorts[V.mode],V.selected,V.job,V.page=i,nil,nil,1
                V:Refresh()
            end)
        end
    end)
    self.sorts={}
    self.rows = {}
    for i=1,ROWS do
        local b = CreateFrame("Button",nil,w)
        b:SetPoint("TOPLEFT",14,-103-(i-1)*24); b:SetSize(308,23)
        b:SetHighlightTexture("Interface/QuestFrame/UI-QuestTitleHighlight")
        b.name = text(b,4,-4,198)
        b.value = text(b,204,-4,100); b.value:SetJustifyH("RIGHT")
        b:SetScript("OnClick",function()
            V.selected,V.job = b.row.id,b.row.job
            V.checkPrice:SetText("")
            V:FillJob(); V:Detail()
        end)
        self.rows[i]=b
    end
    self.prev = button(w,16,-378,70,"Previous",function() V.page = V.page-1; V:DrawList() end)
    self.next = button(w,245,-378,70,"Next",function() V.page = V.page+1; V:DrawList() end)
    self.pages = text(w,109,-383,120)
    self.title = text(w,342,-84,486,"GameFontNormalLarge")
    local scroll = CreateFrame("ScrollFrame",nil,w,"UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT",342,-113); scroll:SetPoint("BOTTOMRIGHT",-38,93)
    local child = CreateFrame("Frame",nil,scroll); child:SetSize(465,260); scroll:SetScrollChild(child)
    self.detail = text(child,0,0,460,"GameFontHighlight")
    self.scroll,self.child=scroll,child
    self.check = CreateFrame("Frame",nil,w); self.check:SetSize(490,48); self.check:SetPoint("BOTTOMRIGHT",-20,25)
    text(self.check,0,0,235):SetText("Compare a listing (copper per unit)")
    self.checkPrice=field(self.check,4,-16,88,"")
    local function compare() V.checkPrice:ClearFocus(); V:Detail() end
    self.checkPrice:SetScript("OnEnterPressed",compare)
    button(self.check,110,-16,90,"Compare",compare)
    self.checkResult=text(self.check,211,-21,278)
    self.plan = button(w,342,-390,110,"Schedule…",function()
        V.editing=true
        V:Detail()
    end)
    self.nextStage = button(w,462,-390,108,"Next stage",function()
        if V.job and V.job.stage<#K.stages then V.job.stage=V.job.stage+1; V:Refresh() end
    end)
    self.actions = CreateFrame("Frame",nil,w); self.actions:SetSize(505,65); self.actions:SetPoint("BOTTOMRIGHT",-10,14)
    local a = self.actions
    text(a,0,0,53):SetText("Crafts")
    text(a,71,0,216):SetText("Due locally (YYYY-MM-DD HH:MM)")
    self.count = field(a,4,-17,45,"1")
    self.due = field(a,74,-17,159,"")
    self.save = button(a,244,-16,78,"Schedule",function() V:Save() end)
    self.cancel = button(a,325,-16,78,"Cancel",function()
        V.editing=false; V:FillJob(); V:Detail()
    end)
    self.remove = button(a,414,-16,73,"Remove",function()
        for i,j in ipairs(K:State().jobs) do if j==V.job then table.remove(K:State().jobs,i); break end end
        V.job,V.selected=nil,nil; V:Refresh()
    end)
    self.notice = text(a,0,-46,500)
    self.count:SetScript("OnEnterPressed",function(e) e:ClearFocus(); V:Detail() end)
    self.due:SetScript("OnEnterPressed",function(e) e:ClearFocus(); V:Save() end)
    self.foot = text(w,16,-413,309)
    self.foot:SetText("Data by Umbral Market · MarketGhoul · auctionhouse.tk.gg")
    self.sourceLink=field(w,20,-431,285,"https://umbralmarket.com/forever")
    self.sourceLink:SetHeight(17)
    self.sourceLink:SetScript("OnEditFocusGained",function(e) e:HighlightText() end)
    self.sourceLink:SetScript("OnEditFocusLost",function(e) e:SetText("https://umbralmarket.com/forever") end)
end

function V:Open(id)
    self:Build()
    if id then
        self.mode,self.selected,self.job,self.query,self.page = "Markets",id,nil,tostring(id),1
        self.filterIndex=0; self.search:SetText(self.query)
    end
    self.expanded=false
    self:FillJob()
    self.frame:Show(); self:Refresh()
end

function V:FillJob()
    self.editing=false
    self.count:SetText(tostring(self.job and self.job.batches or 1))
    self.due:SetText(date("%Y-%m-%d %H:%M",self.job and self.job.due or time()+3600))
    self.notice:SetText("")
end

function V:Save()
    local batches = tonumber(self.count:GetText())
    local y,m,d,h,min = self.due:GetText():match("^(%d%d%d%d)%-(%d%d)%-(%d%d) (%d%d):(%d%d)$")
    local due
    if y and tonumber(y)>=2000 and tonumber(y)<=2099 then
        due = time({year=tonumber(y),month=tonumber(m),day=tonumber(d),hour=tonumber(h),min=tonumber(min),sec=0})
    end
    if not due or date("%Y-%m-%d %H:%M",due)~=self.due:GetText() or not batches or not K.SaveJob(self.selected,batches,due,self.job) then
        self.notice:SetText("Enter 1–9999 crafts and a valid local date and time."); return
    end
    local recipe=self:Recipe(self.selected)
    K.Track(recipe[3]); for _,mat in ipairs(recipe[5]) do K.Track(mat[1]) end
    self.editing,self.expanded=false,false
    self.mode,self.query,self.page="Schedule","",1; self.search:SetText("")
    if not self.job then self.job=K:State().jobs[#K:State().jobs] end
    self:Refresh()
end

function V:Recipe(id)
    return self.c.catalog.recipes[id] or (K:State().custom or {})[id]
end

function V:Refresh()
    if not self.frame or not self.frame:IsShown() then return end
    local c=K:Context(time()); self.c=c
    local choices = {self.mode=="Recipes" and "All professions" or "All items"}
    local lists, professions = {}, {}
    if self.mode=="Recipes" then
        for _, set in ipairs({c.catalog.recipes,K:State().custom or {}}) do
            for _,r in pairs(set) do professions[r[2]]=true end
        end
        choices[#choices+1]="My learned recipes"
        local sorted={}; for name in pairs(professions) do sorted[#sorted+1]=name end
        table.sort(sorted); for _,v in ipairs(sorted) do choices[#choices+1]=v end
    elseif self.mode=="Markets" then
        lists=K.Shopping()
        for _,l in ipairs(lists) do choices[#choices+1]=l.name end
    end
    self.filterIndex=(self.filterIndex or 0)%#choices
    self.choices=choices
    self.filter:SetDefaultText(choices[self.filterIndex+1]); self.filter:SetShown(self.mode~="Schedule")
    local rows, q={},self.query
    self.sortChoices=self.mode=="Markets" and {"Flips · movement, then profit","Flips · highest profit",
        c.faction.." · item movement","Blackwater · item movement"} or {"Crafts · movement, then margin","Crafts · highest margin"}
    self.sortIndex=self.sorts[self.mode] or 1
    self.sortBy:SetShown(self.mode~="Schedule")
    self.listHeader:SetShown(self.mode=="Schedule")
    self.sortBy:SetDefaultText(self.sortChoices[self.sortIndex])
    local rankedHouse=self.mode=="Markets" and K.houses[self.sortIndex-2]
    local function add(id,name,score,tag,job,movement)
        rows[#rows+1]={id=id,name=name,score=score,tag=tag,job=job,movement=movement}
    end
    if self.mode=="Markets" then
        local ids={}
        for _,h in ipairs(K.houses) do
            for id in pairs(c.public[h] and c.public[h].items or {}) do ids[id]=true end
            for id in pairs(c.books[h] and c.books[h].scans or {}) do ids[id]=true end
        end
        for id in pairs(c.catalog.names) do ids[id]=true end
        for id in pairs(ns.Data.db.auctionatorVendors or {}) do ids[id]=true end
        if tonumber(q) then ids[tonumber(q)]=true end
        local list=lists[self.filterIndex]
        for id in pairs(ids) do
            local name=K.Name(c,id)
            if q=="" or tostring(id)==q or matches(name,q) then
                local keep=not list
                if list then for _,term in ipairs(list.terms) do if matches(name,term) then keep=true; break end end end
                if keep then
                    if rankedHouse then
                        local quote=K.Quote(c,id,rankedHouse)
                        local volume=quote.flowFresh and quote.volume or nil
                        if volume or q~="" or list then add(id,name,volume,volume and (volume.." units"),nil,quote.movement) end
                    else
                        local r=K.Route(c,id)
                        if r or q~="" or list then add(id,name,r and r.gain,r and money(r.gain,true,true),nil,r and r.movement) end
                    end
                end
            end
        end
    elseif self.mode=="Recipes" then
        for _,set in ipairs({c.catalog.recipes,K:State().custom or {}}) do
            for id,r in pairs(set) do
                local book=(K:State().books or {})[r[2]]
                if (self.filterIndex==0 or choices[self.filterIndex+1]==r[2] or
                    (self.filterIndex==1 and book and book.names[r[1]])) and
                    (q=="" or tostring(id)==q or tostring(r[3])==q or matches(r[1],q) or matches(r[2],q)) then
                    local v=K.Craft(c,r,1)
                    local rank=(v.action=="Buy and craft" or v.action=="Craft margin only") and v.gain or nil
                    if rank or q~="" or self.filterIndex~=0 then
                        add(id,r[1],rank,v.gain and money(v.gain,true,true),nil,v.sale and v.sale.movement)
                    end
                end
            end
        end
    else
        for _,job in ipairs(K:State().jobs) do
            local r=self:Recipe(job.id)
            if r and (q=="" or matches(r[1],q)) then
                add(job.id,r[1],-job.due,K.stages[job.stage],job)
            end
        end
    end
    table.sort(rows,function(a,b)
        if (a.score~=nil) ~= (b.score~=nil) then return a.score~=nil end
        if self.mode~="Schedule" and self.sortIndex~=2 and a.score~=nil then
            local am,bm=a.movement or 0,b.movement or 0
            if am~=bm then return am>bm end
        end
        if a.score~=b.score then return (a.score or -math.huge)>(b.score or -math.huge) end
        if a.name~=b.name then return a.name<b.name end
        return tostring(a.id)<tostring(b.id)
    end)
    self.all=rows
    if self.selected then
        local present=false
        for _,row in ipairs(rows) do
            if row.id==self.selected and (not self.job or self.job==row.job) then present=true; break end
        end
        if not present then self.selected,self.job=nil,nil end
    end
    if not self.selected then self.editing=false end
    if not self.selected and rows[1] then self.selected,self.job=rows[1].id,rows[1].job; self:FillJob() end
    for n,b in pairs(self.tabs) do b:SetEnabled(n~=self.mode) end
    self.listHeader:SetText(({Markets="Cross-house profit / unit",Recipes="Craft margin / craft",Schedule="Scheduled crafts"})[self.mode])
    local f,b=c.public.faction,c.public.neutral
    self.status:SetText(f and b and ("Updated "..date("%b %d %H:%M", math.min(f.stamp,b.stamp))) or "Local scans only")
    self:DrawList(); self:Detail()
end

function V:DrawList()
    local pages=math.max(1,math.ceil(#self.all/ROWS)); self.page=math.max(1,math.min(pages,self.page))
    self.prev:SetShown(pages>1); self.next:SetShown(pages>1); self.pages:SetShown(pages>1)
    for i,b in ipairs(self.rows) do
        local row=self.all[(self.page-1)*ROWS+i]; b.row=row; b:SetShown(row~=nil)
        if row then
            b.name:SetText((row.movement and ("["..K.movementGrades[row.movement].."]  ") or "")..row.name)
            b.value:SetText(row.tag or "—")
        end
    end
    self.prev:SetEnabled(self.page>1); self.next:SetEnabled(self.page<pages)
    self.pages:SetText(self.page.." / "..pages)
end

function V:Detail()
    local c,id=self.c,self.selected
    local lines={}
    local function line(s) lines[#lines+1]=s end
    local recipe=self.mode~="Markets" and id and self:Recipe(id)
    local expanded=self.expanded
    local zone=c.zone=="America/Los_Angeles" and "Pacific" or c.zone
    local editing=recipe and self.editing
    self.more:SetText(expanded and "Less detail" or "Details")
    self.sourceLink:SetShown(expanded)
    self.check:SetShown(expanded and self.mode=="Markets" and id~=nil)
    self.track:SetShown(expanded and id~=nil)
    self.budget:SetShown(expanded); self.budgetLabel:SetShown(expanded)
    self.refresh:SetShown(expanded); self.status:SetShown(expanded)
    self.readBook:SetShown(self.mode=="Recipes" and (expanded or self.filterIndex==1))
    self.scan:SetShown(id~=nil and ns.Prices.ahOpen and ns.Prices.venue~=nil)
    self.scan:SetEnabled(not ns.Prices.queue)
    self.actions:SetShown(not not editing)
    self.plan:SetShown(not not (recipe and not editing))
    self.plan:SetText(self.job and "Edit…" or "Schedule…")
    self.nextStage:SetShown(not not (self.job and not editing and self.job.stage<#K.stages))
    local timingID = recipe and recipe[3] or id
    self.track:SetText(AuctionHouseProfitsTimingItems and AuctionHouseProfitsTimingItems[timingID] and "Timing tracked" or "Track timing")
    if not id then
        self.title:SetText(self.mode=="Schedule" and "No scheduled crafts" or (self.query=="" and self.filterIndex==0 and self.sortIndex<=2 and "No profitable opportunities" or "No matches"))
        line(self.mode=="Schedule" and "Choose Schedule… on a recipe." or "Search for an item or recipe to see its prices.")
    elseif self.mode=="Markets" then
        self.title:SetText(K.Name(c,id))
        local r=K.Route(c,id)
        if r then
            line("Buy "..label(c,r.from).." "..money(r.cost).."  →  Sell "..label(c,r.to).." "..money(r.target))
            line("Profit after cut   "..money(r.gain,true,true).." / unit")
        else
            line("No profitable flip within budget at current quotes.")
        end
        local compare, checked = {}, tonumber(self.checkPrice:GetText())
        for _,h in ipairs(K.houses) do
            local q=K.Quote(c,id,h)
            line("")
            line("|cffffd100"..label(c,h).."|r    "..q.action)
            local delta=q.ratio and q.fresh and string.format(" (%+.0f%%)",100*(q.ratio-1)) or ""
            line("Ask "..money(q.ask)..delta.."    Typical "..money(q.typical))
            line(K.movementLabels[q.movement]..(q.flowFresh and q.volume and (" · ~"..q.volume.." sold / 24h") or ""))
            if expanded then
                if q.samples then line(q.samples..(q.dailyBasis and " daily valuations" or " sampled asks")) end
                if q.longDays then line(q.longDays.." days · typical low "..money(q.longLow).." · market value "..money(q.longMarket)) end
                if q.stamp then line(q.source.." · "..date("%b %d %H:%M",q.stamp).." · "..(q.stock or 0).." listed") end
                if q.activeHours and q.hours and q.flowFresh then line("Sales in "..q.activeHours.."/"..q.hours.." observed hours") end
                local week=weeklyLine(q)
                if week then line(week) end
                if q.flowFresh and q.avgListed and q.avgListed>0 and q.volume then
                    line(string.format("Average stock %g · turnover %.2fx",q.avgListed,q.volume/q.avgListed))
                end
                if q.buyHour or q.sellHour then line("Buy "..clockWindow(q.buyHour).." · Sell "..clockWindow(q.sellHour).." ("..(zone or "local")..")") end
                if checked and checked>0 and q.typical then compare[#compare+1]=string.format("%s %+.0f%%",label(c,h),(checked/q.typical-1)*100) end
            end
        end
        self.checkResult:SetText(table.concat(compare,"  ·  "))
        if expanded then
            local vendor,src=K.Vendor(c,id)
            if vendor then line("Buy from vendor "..money(vendor).." / unit · "..src) end
            local item=ns.Analysis.Info(id)
            if item.vendorPays and item.vendorPays>0 then line("Sell to vendor "..money(item.vendorPays).." / unit") end
            local api=Auctionator and Auctionator.PostingHistory
            if api and type(api.GetPriceHistory)=="function" then
                local ok,rows=pcall(api.GetPriceHistory,api,tostring(id))
                if ok and type(rows)=="table" and #rows>0 then
                    line("Your Auctionator postings")
                    for i=#rows,math.max(1,#rows-4),-1 do
                        local entry=rows[i]
                        line("   "..(entry.date or "").." · "..money(entry.price).." × "..(entry.quantity or "?"))
                    end
                end
            end
            if not api then
                local saved = ns.Prices:Imported()
                local posts = saved and saved.postings[id]
                if posts and #posts>0 then
                    line("Your imported Auctionator postings")
                    for i=#posts,math.max(1,#posts-4),-1 do
                        local entry=posts[i]
                        line("   "..date("%Y-%m-%d",entry[1]).." · "..money(entry[2]).." × "..entry[3])
                    end
                end
            end
            local pooled=ns.Prices:DailyHistory(id)
            if pooled[1] then line("Auctionator pooled low–high · "..pooled[1].date.." · "..money(pooled[1].minSeen).."–"..money(pooled[1].maxSeen)) end
        end
    elseif recipe then
        local n=tonumber(self.count:GetText())
        if not n or n<1 or n>9999 or n~=math.floor(n) then n=1 end
        local v=K.Craft(c,recipe,n)
        self.title:SetText(recipe[1])
        if self.job then
            line("|cffffd100"..K.stages[self.job.stage].."|r · "..n..(n==1 and " craft · due " or " crafts · due ")..date("%b %d %H:%M",self.job.due))
        else
            line("|cffffd100"..v.action.."|r"..(v.gain and ("    "..money(v.gain,true,true)..(n==1 and " / craft" or " / batch")) or ""))
        end
        local stage=self.job and self.job.stage
        local raw=v.action=="Sell materials if owned"
        if expanded or not stage or stage==1 then
            line("")
            line(raw and ("Materials if sold   "..money(v.raw)) or ("Materials   "..money(v.cost)))
            for _,mat in ipairs(v.materials) do
                local source=label(c,mat.source or "unknown")
                local info=money(mat.cost).." · "..source
                if raw and mat.sale then info=money(mat.sale.net).." · sell on "..label(c,mat.sale.house) end
                line(mat.units.." × "..K.Name(c,mat.id).."    "..info)
                if expanded and mat.hour then line("   Buy "..clockWindow(mat.hour).." ("..(zone or "local")..")") end
                if expanded and mat.sale and not raw then line("   Sell raw "..money(mat.sale.target).." each · "..label(c,mat.sale.house)) end
            end
        end
        if stage==2 and recipe[3]>0 then line("Craft "..v.qty.." × "..K.Name(c,recipe[3])) end
        if v.sale and (expanded or (not raw and not stage) or stage==3) then
            local q=K.Quote(c,recipe[3],v.sale.house)
            line("")
            line("List "..v.qty.." × "..money(v.sale.target).." on "..label(c,v.sale.house).." · "..K.movementLabels[q.movement])
            if v.sale.hour then line("Sell window "..clockWindow(v.sale.hour).." ("..(zone or "local")..")") end
            if q.flowFresh and q.volume and v.qty>q.volume then line("|cffffd100Batch exceeds 24h sales ("..q.volume.." units).|r") end
        end
        if expanded then
            local book=(K:State().books or {})[recipe[2]]
            line("")
            line(recipe[2]..(book and book.names[recipe[1]] and " · learned" or ""))
            if recipe[3]>0 then
                for _,h in ipairs(K.houses) do
                    local q=K.Quote(c,recipe[3],h)
                    line(label(c,h).." · "..movementLine(q))
                    local week=weeklyLine(q)
                    if week then line(week) end
                    if q.target and v.cost and q.demand then
                        line("Target "..money(q.target).." · batch margin "..money(math.floor(q.target*v.qty*c.keep[h])-v.cost,true,true))
                    end
                end
            end
            if v.raw then line("Raw materials after cuts   "..money(v.raw)) end
            if v.sale then line("Crafted output after cut   "..money(v.sale.net)) end
            if v.floor then line("Break-even listing   "..money(v.floor).." / unit") end
        end
        self.remove:SetShown(self.job~=nil)
        self.save:SetText(self.job and "Save" or "Schedule")
    end
    self.detail:SetText(table.concat(lines,"\n"))
    self.child:SetHeight(math.max(1,self.detail:GetStringHeight()+8))
    self.scroll:SetVerticalScroll(0)
end
