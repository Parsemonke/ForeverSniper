-- Forever Sniper: TradeSkillMaster bridge (prices, data age reminder, item search index)
local _, ns = ...

local T = {
    times = {},      -- AppHelper tag -> downloadTime (unix seconds)
    lastSync = nil,  -- when the TSM desktop app last synced (unix seconds)
    itemIDs = {},    -- every item ID found in your TSM AuctionDB data
    captured = false,
}
ns.TSM = T

-- Realm (or per-faction AH) data: minBuyout / market value. This is what goes stale.
local REALM_TAGS = {
    AUCTIONDB_NON_COMMODITY_DATA = true,
    AUCTIONDB_NON_COMMODITY_SCAN_STAT = true,
    AUCTIONDB_COMMODITY_DATA = true,
    AUCTIONDB_COMMODITY_SCAN_STAT = true,
}
-- Tags whose item lists feed the item search.
local ITEM_LIST_TAGS = {
    AUCTIONDB_NON_COMMODITY_DATA = true,
    AUCTIONDB_COMMODITY_DATA = true,
    AUCTIONDB_REGION_STAT = true,
}

--------------------------------------------------------------------------------
-- Capture TSM's app data as it loads
--------------------------------------------------------------------------------
-- TradeSkillMaster_AppHelper's AppData.lua hands every data block to the global
-- TSM_APPHELPER_LOAD_DATA(tag, realmOrRegion, data). Each block starts with
-- "return {downloadTime=<unix time>,...". We load after TSM (OptionalDeps) and
-- before TradeSkillMaster_AppHelper (alphabetical), so we see every block.

local function Capture(tag, realmOrRegion, data)
    if type(tag) ~= "string" or type(data) ~= "string" then return end
    local head = data:sub(1, 400)
    if tag == "APP_INFO" then
        T.lastSync = tonumber(head:match("lastSync=(%d+)"))
        return
    end
    local downloadTime = tonumber(head:match("downloadTime=(%d+)"))
    if downloadTime then
        T.times[tag] = downloadTime
        T.captured = true
    end
    if ITEM_LIST_TAGS[tag] then
        local ids = T.itemIDs
        for id in data:gmatch("{(%d+),") do
            ids[tonumber(id)] = true
        end
        for id in data:gmatch('{"i:(%d+)') do
            ids[tonumber(id)] = true
        end
    end
end

if type(TSM_APPHELPER_LOAD_DATA) == "function" then
    hooksecurefunc("TSM_APPHELPER_LOAD_DATA", function(...)
        pcall(Capture, ...)
    end)
end

--------------------------------------------------------------------------------
-- TSM API wrappers (every call is pcall'd: TSM throws on bad input)
--------------------------------------------------------------------------------

function T.Available()
    return type(TSM_API) == "table" and type(TSM_API.GetCustomPriceValue) == "function"
end

function T.Price(text, itemID)
    if not T.Available() then
        return nil, "TSM isn't loaded, use a gold amount like 5g"
    end
    local ok, value, err = pcall(TSM_API.GetCustomPriceValue, text, "i:" .. itemID)
    if not ok then
        return nil, "invalid price"
    end
    if type(value) == "number" then
        return math.floor(value + 0.5)
    end
    return nil, err or "no TSM data"
end

function T.Validate(text)
    if type(text) ~= "string" or text:match("^%s*$") then
        return false, "empty"
    end
    if ns.ParseMoney(text) then
        return true
    end
    if not T.Available() then
        return false, "TSM isn't loaded, use a gold amount like 5g"
    end
    local ok, valid, err = pcall(TSM_API.IsCustomPriceValid, text)
    if not ok then
        return false, tostring(valid)
    end
    if not valid then
        return false, err or "invalid"
    end
    return true
end

function T.ItemName(itemID)
    if not T.Available() or type(TSM_API.GetItemName) ~= "function" then return nil end
    local ok, name = pcall(TSM_API.GetItemName, "i:" .. itemID)
    if ok and type(name) == "string" and name ~= "" then
        return name
    end
end

-- { {path=, label=, name=} ... } for every TSM group
function T.Groups()
    local groups = {}
    if not T.Available() or type(TSM_API.GetGroupPaths) ~= "function" then return groups end
    local ok, paths = pcall(TSM_API.GetGroupPaths, {})
    if not ok or type(paths) ~= "table" then return groups end
    for _, path in ipairs(paths) do
        local okLabel, label = pcall(TSM_API.FormatGroupPath, path)
        local name = path:match("([^`]+)$") or path
        groups[#groups + 1] = { path = path, label = okLabel and label or path, name = name }
    end
    return groups
end

function T.GroupItemIDs(path)
    local ids, seen = {}, {}
    if not T.Available() then return ids end
    local ok, list = pcall(TSM_API.GetGroupItems, path, true, {})
    if not ok or type(list) ~= "table" then return ids end
    for _, itemString in ipairs(list) do
        local id = tonumber(tostring(itemString):match("^i:(%d+)"))
        if id and not seen[id] then
            seen[id] = true
            ids[#ids + 1] = id
        end
    end
    return ids
end

--------------------------------------------------------------------------------
-- Data age
--------------------------------------------------------------------------------

local function Newest(filter)
    local newest
    for tag, t in pairs(T.times) do
        if filter(tag) and (not newest or t > newest) then
            newest = t
        end
    end
    return newest
end

function T.RealmTime()
    return Newest(function(tag) return REALM_TAGS[tag] end)
end

function T.RegionTime()
    return Newest(function(tag) return tag:find("^AUCTIONDB_REGION_") ~= nil end)
end

-- Seconds since the auction prices you have loaded were downloaded.
function T.Age()
    local t = T.RealmTime() or T.RegionTime()
    if not t then return nil end
    return math.max(0, GetServerTime() - t), t
end

function T.AppAge()
    if not T.lastSync then return nil end
    return math.max(0, GetServerTime() - T.lastSync)
end

function T.IsStale()
    local age = T.Age()
    return age ~= nil and age > ns.settings.remindHours * 3600
end

-- "ok" | "old" | "unknown" | "missing"
function T.Status()
    if not T.Available() then
        return "missing"
    end
    local age = T.Age()
    if not age then
        return "unknown"
    end
    return T.IsStale() and "old" or "ok"
end

function T.ReminderText()
    local age = T.Age()
    if not age then
        return "Couldn't read when your TSM data was downloaded."
    end
    local text = ("TSM prices are %s old."):format(ns.Color(ns.RED, ns.FormatAge(age)))
    -- lastSync is read at login together with the prices. If it was already
    -- over an hour old then, the app wasn't running.
    local idle = T.lastSync and T.loginTime and (T.loginTime - T.lastSync)
    if idle and idle > 3600 then
        text = text .. " The TSM app last synced " .. ns.FormatAge(idle) ..
            " before you logged in: start it, let it sync, then type /reload."
    else
        text = text .. " Make sure the TSM app is running, then type /reload to load fresh prices."
    end
    return text
end

local lastReminder

function T.Remind(force)
    if not T.Available() then
        if force then ns.Print("TradeSkillMaster isn't loaded. Max prices have to be plain gold amounts like 5g.") end
        return
    end
    local age = T.Age()
    if not age then
        if force then
            ns.Print("TSM is loaded, but Forever Sniper couldn't read when its prices were downloaded.")
        end
        return
    end
    if force and not T.IsStale() then
        local line = ("TSM prices are %s old (loaded at login)."):format(ns.Color(ns.GREEN, ns.FormatAge(age)))
        local appAge = T.AppAge()
        if appAge then
            line = line .. " TSM app synced " .. ns.FormatAge(appAge) .. " ago."
        end
        ns.Print(line)
        return
    end
    if not T.IsStale() then return end
    ns.Print(T.ReminderText())
    lastReminder = GetTime()
    ns.Fire("TSM_REMINDED")
end

-- First reminder as soon as prices are old, then every remindRepeat minutes.
function T.MaybeRemind()
    if not ns.settings.remind or not T.IsStale() then return end
    if not lastReminder then
        T.Remind()
    elseif ns.settings.remindRepeat > 0 and GetTime() - lastReminder >= ns.settings.remindRepeat * 60 then
        T.Remind()
    end
end

ns.On("LOGIN", function()
    T.loginTime = GetServerTime()
    C_Timer.After(8, function()
        T.MaybeRemind()
        -- Prices may still be fresh enough, but nothing new is coming if the app is off.
        local idle = T.lastSync and (T.loginTime - T.lastSync)
        if ns.settings.remind and not lastReminder and idle and idle > 3600 then
            ns.Print(("The TSM app last synced %s before you logged in. Start it so your prices keep updating."):format(
                ns.Color(ns.ORANGE, ns.FormatAge(idle))))
        end
        ns.Fire("TSM_STATUS")
    end)
    C_Timer.NewTicker(60, function()
        ns.Fire("TSM_STATUS")
        T.MaybeRemind()
    end)
end)

--------------------------------------------------------------------------------
-- Item search index (names for every item in your TSM data)
--------------------------------------------------------------------------------

local index         -- array of { id, name, lname }
local indexed = {}  -- id -> true
local pending = {}  -- ids whose names haven't loaded yet
local building = false
local BATCH = 1500

local function AddToIndex(id, name)
    if indexed[id] or not name then return end
    indexed[id] = true
    pending[id] = nil
    index[#index + 1] = { id = id, name = name, lname = name:lower() }
end

function T.IndexReady()
    return index ~= nil and not building
end

function T.IndexSize()
    return index and #index or 0
end

local tries = {}

-- Ask the server for names we don't have, 100 a second, 3 tries each.
local function RequestMissing()
    local n = 0
    for id in pairs(pending) do
        tries[id] = (tries[id] or 0) + 1
        if tries[id] > 3 then
            pending[id] = nil
        else
            C_Item.RequestLoadItemDataByID(id)
            n = n + 1
            if n >= 100 then break end
        end
    end
    if next(pending) then
        C_Timer.After(1, RequestMissing)
    end
end

-- Builds the index over a few frames so opening the search doesn't hitch.
function T.BuildIndex()
    if index or building then return end
    index, building = {}, true
    local ids = {}
    for id in pairs(T.itemIDs) do ids[#ids + 1] = id end
    if ns.db then
        for id in pairs(ns.db.watch) do ids[#ids + 1] = id end
    end
    local i = 1
    local function Step()
        local stop = math.min(i + BATCH - 1, #ids)
        for n = i, stop do
            local id = ids[n]
            if not indexed[id] then
                local name = C_Item.GetItemNameByID(id)
                if not name or name == "" then
                    name = T.ItemName(id)
                end
                if name and name ~= "" then
                    AddToIndex(id, name)
                else
                    pending[id] = true
                end
            end
        end
        i = stop + 1
        if i <= #ids then
            C_Timer.After(0, Step)
        else
            building = false
            ns.Fire("INDEX_READY")
            RequestMissing()
        end
    end
    Step()
end

-- Items learned elsewhere (AH searches, the watchlist) become searchable too.
function T.AddKnownItem(id, name)
    if not index then
        T.itemIDs[id] = true
        return
    end
    AddToIndex(id, name or C_Item.GetItemNameByID(id) or T.ItemName(id))
end

ns.On("ITEM_INFO", function(id)
    if index and pending[id] then
        local name = C_Item.GetItemNameByID(id)
        if name and name ~= "" then
            AddToIndex(id, name)
        end
    end
end)

-- Best matches first: exact, then starts-with, then word start, then anywhere.
function T.Search(query, limit)
    limit = limit or 60
    local results = {}
    if not index then return results end
    local q = query:lower():gsub("^%s+", ""):gsub("%s+$", "")
    if #q < 2 then return results end
    local scored = {}
    for i = 1, #index do
        local entry = index[i]
        local s = entry.lname:find(q, 1, true)
        if s then
            local score
            if entry.lname == q then
                score = 0
            elseif s == 1 then
                score = 1
            elseif entry.lname:sub(s - 1, s - 1) == " " then
                score = 2
            else
                score = 3
            end
            scored[#scored + 1] = { entry = entry, score = score }
        end
    end
    table.sort(scored, function(a, b)
        if a.score ~= b.score then return a.score < b.score end
        if #a.entry.name ~= #b.entry.name then return #a.entry.name < #b.entry.name end
        return a.entry.name < b.entry.name
    end)
    for i = 1, math.min(limit, #scored) do
        results[i] = scored[i].entry.id
    end
    return results, #scored
end

function T.FindByName(name)
    local lname = name:lower()
    if index then
        for i = 1, #index do
            if index[i].lname == lname then
                return index[i].id
            end
        end
    end
    -- Not indexed yet: try the item cache through GetItemInfo.
    local _, link = C_Item.GetItemInfo(name)
    return link and ns.ParseItemID(link) or nil
end

-- Groups whose name contains the query.
function T.SearchGroups(query)
    local q = query:lower():gsub("^%s+", ""):gsub("%s+$", "")
    local matches = {}
    if #q < 2 then return matches end
    for _, group in ipairs(T.Groups()) do
        if group.label:lower():find(q, 1, true) then
            matches[#matches + 1] = group
        end
    end
    return matches
end
