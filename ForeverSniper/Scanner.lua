-- Forever Sniper: auction house scanning and buying
local _, ns = ...

local S = {
    open = false,
    queue = {},         -- AH queries waiting to be sent, one in flight at a time
    job = nil,          -- the query in flight
    results = {},       -- itemID -> { listed, minPrice, quantity, keyString, owner, time, max, market, deal, isCommodity }
    deals = {},         -- itemIDs under max price, best first
    selected = nil,     -- { itemID, keyString, state, listings, max, isCommodity, auto, wantQty }
    quote = nil,        -- commodity purchase waiting for the server's price
    pendingBuys = {},   -- item buyouts sent, waiting for confirmation
    session = { bought = 0, spent = 0 },
    alerted = {},       -- "itemID:price" already announced this AH visit
    resolvedAt = {},    -- itemID -> GetTime() of the last name lookup
    nameResults = nil,  -- AH name search for the Watchlist tab
}
ns.Scanner = S

local JOB_TIMEOUT = 10
local KEYS_PER_QUERY = 50
local MAX_KEYS_PER_ITEM = 12
local MAX_PAGES = 5
-- The server allows about 100 item searches (SendSearchQuery) a minute. TSM
-- and Blizzard's window count against the same limit, so stay under it.
local SEARCH_LIMIT, SEARCH_WINDOW = 90, 60
-- Auto-scan waits this long after you search the AH yourself, so it doesn't
-- swap your results in Blizzard's window for the watchlist.
local USER_PAUSE = 30

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function BrowseSorts()
    local O = Enum.AuctionHouseSortOrder
    return { { sortOrder = O.Price, reverseSort = false }, { sortOrder = O.Name, reverseSort = false } }
end

local function ItemSorts()
    local O = Enum.AuctionHouseSortOrder
    return { { sortOrder = O.Buyout, reverseSort = false }, { sortOrder = O.Bid, reverseSort = false } }
end

local function QualityFilters()
    local F = Enum.AuctionHouseFilter
    return { F.PoorQuality, F.CommonQuality, F.UncommonQuality, F.RareQuality, F.EpicQuality, F.LegendaryQuality }
end

function S.KeyString(key)
    return ("%d:%d:%d:%d"):format(key.itemID, key.itemLevel or 0, key.itemSuffix or 0, key.battlePetSpeciesID or 0)
end

function S.KeyFromString(text)
    local id, level, suffix, pet = (text or ""):match("^(%d+):(%d+):(%d+):(%d+)$")
    if not id then return nil end
    return C_AuctionHouse.MakeItemKey(tonumber(id), tonumber(level), tonumber(suffix), tonumber(pet))
end

function S.SetStatus(text, color)
    S.status = text and { text = text, color = color } or nil
    ns.Fire("STATUS")
end

local function Label(itemID)
    return ns.ItemLink(itemID) or ns.ItemLabel(itemID)
end

-- Remember which item keys an item shows up under (item level / random suffix).
local function LearnKey(itemID, keyString)
    local entry = ns.db.watch[itemID]
    if not entry then return end
    entry.keys = entry.keys or {}
    for _, known in ipairs(entry.keys) do
        if known == keyString then return end
    end
    if #entry.keys < MAX_KEYS_PER_ITEM then
        entry.keys[#entry.keys + 1] = keyString
    end
end

-- Item keys to ask for. Until we've seen an item on the AH we try the plain key
-- (what Blizzard uses for commodities) and the key with the item's level.
local function KeysFor(itemID)
    local keys = {}
    local entry = ns.db.watch[itemID]
    if entry and entry.keys and #entry.keys > 0 then
        for _, text in ipairs(entry.keys) do
            local key = S.KeyFromString(text)
            if key then keys[#keys + 1] = key end
        end
    end
    if #keys == 0 then
        keys[1] = C_AuctionHouse.MakeItemKey(itemID)
        local itemLevel = select(4, C_Item.GetItemInfo(itemID))
        if itemLevel and itemLevel > 0 then
            keys[2] = C_AuctionHouse.MakeItemKey(itemID, itemLevel)
        end
    end
    return keys
end

-- Cheapest price relative to market value (or max price). Lower = better deal.
function S.Ratio(itemID)
    local res = S.results[itemID]
    if not res or not res.minPrice then return math.huge end
    local base = res.market or res.max
    if not base or base <= 0 then return math.huge end
    return res.minPrice / base
end

-- Best deal first; ties by name, like the list in the window.
local function ByRatio(a, b)
    local ra, rb = S.Ratio(a), S.Ratio(b)
    if ra ~= rb then return ra < rb end
    local na, nb = ns.ItemName(a) or "", ns.ItemName(b) or ""
    if na ~= nb then return na < nb end
    return a < b
end

--------------------------------------------------------------------------------
-- Query queue
--------------------------------------------------------------------------------
-- Browse queries (scan, name lookups) all deliver results through the same
-- AUCTION_HOUSE_BROWSE_RESULTS_UPDATED event, so only one may be in flight.
-- If something else (Blizzard's AH window, TSM) sends one, ours waits.

local function BrowseBlocked()
    return S.foreignUntil ~= nil and GetTime() < S.foreignUntil
end

S.searchTimes = {}

-- Item searches left in the current minute (ours and everyone else's).
function S.SearchesLeft()
    local now, times = GetTime(), S.searchTimes
    while times[1] and now - times[1] >= SEARCH_WINDOW do
        table.remove(times, 1)
    end
    return SEARCH_LIMIT - #times
end

for _, name in ipairs({ "SendSearchQuery", "SendSellSearchQuery" }) do
    if C_AuctionHouse and C_AuctionHouse[name] then
        hooksecurefunc(C_AuctionHouse, name, function()
            table.insert(S.searchTimes, GetTime())
        end)
    end
end

-- Seconds left on the auto-scan pause after your own AH searches (nil = not paused).
function S.UserPause()
    if not S.userBrowseAt then return nil end
    local left = S.userBrowseAt + USER_PAUSE - GetTime()
    if left <= 0 then
        S.userBrowseAt = nil
        return nil
    end
    return left
end

function S.Pump()
    if S.job or not S.open then return end
    local job = S.queue[1]
    if not job then return end
    if job.kind == "browse" and BrowseBlocked() then return end
    if job.kind == "search" and S.SearchesLeft() <= 0 then return end
    if not C_AuctionHouse.IsThrottledMessageSystemReady() then return end
    table.remove(S.queue, 1)
    S.job = job
    job.sentAt = GetTime()
    S.sending = true
    local ok, err = pcall(job.send, job)
    S.sending = false
    if not ok then
        S.job = nil
        S.SetStatus("Auction house query failed: " .. tostring(err), ns.RED)
        if job.done then job.done(job, false) end
        return S.Pump()
    end
    ns.Fire("STATUS")
end

local function Enqueue(job, front)
    if front then
        table.insert(S.queue, 1, job)
    else
        S.queue[#S.queue + 1] = job
    end
    S.Pump()
end

local function Finish(job, ok)
    if S.job ~= job then return end
    S.job = nil
    if job.done then job.done(job, ok) end
    ns.Fire("STATUS")
    S.Pump()
end

local function DropQueued(predicate)
    for i = #S.queue, 1, -1 do
        if predicate(S.queue[i]) then
            table.remove(S.queue, i)
        end
    end
end

local function OnForeignBrowseQuery()
    if S.sending then return end
    S.foreignUntil = GetTime() + 3
    -- The AH window's own query right after opening isn't you searching.
    if S.open and S.openedAt and GetTime() - S.openedAt > 3 then
        S.userBrowseAt = GetTime()
    end
    local job = S.job
    if job and job.kind == "browse" then
        S.job = nil
        job.retries = (job.retries or 0) + 1
        if job.retries <= 3 then
            table.insert(S.queue, 1, job)
        elseif job.done then
            job.done(job, false)
        end
    end
end

for _, name in ipairs({ "SendBrowseQuery", "SearchForItemKeys", "SearchForFavorites" }) do
    if C_AuctionHouse and C_AuctionHouse[name] then
        hooksecurefunc(C_AuctionHouse, name, OnForeignBrowseQuery)
    end
end

--------------------------------------------------------------------------------
-- Browse results
--------------------------------------------------------------------------------

-- Needs another page? Then ask for it and wait for AUCTION_HOUSE_BROWSE_RESULTS_ADDED.
local function NeedsMorePages(job, maxPages)
    if C_AuctionHouse.HasFullBrowseResults() or (job.pages or 0) >= maxPages then
        return false
    end
    job.pages = (job.pages or 0) + 1
    job.sentAt = GetTime()
    C_AuctionHouse.RequestMoreBrowseResults()
    return true
end

-- itemID -> { minPrice, quantity, keyString, owner } for results whose item passes filter
local function Aggregate(filter)
    local found = {}
    for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
        local key = r.itemKey
        local id = key and key.itemID
        if id and filter(id) then
            local keyString = S.KeyString(key)
            local agg = found[id]
            if not agg then
                agg = { keys = {}, quantity = 0 }
                found[id] = agg
            end
            if not agg.keys[keyString] then
                agg.keys[keyString] = true
                agg.quantity = agg.quantity + (r.totalQuantity or 0)
                local price = r.minPrice
                if price and price > 0 and (not agg.minPrice or price < agg.minPrice) then
                    agg.minPrice = price
                    agg.keyString = keyString
                end
                agg.keyString = agg.keyString or keyString
                if r.containsOwnerItem then agg.owner = true end
            end
        end
    end
    return found
end

local function StoreResult(id, agg, now)
    local prev = S.results[id]
    local res = { time = now, isCommodity = prev and prev.isCommodity }
    if agg and agg.quantity > 0 then
        res.listed = true
        res.minPrice = agg.minPrice
        res.quantity = agg.quantity
        res.keyString = agg.keyString
        res.owner = agg.owner
        for keyString in pairs(agg.keys) do
            LearnKey(id, keyString)
        end
    else
        res.listed = false
    end
    S.results[id] = res
end

-- Scan and name-lookup jobs: every item in job.ids gets a fresh result.
local function ProcessScan(job)
    if NeedsMorePages(job, MAX_PAGES) then return end
    local found = Aggregate(function(id) return job.ids[id] end)
    local now = GetTime()
    for id in pairs(job.ids) do
        if ns.db.watch[id] then
            StoreResult(id, found[id], now)
        end
    end
    Finish(job, true)
end

-- Watchlist search on the AH: show what's there, and refresh any watched items in it.
local function ProcessNameSearch(job)
    if NeedsMorePages(job, 1) then return end
    local found = Aggregate(function() return true end)
    local now = GetTime()
    local items = {}
    for id, agg in pairs(found) do
        items[#items + 1] = { itemID = id, minPrice = agg.minPrice, quantity = agg.quantity }
        ns.TSM.AddKnownItem(id)
        if ns.db.watch[id] then
            StoreResult(id, agg, now)
        end
    end
    table.sort(items, function(a, b)
        local na, nb = ns.ItemName(a.itemID) or "", ns.ItemName(b.itemID) or ""
        if na ~= nb then return na < nb end
        return a.itemID < b.itemID
    end)
    if S.nameResults and S.nameResults.text == job.text then
        S.nameResults.items = items
        S.nameResults.loading = false
    end
    Finish(job, true)
    S.Evaluate()
    ns.Fire("NAME_RESULTS")
end

local function SendNameQuery(job)
    C_AuctionHouse.SendBrowseQuery({ searchString = job.text, sorts = BrowseSorts(), filters = QualityFilters() })
end

local function OnBrowseResults()
    local job = S.job
    if job and job.kind == "browse" then
        job.onResults(job)
    else
        -- Somebody else's results: the way is clear for ours.
        S.foreignUntil = nil
        S.Pump()
    end
end

ns.RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", OnBrowseResults)
ns.RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", OnBrowseResults)
ns.RegisterEvent("AUCTION_HOUSE_BROWSE_FAILURE", function()
    local job = S.job
    if job and job.kind == "browse" then
        Finish(job, false)
    end
end)
ns.RegisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY", function()
    S.Pump()
end)

--------------------------------------------------------------------------------
-- Scanning
--------------------------------------------------------------------------------

function S.IsScanning()
    return S.scanning ~= nil
end

function S.StartScan(manual)
    if not S.open then
        if manual then S.SetStatus("Open the auction house to scan.", ns.ORANGE) end
        return false
    end
    if S.scanning then return false end
    if manual then S.userBrowseAt = nil end
    local ids = ns.WatchIDs()
    if #ids == 0 then
        if manual then S.SetStatus("Your watchlist is empty. Add items on the Watchlist tab.", ns.ORANGE) end
        S.nextScan = nil
        return false
    end

    local chunks, current = {}, nil
    for _, id in ipairs(ids) do
        local keys = KeysFor(id)
        if not current or #current.keys + #keys > KEYS_PER_QUERY then
            current = { keys = {}, ids = {} }
            chunks[#chunks + 1] = current
        end
        for _, key in ipairs(keys) do
            current.keys[#current.keys + 1] = key
        end
        current.ids[id] = true
    end

    local scan = { total = #chunks, done = 0, started = GetTime() }
    S.scanning = scan
    for _, chunk in ipairs(chunks) do
        Enqueue({
            kind = "browse",
            type = "scan",
            keys = chunk.keys,
            ids = chunk.ids,
            send = function(job) C_AuctionHouse.SearchForItemKeys(job.keys, BrowseSorts()) end,
            onResults = ProcessScan,
            done = function()
                if S.scanning ~= scan then return end
                scan.done = scan.done + 1
                if scan.done >= scan.total then
                    S.OnScanComplete()
                end
            end,
        })
    end
    ns.Fire("STATUS")
    return true
end

function S.OnScanComplete()
    S.scanning = nil
    S.lastScan = GetTime()
    if ns.settings.autoScan then
        S.nextScan = GetTime() + math.max(ns.MIN_INTERVAL, ns.settings.interval)
    else
        S.nextScan = nil
    end
    S.Evaluate()
    -- Keep the selected item's listings fresh so a Buy press doesn't hit sold auctions.
    local sel = S.selected
    local res = sel and S.results[sel.itemID]
    if sel and sel.state == "ready" and res and res.listed and not S.quote then
        S.LoadListings()
    end
    S.QueueResolve()
    ns.Fire("STATUS")
end

-- Items the key search can't find (random suffixes, odd item levels) get one
-- AH search by name, which teaches us their real item keys.
function S.QueueResolve()
    local now = GetTime()
    for _, id in ipairs(ns.WatchIDs()) do
        local entry = ns.db.watch[id]
        local res = S.results[id]
        local last = S.resolvedAt[id]
        local keyCount = entry.keys and #entry.keys or 0
        local due = false
        if keyCount == 0 and res and not res.listed then
            due = not last or now - last > 600
        elseif keyCount > 1 then
            due = not last or now - last > 900
        end
        if due then
            local name = ns.ItemName(id)
            if name then
                S.resolvedAt[id] = now
                Enqueue({
                    kind = "browse",
                    type = "resolve",
                    text = name,
                    ids = { [id] = true },
                    send = SendNameQuery,
                    onResults = ProcessScan,
                    done = function(_, ok)
                        if ok then S.Evaluate() end
                    end,
                })
                return
            end
        end
    end
end

--------------------------------------------------------------------------------
-- Deals
--------------------------------------------------------------------------------

function S.RefreshDeals()
    local deals = {}
    for id, res in pairs(S.results) do
        if res.deal and ns.db.watch[id] then
            deals[#deals + 1] = id
        end
    end
    table.sort(deals, ByRatio)
    S.deals = deals
end

function S.Alert(ids)
    table.sort(ids, ByRatio)
    local settings = ns.settings
    if settings.sound then
        PlaySound(SOUNDKIT.RAID_WARNING)
    end
    if settings.flash then
        FlashClientIcon()
    end
    if settings.chat then
        for i = 1, math.min(3, #ids) do
            local res = S.results[ids[i]]
            local extra = ""
            if res.market and res.market > 0 then
                extra = (" (%d%% of market)"):format(math.floor(res.minPrice / res.market * 100 + 0.5))
            end
            if res.owner then
                extra = extra .. " - might be yours"
            end
            ns.Print(("Deal: %s for %s%s"):format(Label(ids[i]), ns.Money(res.minPrice), extra))
        end
        if #ids > 3 then
            ns.Print(("...and %d more deals."):format(#ids - 3))
        end
    end
end

-- Re-price everything against current settings and TSM prices.
function S.Evaluate()
    local fresh = {}
    for id, res in pairs(S.results) do
        if not ns.db.watch[id] then
            S.results[id] = nil
        else
            res.max, res.maxErr, res.vendor = ns.MaxPrice(id)
            res.market = ns.MarketValue(id)
            res.deal = (res.listed and res.minPrice ~= nil and res.max ~= nil and res.minPrice <= res.max) or false
            if res.deal then
                local signature = id .. ":" .. res.minPrice
                if not S.alerted[signature] then
                    S.alerted[signature] = true
                    fresh[#fresh + 1] = id
                end
            end
        end
    end
    S.RefreshDeals()
    if #fresh > 0 and S.open then
        S.Alert(fresh)
    end
    -- Load the best deal's listings in advance so the first Buy press buys.
    local sel = S.selected
    if S.open and S.deals[1] then
        local selRes = sel and S.results[sel.itemID]
        if not sel or (sel.auto and not (selRes and selRes.deal)) then
            S.Select(S.deals[1], true)
        end
    end
    ns.Fire("RESULTS")
end

--------------------------------------------------------------------------------
-- Listings of the selected item
--------------------------------------------------------------------------------

function S.Select(itemID, auto)
    if S.quote and S.quote.state ~= "buying" then
        pcall(C_AuctionHouse.CancelCommoditiesPurchase)
        S.quote = nil
    end
    local res = S.results[itemID]
    S.selected = { itemID = itemID, auto = auto, state = "idle", keyString = res and res.keyString }
    if S.open and res and res.listed and res.keyString then
        S.LoadListings()
    end
    ns.Fire("SELECTED")
end

function S.LoadListings()
    local sel = S.selected
    if not sel or not S.open then return end
    local res = S.results[sel.itemID]
    if res and res.keyString then
        sel.keyString = res.keyString
    end
    if not sel.keyString then return end
    local key = S.KeyFromString(sel.keyString)
    if not key then return end
    sel.state = "loading"
    DropQueued(function(job) return job.kind == "search" end)
    Enqueue({
        kind = "search",
        itemID = sel.itemID,
        key = key,
        send = function(job) C_AuctionHouse.SendSearchQuery(job.key, ItemSorts(), true) end,
        done = function(_, ok)
            if not ok and S.selected == sel and sel.state == "loading" then
                sel.state = "failed"
                ns.Fire("SELECTED")
            end
        end,
    }, true)
    ns.Fire("SELECTED")
end

-- Commodities: buy as many as are under max and affordable (or wantQty).
function S.PlanCommodity(sel)
    local money = GetMoney()
    local want = sel.wantQty
    local qty, cost = 0, 0
    local underMax = 0
    for _, listing in ipairs(sel.listings or {}) do
        if not sel.max or listing.price > sel.max then break end
        underMax = underMax + listing.qty
        local take = listing.qty
        if want then take = math.min(take, want - qty) end
        take = math.min(take, math.floor((money - cost) / listing.price))
        if take > 0 then
            qty = qty + take
            cost = cost + take * listing.price
        end
        if (want and qty >= want) or take < listing.qty then break end
    end
    return qty, cost, underMax
end

-- Item auctions: the cheapest one still under max.
function S.NextListing(sel)
    for _, listing in ipairs(sel.listings or {}) do
        if listing.qty > 0 and sel.max and listing.price <= sel.max then
            return listing
        end
    end
end

function S.ReadListings(isCommodity, itemKey)
    local sel = S.selected
    if not sel then return end
    local id = sel.itemID
    local list = {}
    if isCommodity then
        local n = C_AuctionHouse.GetNumCommoditySearchResults(id) or 0
        for i = 1, n do
            local r = C_AuctionHouse.GetCommoditySearchResultInfo(id, i)
            if r and r.unitPrice and r.unitPrice > 0 then
                local available = (r.quantity or 0) - (r.numOwnerItems or 0)
                if available > 0 then
                    list[#list + 1] = { price = r.unitPrice, qty = available, auctionID = r.auctionID }
                end
            end
        end
    else
        local key = itemKey or S.KeyFromString(sel.keyString)
        local n = key and C_AuctionHouse.GetNumItemSearchResults(key) or 0
        for i = 1, n do
            local r = C_AuctionHouse.GetItemSearchResultInfo(key, i)
            if r and r.buyoutAmount and r.buyoutAmount > 0 and not r.containsOwnerItem and not r.containsAccountItem then
                list[#list + 1] = { price = r.buyoutAmount, qty = math.max(1, r.quantity or 1), auctionID = r.auctionID, link = r.itemLink }
            end
        end
    end
    table.sort(list, function(a, b) return a.price < b.price end)

    sel.isCommodity = isCommodity
    sel.listings = list
    sel.max = ns.MaxPrice(id)
    sel.state = "ready"

    local res = S.results[id]
    if res then
        res.isCommodity = isCommodity
        local total = 0
        for _, listing in ipairs(list) do total = total + listing.qty end
        res.quantity = total
        res.listed = list[1] ~= nil
        res.minPrice = list[1] and list[1].price or nil
        res.max = sel.max
        res.deal = (res.listed and sel.max ~= nil and res.minPrice <= sel.max) or false
        res.time = GetTime()
    end
    S.RefreshDeals()
    ns.Fire("SELECTED")
    ns.Fire("RESULTS")
    if sel.auto and not (res and res.deal) then
        S.NextDeal()
    end
end

local function OnSearchResults(isCommodity, itemID, itemKey)
    local job = S.job
    local sel = S.selected
    if job and job.kind == "search" and job.itemID == itemID then
        if sel and sel.itemID == itemID then
            S.ReadListings(isCommodity, itemKey)
        end
        Finish(job, true)
    elseif sel and sel.itemID == itemID and sel.state == "ready" then
        -- The server pushes fresh listings after a purchase.
        S.ReadListings(isCommodity, itemKey)
    end
end

ns.RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
    if itemKey and itemKey.itemID then
        OnSearchResults(false, itemKey.itemID, itemKey)
    end
end)

ns.RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED", function(itemID)
    OnSearchResults(true, itemID)
end)

-- Select the next deal that isn't the current one.
function S.NextDeal()
    S.RefreshDeals()
    local current = S.selected and S.selected.itemID
    for _, id in ipairs(S.deals) do
        if id ~= current then
            S.Select(id, true)
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------------
-- Buying (must come from a click or key press)
--------------------------------------------------------------------------------

local function BuyCommodity(sel)
    local q = S.quote
    if q and q.itemID == sel.itemID then
        if q.state == "quoting" or q.state == "buying" then return end
        if q.state == "ready" then
            if q.ok and C_AuctionHouse.GetQuoteDurationRemaining() > 0 then
                C_AuctionHouse.ConfirmCommoditiesPurchase(q.itemID, q.qty)
                q.state = "buying"
                S.SetStatus(("Buying %d x %s for %s..."):format(q.qty, Label(q.itemID), ns.Money(q.total)))
            else
                pcall(C_AuctionHouse.CancelCommoditiesPurchase)
                S.quote = nil
                S.SetStatus(q.ok and "The price quote ran out. Press Buy again." or "Price went above your max, purchase cancelled.", ns.ORANGE)
                S.LoadListings()
            end
            ns.Fire("SELECTED")
            return
        end
    end

    local qty, cost, underMax = S.PlanCommodity(sel)
    if qty <= 0 then
        if underMax > 0 then
            S.SetStatus("Not enough gold for those.", ns.RED)
        elseif not S.NextDeal() then
            S.SetStatus("Nothing left under your max price.", ns.GRAY)
        end
        return
    end
    C_AuctionHouse.StartCommoditiesPurchase(sel.itemID, qty)
    S.quote = { itemID = sel.itemID, qty = qty, expected = cost, max = sel.max, state = "quoting", time = GetTime() }
    S.SetStatus("Getting the final price...")
    ns.Fire("SELECTED")
end

function S.Buy()
    if not S.open then
        S.SetStatus("Open the auction house first.", ns.ORANGE)
        return
    end
    local sel = S.selected
    if not sel or sel.state == "idle" then
        if S.deals[1] then
            S.Select(S.deals[1], true)
        else
            S.SetStatus("No deals right now.", ns.GRAY)
        end
        return
    end
    if sel.state == "loading" then return end
    if sel.state == "failed" then
        S.LoadListings()
        return
    end
    if sel.isCommodity then
        BuyCommodity(sel)
        return
    end

    local listing = S.NextListing(sel)
    if not listing then
        if not S.NextDeal() then
            S.SetStatus("Nothing left under your max price.", ns.GRAY)
        end
        return
    end
    if GetMoney() < listing.price then
        S.SetStatus("Not enough gold for that one.", ns.RED)
        return
    end
    C_AuctionHouse.PlaceBid(listing.auctionID, listing.price)
    listing.qty = listing.qty - 1
    S.pendingBuys[#S.pendingBuys + 1] = { auctionID = listing.auctionID, price = listing.price, itemID = sel.itemID, time = GetTime() }
    S.SetStatus(("Buying %s for %s..."):format(Label(sel.itemID), ns.Money(listing.price)))
    ns.Fire("SELECTED")
end

-- What the Buy button should say right now. Returns text, enabled.
function S.BuyButtonState()
    if not S.open then return "Buy", false end
    local sel = S.selected
    if not sel or sel.state == "idle" then
        if S.deals[1] then return "Load best deal", true end
        return "No deals", false
    end
    if sel.state == "loading" then return "Loading listings...", false end
    if sel.state == "failed" then return "Retry", true end
    if sel.isCommodity then
        local q = S.quote
        if q and q.itemID == sel.itemID then
            if q.state == "quoting" then return "Getting price...", false end
            if q.state == "buying" then return "Buying...", false end
            if q.state == "ready" then
                if q.ok then return ("Confirm %d for %s"):format(q.qty, ns.ShortMoney(q.total)), true end
                return "Price went up: cancel", true
            end
        end
        local qty, cost = S.PlanCommodity(sel)
        if qty > 0 then return ("Buy %d for %s"):format(qty, ns.ShortMoney(cost)), true end
    else
        local listing = S.NextListing(sel)
        if listing then return "Buy for " .. ns.ShortMoney(listing.price), true end
    end
    if #S.deals > 1 or (S.deals[1] and S.deals[1] ~= sel.itemID) then
        return "Next deal", true
    end
    return "Nothing under max", false
end

ns.RegisterEvent("AUCTION_HOUSE_PURCHASE_COMPLETED", function(auctionID)
    for i, pending in ipairs(S.pendingBuys) do
        if pending.auctionID == auctionID then
            table.remove(S.pendingBuys, i)
            S.session.bought = S.session.bought + 1
            S.session.spent = S.session.spent + pending.price
            S.SetStatus(("Bought %s for %s."):format(Label(pending.itemID), ns.Money(pending.price)), ns.GREEN)
            return
        end
    end
end)

ns.RegisterEvent("COMMODITY_PRICE_UPDATED", function(unitPrice, totalPrice)
    local q = S.quote
    if not q or q.state ~= "quoting" then return end
    q.unit, q.total = unitPrice, totalPrice
    -- Average must stay under max, and at most 5% above what the listings showed.
    q.ok = q.max ~= nil and totalPrice <= q.max * q.qty and totalPrice <= q.expected * 1.05 and GetMoney() >= totalPrice
    q.state = "ready"
    if q.ok then
        S.SetStatus(("Press Buy again to confirm %d for %s."):format(q.qty, ns.Money(totalPrice)))
    else
        S.SetStatus(("Price is now %s each, above your max. Press Buy to cancel."):format(ns.Money(unitPrice)), ns.ORANGE)
    end
    ns.Fire("SELECTED")
end)

ns.RegisterEvent("COMMODITY_PRICE_UNAVAILABLE", function()
    if not S.quote then return end
    S.quote = nil
    S.SetStatus("Those listings are gone.", ns.ORANGE)
    S.LoadListings()
end)

ns.RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED", function()
    local q = S.quote
    if not q then return end
    S.session.bought = S.session.bought + q.qty
    S.session.spent = S.session.spent + (q.total or 0)
    S.SetStatus(("Bought %d x %s for %s."):format(q.qty, Label(q.itemID), ns.Money(q.total)), ns.GREEN)
    S.quote = nil
    S.LoadListings()
end)

ns.RegisterEvent("COMMODITY_PURCHASE_FAILED", function()
    if not S.quote then return end
    S.quote = nil
    S.SetStatus("Purchase failed.", ns.RED)
    S.LoadListings()
end)

-- A buyout we just sent failed: drop it and reload the listings.
local lastFailAt
local function FailLatestBuy(text)
    local now = GetTime()
    if lastFailAt and now - lastFailAt < 0.5 then return end -- same failure, reported twice
    local recent = S.pendingBuys[#S.pendingBuys]
    if not recent or now - recent.time >= 5 then return end
    lastFailAt = now
    table.remove(S.pendingBuys)
    S.SetStatus(text, ns.RED)
    S.refreshAt = now + 0.3
end

-- Error texts that mean "this buyout didn't go through".
local BUY_ERRORS = {}
for _, key in ipairs({ "ERR_ITEM_NOT_FOUND", "ERR_AUCTION_DATABASE_ERROR", "ERR_AUCTION_HIGHER_BID",
        "ERR_AUCTION_BID_OWN", "ERR_NOT_ENOUGH_MONEY", "ERR_ITEM_MAX_COUNT" }) do
    local text = _G[key]
    if type(text) == "string" then BUY_ERRORS[text] = true end
end

ns.RegisterEvent("UI_ERROR_MESSAGE", function(_, message)
    -- Forever can hand addons this text as a secret value, which can't be compared.
    if issecretvalue and issecretvalue(message) then return end
    if type(message) == "string" and BUY_ERRORS[message] then
        FailLatestBuy(message)
    end
end)

ns.RegisterEvent("AUCTION_HOUSE_SHOW_ERROR", function()
    FailLatestBuy("That auction is gone or couldn't be bought.")
end)

--------------------------------------------------------------------------------
-- AH name search (Watchlist tab)
--------------------------------------------------------------------------------

function S.NameSearch(text)
    if not S.open then return false end
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if #text < 2 then return false end
    DropQueued(function(job) return job.type == "name" end)
    S.nameResults = { text = text, loading = true, items = {} }
    Enqueue({
        kind = "browse",
        type = "name",
        text = text,
        send = SendNameQuery,
        onResults = ProcessNameSearch,
        done = function(_, ok)
            if not ok and S.nameResults and S.nameResults.text == text then
                S.nameResults.loading = false
                S.nameResults.failed = true
                ns.Fire("NAME_RESULTS")
            end
        end,
    }, true)
    ns.Fire("NAME_RESULTS")
    return true
end

--------------------------------------------------------------------------------
-- Status line
--------------------------------------------------------------------------------

function S.StatusLine()
    local now = GetTime()
    if not S.open then
        if S.lastScan then
            return ("Auction house closed. Last scan %s ago."):format(ns.FormatAge(now - S.lastScan))
        end
        return "Open the auction house to start sniping."
    end
    if S.scanning then
        local scan = S.scanning
        if scan.total > 1 then
            return ("Scanning %d items (%d/%d)..."):format(ns.WatchCount(), scan.done, scan.total)
        end
        return ("Scanning %d items..."):format(ns.WatchCount())
    end
    local parts = {}
    if S.lastScan then
        parts[#parts + 1] = ("Scanned %s ago"):format(ns.FormatAge(now - S.lastScan))
        parts[#parts + 1] = #S.deals == 1 and "1 deal" or (#S.deals .. " deals")
    else
        parts[#parts + 1] = "Not scanned yet"
    end
    local pause = ns.settings.autoScan and S.UserPause()
    if pause then
        parts[#parts + 1] = ("auto-scan paused %ds while you search the AH"):format(math.ceil(pause))
    elseif ns.settings.autoScan and S.nextScan then
        parts[#parts + 1] = ("next scan in %ds"):format(math.max(0, math.ceil(S.nextScan - now)))
    elseif not ns.settings.autoScan then
        parts[#parts + 1] = "auto-scan off"
    end
    return table.concat(parts, " - ")
end

--------------------------------------------------------------------------------
-- AH open / close, timers
--------------------------------------------------------------------------------

ns.RegisterEvent("AUCTION_HOUSE_SHOW", function()
    S.open = true
    S.alerted = {}
    S.queue = {}
    S.job = nil
    S.quote = nil
    S.pendingBuys = {}
    S.selected = nil
    S.userBrowseAt = nil
    S.openedAt = GetTime()
    -- Let the AH window send its own opening query first.
    S.foreignUntil = GetTime() + 1.5
    S.nextScan = ns.settings.autoScan and (GetTime() + 2) or nil
    ns.Fire("AH_OPEN")
    ns.Fire("STATUS")
end)

ns.RegisterEvent("AUCTION_HOUSE_CLOSED", function()
    if not S.open then return end
    S.open = false
    S.queue = {}
    S.job = nil
    S.scanning = nil
    S.quote = nil
    S.nextScan = nil
    S.selected = nil
    S.nameResults = nil
    ns.Fire("AH_CLOSED")
    ns.Fire("SELECTED")
    ns.Fire("STATUS")
end)

ns.On("WATCH_CHANGED", function(itemID)
    if not ns.db.watch[itemID] then
        S.results[itemID] = nil
        if S.selected and S.selected.itemID == itemID then
            S.selected = nil
            ns.Fire("SELECTED")
        end
        S.RefreshDeals()
    else
        local res = S.results[itemID]
        if res then
            S.Evaluate()
        elseif S.open and ns.settings.autoScan and not S.scanning then
            -- Scan soon so the new item shows up.
            S.nextScan = math.min(S.nextScan or math.huge, GetTime() + 1)
        end
    end
    ns.Fire("RESULTS")
end)

ns.On("SETTINGS_CHANGED", function()
    if S.open and ns.settings.autoScan and not S.scanning and not S.nextScan then
        S.nextScan = GetTime() + 1
    elseif not ns.settings.autoScan then
        S.nextScan = nil
    end
    S.Evaluate()
    ns.Fire("STATUS")
end)

local function Tick()
    local now = GetTime()
    local job = S.job
    if job and now - job.sentAt > JOB_TIMEOUT then
        Finish(job, false)
    end
    if S.foreignUntil and now >= S.foreignUntil then
        S.foreignUntil = nil
    end
    if not S.job and S.queue[1] then
        S.Pump()
    end
    if S.refreshAt and now >= S.refreshAt then
        S.refreshAt = nil
        if S.selected and S.selected.state == "ready" then
            S.LoadListings()
        end
    end
    if S.open and ns.settings.autoScan and not S.scanning and S.nextScan and now >= S.nextScan and not S.UserPause() then
        if ns.WatchCount() > 0 then
            S.StartScan(false)
        else
            S.nextScan = now + 5
        end
    end
    for i = #S.pendingBuys, 1, -1 do
        if now - S.pendingBuys[i].time > 30 then
            table.remove(S.pendingBuys, i)
        end
    end
end

ns.On("LOGIN", function()
    C_Timer.NewTicker(0.25, Tick)
end)
