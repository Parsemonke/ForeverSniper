-- Forever Sniper: core (saved data, helpers, watchlist, slash commands)
local ADDON, ns = ...

ns.NAME = "Forever Sniper"
ns.VERSION = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version")) or "1.0.0"
ns.ICON = "Interface\\Icons\\INV_Misc_Spyglass_03"

ns.DEFAULTS = {
    defaultPrice = "75% first(DBMarket, DBRegionMarketAvg)", -- max price when an item has none of its own
    marketSource = "first(DBMarket, DBRegionMarketAvg)",    -- what the % column compares against
    vendorFloor = true,       -- anything listed below vendor price counts as a deal
    autoScan = true,
    interval = 30,            -- seconds between auto scans
    sound = true,
    chat = true,
    flash = true,
    openWithAH = true,
    attachToAH = true,
    remind = true,            -- chat reminder when TSM prices are old
    remindHours = 2,          -- TSM prices older than this are "old"
    remindRepeat = 30,        -- minutes between repeat reminders, 0 = only once
    remindPopup = true,       -- popup with a Reload button when the AH opens
}

ns.MIN_INTERVAL = 10

--------------------------------------------------------------------------------
-- Message bus (addon-internal)
--------------------------------------------------------------------------------

local listeners = {}

function ns.On(message, fn)
    listeners[message] = listeners[message] or {}
    table.insert(listeners[message], fn)
end

function ns.Fire(message, ...)
    local list = listeners[message]
    if not list then return end
    for i = 1, #list do
        list[i](...)
    end
end

--------------------------------------------------------------------------------
-- Game events
--------------------------------------------------------------------------------

local eventFrame = CreateFrame("Frame")
local eventHandlers = {}

function ns.RegisterEvent(event, fn)
    if not eventHandlers[event] then
        eventHandlers[event] = {}
        eventFrame:RegisterEvent(event)
    end
    table.insert(eventHandlers[event], fn)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local list = eventHandlers[event]
    for i = 1, #list do
        list[i](...)
    end
end)

--------------------------------------------------------------------------------
-- Output
--------------------------------------------------------------------------------

local PREFIX = "|cff33ff99Forever Sniper|r: "

function ns.Print(message)
    print(PREFIX .. message)
end

function ns.Color(hex, text)
    return "|cff" .. hex .. text .. "|r"
end

ns.GREEN, ns.RED, ns.GRAY, ns.GOLD, ns.WHITE, ns.ORANGE = "40ff40", "ff5050", "9d9d9d", "ffd100", "ffffff", "ff9933"

--------------------------------------------------------------------------------
-- Money
--------------------------------------------------------------------------------

local function Coin(template, fallback, amount)
    if template then
        return template:format(amount, 0, 0)
    end
    return amount .. fallback
end

-- Full amount with coin icons, e.g. 12g 34s 5c.
function ns.Money(copper)
    if not copper then return "-" end
    copper = math.floor(copper + 0.5)
    if GetMoneyString then
        return GetMoneyString(copper, true)
    end
    return ns.ShortMoney(copper)
end

-- The two biggest coins only, for tight columns: 1,234g / 12g 34s / 34s 5c.
function ns.ShortMoney(copper)
    if not copper then return "-" end
    copper = math.floor(copper + 0.5)
    local gold = math.floor(copper / 10000)
    local silver = math.floor((copper % 10000) / 100)
    local cop = copper % 100
    local G = function(n) return Coin(GOLD_AMOUNT_TEXTURE, "g", n) end
    local S = function(n) return Coin(SILVER_AMOUNT_TEXTURE, "s", n) end
    local C = function(n) return Coin(COPPER_AMOUNT_TEXTURE, "c", n) end
    if gold >= 1000 then
        local text = tostring(gold)
        if BreakUpLargeNumbers then text = BreakUpLargeNumbers(gold) end
        return Coin(GOLD_AMOUNT_TEXTURE_STRING, "g", text)
    elseif gold > 0 then
        return silver > 0 and (G(gold) .. " " .. S(silver)) or G(gold)
    elseif silver > 0 then
        return cop > 0 and (S(silver) .. " " .. C(cop)) or S(silver)
    end
    return C(cop)
end

-- "5", "5g", "1.5g", "1g 20s", "50s", "75c" -> copper. A bare number is gold.
-- Returns nil for anything else (TSM price strings, junk).
function ns.ParseMoney(text)
    if type(text) ~= "string" then return nil end
    local str = text:lower():gsub("%s+", "")
    if str == "" then return nil end
    local plain = str:match("^%d+%.?%d*$")
    if plain then
        return math.floor(tonumber(plain) * 10000 + 0.5)
    end
    if str:gsub("%d+%.?%d*[gsc]", "") ~= "" then
        return nil
    end
    local total, seen = 0, {}
    for amount, unit in str:gmatch("(%d+%.?%d*)([gsc])") do
        if seen[unit] then return nil end
        seen[unit] = true
        local n = tonumber(amount)
        if not n then return nil end
        if unit == "g" then
            total = total + n * 10000
        elseif unit == "s" then
            total = total + n * 100
        else
            total = total + n
        end
    end
    return math.floor(total + 0.5)
end

--------------------------------------------------------------------------------
-- Time
--------------------------------------------------------------------------------

function ns.FormatAge(seconds)
    if not seconds then return "?" end
    seconds = math.max(0, math.floor(seconds))
    if seconds < 60 then
        return "<1m"
    elseif seconds < 3600 then
        return math.floor(seconds / 60) .. "m"
    elseif seconds < 86400 then
        local h = math.floor(seconds / 3600)
        local m = math.floor((seconds % 3600) / 60)
        return m > 0 and (h .. "h " .. m .. "m") or (h .. "h")
    end
    local d = math.floor(seconds / 86400)
    local h = math.floor((seconds % 86400) / 3600)
    return h > 0 and (d .. "d " .. h .. "h") or (d .. "d")
end

--------------------------------------------------------------------------------
-- Items
--------------------------------------------------------------------------------

local requested = {}

function ns.ItemName(itemID)
    local name = C_Item.GetItemNameByID(itemID)
    if (not name or name == "") and ns.TSM then
        name = ns.TSM.ItemName(itemID)
    end
    if (not name or name == "") and not requested[itemID] then
        requested[itemID] = true
        C_Item.RequestLoadItemDataByID(itemID)
    end
    if name == "" then name = nil end
    return name
end

function ns.ItemIcon(itemID)
    return C_Item.GetItemIconByID(itemID) or 134400
end

function ns.ItemQualityHex(itemID)
    local quality = C_Item.GetItemQualityByID(itemID)
    if quality then
        local _, _, _, hex = C_Item.GetItemQualityColor(quality)
        if type(hex) == "string" and #hex == 8 then
            return hex:sub(3)
        end
    end
    return ns.WHITE
end

function ns.ItemLink(itemID)
    local _, link = C_Item.GetItemInfo(itemID)
    return link
end

function ns.ItemVendorPrice(itemID)
    local sellPrice = select(11, C_Item.GetItemInfo(itemID))
    return sellPrice
end

-- Colored name, or "item 1234" while the name loads.
function ns.ItemLabel(itemID)
    local name = ns.ItemName(itemID)
    if not name then
        return ns.Color(ns.GRAY, "item " .. itemID)
    end
    return ns.Color(ns.ItemQualityHex(itemID), name)
end

-- Link, "item:1234", "i:1234" or a bare number -> item ID.
function ns.ParseItemID(text)
    if type(text) == "number" then return text end
    if type(text) ~= "string" then return nil end
    local id = text:match("item:(%d+)") or text:match("^%s*i:(%d+)") or text:match("^%s*(%d+)%s*$")
    id = tonumber(id)
    if id and id > 0 then return id end
    return nil
end

--------------------------------------------------------------------------------
-- Prices
--------------------------------------------------------------------------------

-- Plain gold amounts work without TSM; anything else goes to TSM.
function ns.EvalPrice(text, itemID)
    if type(text) ~= "string" or text:match("^%s*$") then
        return nil, "empty"
    end
    local fixed = ns.ParseMoney(text)
    if fixed then
        return fixed
    end
    return ns.TSM.Price(text, itemID)
end

function ns.PriceString(itemID)
    local entry = ns.db and ns.db.watch[itemID]
    if entry and entry.price and entry.price ~= "" then
        return entry.price, false
    end
    return ns.settings.defaultPrice, true
end

-- Highest price you're willing to pay per item, in copper (nil = can't price it).
function ns.MaxPrice(itemID)
    local text = ns.PriceString(itemID)
    local value, err = ns.EvalPrice(text, itemID)
    if ns.settings.vendorFloor then
        local vendor = ns.ItemVendorPrice(itemID)
        if vendor and vendor > 0 and (not value or vendor > value) then
            return vendor, nil, true
        end
    end
    return value, err, false
end

function ns.MarketValue(itemID)
    return ns.EvalPrice(ns.settings.marketSource, itemID)
end

--------------------------------------------------------------------------------
-- Watchlist
--------------------------------------------------------------------------------

function ns.IsWatched(itemID)
    return ns.db ~= nil and ns.db.watch[itemID] ~= nil
end

-- False for IDs that aren't items in the game at all (typos, junk from bad imports).
function ns.ItemExists(itemID)
    if C_Item.DoesItemExistByID then
        local ok, exists = pcall(C_Item.DoesItemExistByID, itemID)
        if ok then return exists and true or false end
    end
    return true
end

function ns.AddWatch(itemID, price)
    itemID = tonumber(itemID)
    if not itemID or itemID <= 0 or not ns.db then return false end
    if not ns.db.watch[itemID] and not ns.ItemExists(itemID) then return false end
    if ns.db.watch[itemID] then
        if price and price ~= "" then
            ns.db.watch[itemID].price = price
            ns.Fire("WATCH_CHANGED", itemID)
        end
        return false
    end
    ns.db.watch[itemID] = { price = price or "", added = time() }
    ns.ItemName(itemID) -- start loading the name
    ns.Fire("WATCH_CHANGED", itemID)
    return true
end

function ns.RemoveWatch(itemID)
    if not ns.db or not ns.db.watch[itemID] then return false end
    ns.db.watch[itemID] = nil
    ns.Fire("WATCH_CHANGED", itemID)
    return true
end

function ns.SetWatchPrice(itemID, text)
    local entry = ns.db and ns.db.watch[itemID]
    if not entry then return end
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if entry.price == text then return end
    entry.price = text
    ns.Fire("WATCH_CHANGED", itemID)
end

function ns.ClearWatch()
    if not ns.db then return 0 end
    local n = ns.WatchCount()
    for id in pairs(ns.db.watch) do
        ns.db.watch[id] = nil
        ns.Fire("WATCH_CHANGED", id)
    end
    return n
end

function ns.WatchCount()
    local n = 0
    if ns.db then
        for _ in pairs(ns.db.watch) do n = n + 1 end
    end
    return n
end

function ns.WatchIDs()
    local ids = {}
    if ns.db then
        for id in pairs(ns.db.watch) do ids[#ids + 1] = id end
    end
    table.sort(ids)
    return ids
end

--------------------------------------------------------------------------------
-- Import / export
--------------------------------------------------------------------------------

function ns.ExportText()
    local lines = { "# Forever Sniper watchlist: item ID, then your max price (empty = default)" }
    for _, id in ipairs(ns.WatchIDs()) do
        local entry = ns.db.watch[id]
        local name = ns.ItemName(id)
        local line = id .. ":" .. (entry.price or "")
        if name then
            line = line .. "  # " .. name
        end
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

-- Takes our own export, TSM item lists (i:123,i:456), item links or lines of
-- plain item IDs. Returns added, updated, skipped (IDs that aren't items).
-- TSM's compressed group exports go through ns.DecodeTSMExport instead.
function ns.ImportText(text)
    local added, updated, skipped = 0, 0, 0
    local function Add(id, price)
        id = tonumber(id)
        local had = ns.IsWatched(id)
        if ns.AddWatch(id, price) then
            added = added + 1
        elseif had then
            if price and price ~= "" then updated = updated + 1 end
        else
            skipped = skipped + 1
        end
    end
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
        local body = line:gsub("%s+#.*$", ""):gsub("^%s*#.*$", "")
        local id, price = body:match("^%s*(%d+)%s*:%s*(.-)%s*$")
        if id then
            Add(id, price)
        elseif body:find("item:%d") or body:find("i:%d") then
            for itemID in body:gmatch("item:(%d+)") do Add(itemID) end
            for itemID in body:gmatch("%f[%w]i:(%d+)") do Add(itemID) end
        elseif body:match("^[%d%s,;]+$") then
            -- Only a line that is nothing but numbers counts as a list of IDs.
            for itemID in body:gmatch("%d+") do Add(itemID) end
        end
    end
    return added, updated, skipped
end

--------------------------------------------------------------------------------
-- TSM group exports
--------------------------------------------------------------------------------
-- TSM's Groups > Export string: LibSerialize -> deflate -> LibDeflate's print
-- encoding, holding ("TSM_EXPORT", 1, groupName, {itemString = groupPath}, {groupPath = true}, ...).
-- TSM embeds both libraries and registers them with LibStub, so we borrow them.

function ns.LooksLikeTSMExport(text)
    if type(text) ~= "string" then return false end
    local s = text:gsub("%s+", "")
    return #s >= 20 and s:match("^[%w%(%)]+$") ~= nil and not s:match("^%d+$")
end

-- Returns { name, total, groups = { {path, label, depth, ids} ... } } or nil, error.
function ns.DecodeTSMExport(text)
    local LibStub = _G.LibStub
    local LD = LibStub and LibStub("LibDeflate", true)
    local LS = LibStub and LibStub("LibSerialize", true)
    if not LD or not LS then
        return nil, "This is a TSM group export. TradeSkillMaster has to be loaded to read it."
    end
    local encoded = text:gsub("%s+", "")
    local compressed = LD:DecodeForPrint(encoded)
    if not compressed then return nil, "That doesn't look like a TSM export." end
    local raw
    if C_EncodingUtil and C_EncodingUtil.DecompressString then
        local ok, result = pcall(C_EncodingUtil.DecompressString, compressed)
        if ok and type(result) == "string" then raw = result end
    end
    raw = raw or LD:DecompressDeflate(compressed)
    if not raw then return nil, "Couldn't unpack that TSM export. Is it complete?" end
    local ok, success, magic, version, groupName, items, groups = pcall(LS.Deserialize, LS, raw)
    if not ok or not success or magic ~= "TSM_EXPORT" or type(items) ~= "table" then
        return nil, "Couldn't read that TSM export."
    end
    if version ~= 1 then
        return nil, "This TSM export is from a newer TSM version (" .. tostring(version) .. ")."
    end
    groupName = type(groupName) == "string" and groupName or "TSM group"

    local byPath = {}
    local function Group(path)
        if not byPath[path] then
            local depth, last = 0, path
            if path ~= "" then
                local _, ticks = path:gsub("`", "")
                depth = ticks + 1
                last = path:match("([^`]+)$") or path
            end
            byPath[path] = { path = path, depth = depth, label = path == "" and groupName or last, ids = {}, seen = {} }
        end
        return byPath[path]
    end
    Group("")
    if type(groups) == "table" then
        for path in pairs(groups) do
            if type(path) == "string" then
                -- make sure every parent exists too
                local parent = path
                while parent do
                    Group(parent)
                    parent = parent:match("^(.*)`[^`]*$")
                end
            end
        end
    end
    local total, all = 0, {}
    for itemString, path in pairs(items) do
        local id = type(itemString) == "string" and tonumber(itemString:match("^i:(%d+)"))
        if id and type(path) == "string" then
            local group = Group(path)
            if not group.seen[id] then
                group.seen[id] = true
                group.ids[#group.ids + 1] = id
            end
            if not all[id] then
                all[id] = true
                total = total + 1
            end
        end
    end
    local list = {}
    for _, group in pairs(byPath) do
        group.seen = nil
        table.sort(group.ids)
        list[#list + 1] = group
    end
    table.sort(list, function(a, b) return a.path < b.path end)
    -- Item counts include subgroups.
    for _, group in ipairs(list) do
        local n, seen = 0, {}
        for _, other in ipairs(list) do
            if group.path == "" or other.path == group.path or other.path:sub(1, #group.path + 1) == group.path .. "`" then
                for _, id in ipairs(other.ids) do
                    if not seen[id] then seen[id] = true n = n + 1 end
                end
            end
        end
        group.count = n
    end
    return { name = groupName, total = total, groups = list }
end

--------------------------------------------------------------------------------
-- Saved data
--------------------------------------------------------------------------------

local function ApplyDefaults(target, defaults)
    for key, value in pairs(defaults) do
        if target[key] == nil then
            target[key] = value
        end
    end
end

ns.RegisterEvent("ADDON_LOADED", function(name)
    if name ~= ADDON then return end
    ForeverSniperDB = ForeverSniperDB or {}
    local db = ForeverSniperDB
    db.watch = db.watch or {}
    db.settings = db.settings or {}
    db.window = db.window or {}
    db.version = 1
    ApplyDefaults(db.settings, ns.DEFAULTS)
    if db.settings.interval < ns.MIN_INTERVAL then
        db.settings.interval = ns.MIN_INTERVAL
    end
    ns.db = db
    ns.settings = db.settings
    ns.Fire("DB_READY")
end)

ns.RegisterEvent("PLAYER_LOGIN", function()
    ns.Fire("LOGIN")
end)

ns.RegisterEvent("GET_ITEM_INFO_RECEIVED", function(itemID, success)
    if success then
        ns.Fire("ITEM_INFO", itemID)
    end
end)

--------------------------------------------------------------------------------
-- Slash commands
--------------------------------------------------------------------------------

local HELP = {
    "/snipe - show or hide the window",
    "/snipe add <item link, ID or exact name> [max price] - watch an item",
    "/snipe remove <item link or ID> - stop watching",
    "/snipe clear - empty the whole watchlist (asks first)",
    "/snipe scan - scan your watchlist now (auction house open)",
    "/snipe buy - buy the next deal (same as the Buy button / key binding)",
    "/snipe price <TSM price or gold> - set the default max price",
    "/snipe tsm - how old your TSM prices are",
    "/snipe reset - put the window back in the middle",
}

local function ResolveItemArg(arg)
    local id = ns.ParseItemID(arg)
    if id then return id end
    local name = arg:gsub("^%s+", ""):gsub("%s+$", "")
    if name ~= "" then
        return ns.TSM.FindByName(name)
    end
end

SLASH_FOREVERSNIPER1 = "/snipe"
SLASH_FOREVERSNIPER2 = "/fsnipe"
SlashCmdList.FOREVERSNIPER = function(input)
    input = input or ""
    local cmd, rest = input:match("^%s*(%S*)%s*(.-)%s*$")
    cmd = (cmd or ""):lower()

    if cmd == "" then
        ns.Fire("TOGGLE_WINDOW")
    elseif cmd == "add" then
        -- Split off a trailing price: "/snipe add [Link] 5g" or "/snipe add 2447 70% DBMarket"
        local itemText, price = rest:match("^(|c.-|r)%s*(.*)$")
        if not itemText then
            itemText, price = rest:match("^(%d+)%s*(.*)$")
        end
        if not itemText then
            itemText, price = rest, ""
        end
        local id = ResolveItemArg(itemText)
        if not id then
            ns.Print("Couldn't find that item. Use a link, an item ID or the exact name.")
            return
        end
        if not ns.IsWatched(id) and not ns.ItemExists(id) then
            ns.Print(("There's no item with ID %d."):format(id))
            return
        end
        local isNew = ns.AddWatch(id, price ~= "" and price or nil)
        ns.Print((isNew and "Watching " or "Already watching ") .. (ns.ItemLink(id) or ns.ItemLabel(id)) ..
            (price ~= "" and (" (max " .. price .. ")") or ""))
    elseif cmd == "remove" or cmd == "rm" then
        local id = ResolveItemArg(rest)
        if id and ns.RemoveWatch(id) then
            ns.Print("Stopped watching " .. (ns.ItemLink(id) or ns.ItemLabel(id)))
        else
            ns.Print("That item isn't on your watchlist.")
        end
    elseif cmd == "clear" then
        ns.Fire("CONFIRM_CLEAR")
    elseif cmd == "scan" then
        ns.Scanner.StartScan(true)
    elseif cmd == "buy" then
        ns.Scanner.Buy()
    elseif cmd == "price" then
        if rest == "" then
            ns.Print("Default max price: " .. ns.settings.defaultPrice)
            return
        end
        local ok, err = ns.TSM.Validate(rest)
        if not ok then
            ns.Print("Not a valid price: " .. tostring(err))
            return
        end
        ns.settings.defaultPrice = rest
        ns.Fire("SETTINGS_CHANGED")
        ns.Print("Default max price set to " .. rest)
    elseif cmd == "tsm" then
        ns.TSM.Remind(true)
    elseif cmd == "reset" then
        ns.db.window = {}
        ns.Fire("RESET_WINDOW")
    else
        for _, line in ipairs(HELP) do
            ns.Print(line)
        end
    end
end

-- Key bindings (Bindings.xml, listed under Key Bindings > AddOns)
BINDING_HEADER_FOREVERSNIPER = ns.NAME
BINDING_NAME_FOREVERSNIPER_SCAN = "Scan watchlist"
BINDING_NAME_FOREVERSNIPER_BUY = "Buy next deal"
BINDING_NAME_FOREVERSNIPER_TOGGLE = "Show/hide window"

function ForeverSniper_Scan()
    ns.Scanner.StartScan(true)
end

function ForeverSniper_Buy()
    ns.Scanner.Buy()
end

function ForeverSniper_Toggle()
    ns.Fire("TOGGLE_WINDOW")
end
