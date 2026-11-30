-- Forever Sniper: window (built on Blizzard's own ButtonFrameTemplate, so it uses Forever's art)
local _, ns = ...

local UI = {}
ns.UI = UI

local W, H = 640, 500
local INSET_TOP, INSET_BOTTOM = 60, 26
local PAGE_W = W - 10
local PAGE_H = H - INSET_TOP - INSET_BOTTOM
local ROW_H = 22
local WATCH_ROW_H = 26

local f            -- main window
local pages = {}
local dirty = {}
local editing = 0  -- price boxes with focus (don't rebuild their list under the cursor)
local S            -- ns.Scanner

local function Mark(...)
    for i = 1, select("#", ...) do
        dirty[select(i, ...)] = true
    end
end

local function Trim(text)
    return ((text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--------------------------------------------------------------------------------
-- Widget helpers
--------------------------------------------------------------------------------

local function Text(parent, template, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
    fs:SetJustifyH(justify or "LEFT")
    fs:SetWordWrap(false)
    return fs
end

local function NewButton(parent, label, width, height)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, height or 22)
    button:SetText(label)
    return button
end

local function NewCheck(parent, label, onToggle)
    local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    check:SetSize(24, 24)
    check.Text:SetFontObject(GameFontHighlightSmall)
    check.Text:SetText(label)
    check:SetScript("OnClick", function(self)
        local on = self:GetChecked() and true or false
        PlaySound(on and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
        onToggle(on)
    end)
    return check
end

-- Edit box that commits on Enter / leaving the box and reverts on Escape.
local function NewInput(parent, width, numeric, onCommit)
    local box = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    box:SetSize(width, 20)
    box:SetAutoFocus(false)
    if numeric then
        box:SetNumeric(true)
        box:SetMaxLetters(4)
    end
    box:SetScript("OnEnterPressed", function(self)
        self:ClearFocus()
    end)
    box:SetScript("OnEscapePressed", function(self)
        self.reverting = true
        self:ClearFocus()
    end)
    box:HookScript("OnEditFocusGained", function(self)
        editing = editing + 1
        self.reverting = nil
    end)
    box:HookScript("OnEditFocusLost", function(self)
        editing = math.max(0, editing - 1)
        if self.reverting then
            self.reverting = nil
            if self.Revert then self:Revert() end
            return
        end
        onCommit(self, self:GetText())
    end)
    return box
end

-- Scrolling list (Blizzard ScrollBox + minimal scroll bar).
local function NewList(parent, rowHeight, initRow)
    local box = CreateFrame("Frame", nil, parent, "WowScrollBoxList")
    local bar = CreateFrame("EventFrame", nil, parent, "MinimalScrollBar")
    bar:SetPoint("TOPLEFT", box, "TOPRIGHT", 6, 0)
    bar:SetPoint("BOTTOMLEFT", box, "BOTTOMRIGHT", 6, 0)
    local view = CreateScrollBoxListLinearView()
    view:SetElementExtent(rowHeight)
    view:SetElementInitializer("Button", initRow)
    ScrollUtil.InitScrollBoxListWithScrollBar(box, bar, view)
    box.bar = bar
    function box:SetItems(items)
        self:SetDataProvider(CreateDataProvider(items), ScrollBoxConstants.RetainScrollPosition)
    end
    function box:Repaint(paint)
        self:ForEachFrame(function(frame, data)
            paint(frame, data)
        end)
    end
    function box:ShowList(shown)
        self:SetShown(shown)
        self.bar:SetShown(shown)
    end
    return box
end

-- Same row art as Forever's auction house lists: alternating stripes,
-- the AH hover glow and the AH selection glow.
local function RowHighlight(row)
    row.stripe = row:CreateTexture(nil, "BACKGROUND")
    row.stripe:SetAllPoints()
    row.stripe:SetAtlas("auctionhouse-rowstripe-1")
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetAtlas("auctionhouse-ui-row-highlight")
    hl:SetBlendMode("ADD")
    return hl
end

local function Stripe(row, index)
    if row.stripe then
        row.stripe:SetAtlas((index or 1) % 2 == 1 and "auctionhouse-rowstripe-1" or "auctionhouse-rowstripe-2")
    end
end

local function RowIcon(row, size)
    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetSize(size, size)
    icon:SetPoint("LEFT", 6, 0)
    local border = row:CreateTexture(nil, "OVERLAY")
    border:SetAtlas("auctionhouse-itemicon-small-border")
    border:SetSize(size + 2, size + 2)
    border:SetPoint("CENTER", icon)
    icon.border = border
    return icon
end

local function ItemTooltip(owner, itemID, extra)
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(itemID)
    if extra then extra(GameTooltip) end
    GameTooltip:Show()
end

local function HideTooltip()
    GameTooltip:Hide()
end

-- Shift-click links into chat, Ctrl-click previews. Returns true if handled.
local function ModifiedClick(itemID)
    if IsModifiedClick() then
        local link = ns.ItemLink(itemID)
        if link then
            HandleModifiedItemClick(link)
        end
        return true
    end
    return false
end

local function Pct(value, base)
    if not value or not base or base <= 0 then return nil end
    return math.floor(value / base * 100 + 0.5)
end

--------------------------------------------------------------------------------
-- Window
--------------------------------------------------------------------------------

local function SavePosition()
    local point, _, relativePoint, x, y = f:GetPoint(1)
    ns.db.window = { point = point, relativePoint = relativePoint, x = x, y = y }
end

local function PlaceWindow()
    f:ClearAllPoints()
    if ns.settings.attachToAH and S.open and AuctionHouseFrame and AuctionHouseFrame:IsShown() then
        f:SetPoint("TOPLEFT", AuctionHouseFrame, "TOPRIGHT", 8, 0)
        return
    end
    local pos = ns.db.window
    if pos.point then
        f:SetPoint(pos.point, UIParent, pos.relativePoint or pos.point, pos.x or 0, pos.y or 0)
    else
        f:SetPoint("CENTER")
    end
end

function UI.SelectTab(index)
    f.selectedTabIndex = index
    PanelTemplates_SetTab(f, index)
    for i, page in ipairs(pages) do
        page:SetShown(i == index)
    end
    ns.db.tab = index
    Mark("deals", "watch", "search", "options", "header", "detail")
    if index == 2 then
        ns.TSM.BuildIndex()
    end
end

--------------------------------------------------------------------------------
-- Header: TSM data age + scan status
--------------------------------------------------------------------------------

local function TSMLineText()
    local status = ns.TSM.Status()
    if status == "missing" then
        return ns.Color(ns.ORANGE, "TSM not loaded") .. ns.Color(ns.GRAY, " - max prices must be gold amounts")
    elseif status == "unknown" then
        return ns.Color(ns.ORANGE, "TSM data age unknown")
    end
    local age = ns.TSM.Age()
    if status == "old" then
        return ns.Color(ns.RED, "TSM prices " .. ns.FormatAge(age) .. " old - update the TSM app, then /reload")
    end
    return "TSM prices " .. ns.Color(ns.GREEN, ns.FormatAge(age) .. " old")
end

local function BuildHeader()
    local tsm = CreateFrame("Button", nil, f)
    tsm:SetPoint("TOPLEFT", 62, -29)
    tsm:SetSize(W - 62 - 110, 14)
    tsm.text = Text(tsm, "GameFontNormalSmall")
    tsm.text:SetAllPoints()
    tsm:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
        GameTooltip:SetText("TradeSkillMaster data")
        local now = GetServerTime()
        local realm, region = ns.TSM.RealmTime(), ns.TSM.RegionTime()
        if realm then GameTooltip:AddDoubleLine("Auction house prices", ns.FormatAge(now - realm) .. " old", 1, 1, 1, 1, 1, 1) end
        if region then GameTooltip:AddDoubleLine("Region prices", ns.FormatAge(now - region) .. " old", 1, 1, 1, 1, 1, 1) end
        if ns.TSM.lastSync then GameTooltip:AddDoubleLine("TSM app synced", ns.FormatAge(now - ns.TSM.lastSync) .. " ago (at login)", 1, 1, 1, 1, 1, 1) end
        GameTooltip:AddLine(("Counts as old after %d hours (Options tab)."):format(ns.settings.remindHours), 0.6, 0.6, 0.6, true)
        GameTooltip:AddLine("TSM loads its data at login. Keep the TSM app running and /reload to get fresh prices.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    tsm:SetScript("OnLeave", HideTooltip)
    f.tsmLine = tsm

    local status = Text(f, "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", 62, -45)
    status:SetWidth(W - 62 - 110)
    status:SetTextColor(0.8, 0.8, 0.8)
    f.statusLine = status

    local reload = NewButton(f, "Reload UI", 96, 22)
    reload:SetPoint("TOPRIGHT", -10, -31)
    reload:SetScript("OnClick", function() ReloadUI() end)
    reload:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
        GameTooltip:SetText("Reload to load fresh TSM prices")
        GameTooltip:AddLine("Only helps if the TSM app has downloaded newer data since you logged in.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    reload:SetScript("OnLeave", HideTooltip)
    f.reload = reload
end

local function UpdateHeader()
    f.tsmLine.text:SetText(TSMLineText())
    f.reload:SetShown(ns.TSM.Status() == "old")
    f.statusLine:SetText(S.StatusLine())
end

--------------------------------------------------------------------------------
-- Sniper tab
--------------------------------------------------------------------------------

-- Right edges of the number columns, relative to the row.
local COL_QTY, COL_PRICE, COL_MAX, COL_PCT = 330, 440, 545, 586

local function BuildDealRow(row)
    RowHighlight(row)
    row.icon = RowIcon(row, 16)
    row.name = Text(row, "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetWidth(COL_QTY - 74)
    row.qty = Text(row, "PriceFontWhite", "RIGHT")
    row.qty:SetPoint("RIGHT", row, "LEFT", COL_QTY, 0)
    row.price = Text(row, "PriceFontWhite", "RIGHT")
    row.price:SetPoint("RIGHT", row, "LEFT", COL_PRICE, 0)
    row.max = Text(row, "PriceFontWhite", "RIGHT")
    row.max:SetPoint("RIGHT", row, "LEFT", COL_MAX, 0)
    row.pct = Text(row, "PriceFontWhite", "RIGHT")
    row.pct:SetPoint("RIGHT", row, "LEFT", COL_PCT, 0)

    row.dealBg = row:CreateTexture(nil, "BACKGROUND", nil, 1)
    row.dealBg:SetAllPoints()
    row.dealBg:SetColorTexture(0.1, 0.8, 0.1, 0.14)
    row.selectedBg = row:CreateTexture(nil, "OVERLAY")
    row.selectedBg:SetAllPoints()
    row.selectedBg:SetAtlas("auctionhouse-ui-row-select")
    row.selectedBg:SetBlendMode("ADD")

    row:RegisterForClicks("LeftButtonUp")
    row:SetScript("OnClick", function(self)
        local id = self.itemID
        if not id or ModifiedClick(id) then return end
        PlaySound(SOUNDKIT.U_CHAT_SCROLL_BUTTON)
        S.Select(id, false)
    end)
    row:SetScript("OnEnter", function(self)
        local id = self.itemID
        if not id then return end
        ItemTooltip(self, id, function(tip)
            local res = S.results[id]
            local priceText, isDefault = ns.PriceString(id)
            local max, err, vendor = ns.MaxPrice(id)
            local market = ns.MarketValue(id)
            tip:AddLine(" ")
            if res and res.listed then
                tip:AddDoubleLine("Cheapest on the AH", ns.Money(res.minPrice), 1, 0.82, 0, 1, 1, 1)
                tip:AddDoubleLine("Listed", tostring(res.quantity or "?"), 1, 0.82, 0, 1, 1, 1)
            elseif res then
                tip:AddLine("Not listed at the last scan", 0.6, 0.6, 0.6)
            end
            tip:AddDoubleLine("Your max", max and ns.Money(max) or (err or "no price"), 1, 0.82, 0, 1, 1, 1)
            tip:AddDoubleLine(isDefault and "Max rule (default)" or "Max rule", vendor and "vendor price" or priceText, 1, 0.82, 0, 0.8, 0.8, 0.8)
            if market then
                tip:AddDoubleLine("Market value", ns.Money(market), 1, 0.82, 0, 1, 1, 1)
            end
            tip:AddLine("Click to load its listings. Shift-click to link.", 0.6, 0.6, 0.6)
        end)
    end)
    row:SetScript("OnLeave", HideTooltip)
    row.built = true
end

local function PaintDealRow(row, data)
    local id = data.itemID
    row.itemID = id
    Stripe(row, data.index)
    row.icon:SetTexture(ns.ItemIcon(id))
    row.name:SetText(ns.ItemLabel(id))
    local res = S.results[id]
    local max = data.max
    local market = data.market
    if res and res.listed and res.minPrice then
        row.qty:SetText(res.quantity or "")
        local color = res.deal and ns.GREEN or ns.WHITE
        row.price:SetText(ns.Color(color, ns.ShortMoney(res.minPrice)))
        local pct = Pct(res.minPrice, market)
        row.pct:SetText(pct and ns.Color(res.deal and ns.GREEN or ns.GRAY, pct .. "%") or "")
    elseif res then
        row.qty:SetText("")
        row.price:SetText(ns.Color(ns.GRAY, "none listed"))
        row.pct:SetText("")
    else
        row.qty:SetText("")
        row.price:SetText(ns.Color(ns.GRAY, "-"))
        row.pct:SetText("")
    end
    row.max:SetText(max and ns.ShortMoney(max) or ns.Color(ns.RED, "no price"))
    row.dealBg:SetShown(res ~= nil and res.deal == true)
    row.selectedBg:SetShown(S.selected ~= nil and S.selected.itemID == id)
end

local function InitDealRow(row, data)
    if not row.built then BuildDealRow(row) end
    PaintDealRow(row, data)
end

-- Deals first (best % first), then other listed items, then the rest by name.
local function DealItems()
    local items = {}
    for _, id in ipairs(ns.WatchIDs()) do
        local res = S.results[id]
        local max = res and res.max
        if not res or res.max == nil then max = ns.MaxPrice(id) end
        local market = res and res.market or ns.MarketValue(id)
        local group = 4
        if res and res.deal then
            group = 1
        elseif res and res.listed then
            group = 2
        elseif res then
            group = 3
        end
        items[#items + 1] = { itemID = id, max = max, market = market, group = group, name = ns.ItemName(id) or "" }
    end
    table.sort(items, function(a, b)
        if a.group ~= b.group then return a.group < b.group end
        if a.group <= 2 then
            local ra, rb = S.Ratio(a.itemID), S.Ratio(b.itemID)
            if ra ~= rb then return ra < rb end
        end
        if a.name ~= b.name then return a.name < b.name end
        return a.itemID < b.itemID
    end)
    for i, item in ipairs(items) do item.index = i end
    return items
end

local function BuildSniperPage(page)
    local headers = {
        { "Item", 30, "LEFT" }, { "Qty", COL_QTY, "RIGHT" }, { "Cheapest", COL_PRICE, "RIGHT" },
        { "Your max", COL_MAX, "RIGHT" }, { "% mkt", COL_PCT, "RIGHT" },
    }
    for _, h in ipairs(headers) do
        local fs = Text(page, "GameFontNormalSmall", h[3])
        if h[3] == "LEFT" then
            fs:SetPoint("TOPLEFT", h[2] + 4, -8)
        else
            fs:SetPoint("TOPRIGHT", page, "TOPLEFT", h[2] + 4, -8)
        end
        fs:SetText(h[1])
    end

    local list = NewList(page, ROW_H, InitDealRow)
    list:SetPoint("TOPLEFT", 4, -24)
    list:SetPoint("BOTTOMRIGHT", -20, 94)
    page.list = list

    page.empty = Text(page, "GameFontDisable", "CENTER")
    page.empty:SetPoint("TOP", list, "TOP", 0, -40)
    page.empty:SetWidth(PAGE_W - 60)
    page.empty:SetWordWrap(true)
    page.empty:SetText("Your watchlist is empty.\nAdd items on the Watchlist tab, then open the auction house.")

    local divider = page:CreateTexture(nil, "ARTWORK")
    divider:SetColorTexture(1, 1, 1, 0.15)
    divider:SetHeight(1)
    divider:SetPoint("BOTTOMLEFT", 8, 90)
    divider:SetPoint("BOTTOMRIGHT", -8, 90)

    -- Selected item
    local icon = page:CreateTexture(nil, "ARTWORK")
    icon:SetSize(32, 32)
    icon:SetPoint("BOTTOMLEFT", 10, 50)
    page.icon = icon
    local iconButton = CreateFrame("Button", nil, page)
    iconButton:SetAllPoints(icon)
    iconButton:SetScript("OnEnter", function(self)
        local sel = S.selected
        if sel then ItemTooltip(self, sel.itemID) end
    end)
    iconButton:SetScript("OnLeave", HideTooltip)
    iconButton:SetScript("OnClick", function()
        if S.selected then ModifiedClick(S.selected.itemID) end
    end)

    page.selName = Text(page, "GameFontNormal")
    page.selName:SetPoint("TOPLEFT", icon, "TOPRIGHT", 8, -1)
    page.selName:SetWidth(PAGE_W - 200)
    page.selInfo = Text(page, "GameFontHighlightSmall")
    page.selInfo:SetPoint("TOPLEFT", page.selName, "BOTTOMLEFT", 0, -4)
    page.selInfo:SetWidth(PAGE_W - 60)

    page.qtyLabel = Text(page, "GameFontNormalSmall", "RIGHT")
    page.qtyLabel:SetText("Quantity")
    page.qtyBox = NewInput(page, 48, true, function(box, text)
        local sel = S.selected
        if not sel then return end
        local n = tonumber(text)
        sel.wantQty = (n and n > 0) and n or nil
        if not sel.wantQty then box:SetText("") end
        Mark("detail")
    end)
    page.qtyBox:SetPoint("BOTTOMRIGHT", -12, 62)
    page.qtyBox.Revert = function(box)
        local sel = S.selected
        box:SetText(sel and sel.wantQty and tostring(sel.wantQty) or "")
    end
    page.qtyLabel:SetPoint("RIGHT", page.qtyBox, "LEFT", -10, 0)
    page.qtyBox:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("How many to buy")
        GameTooltip:AddLine("Empty = everything under your max that you can afford.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    page.qtyBox:SetScript("OnLeave", HideTooltip)

    page.action = Text(page, "GameFontHighlightSmall")
    page.action:SetPoint("BOTTOMLEFT", 10, 28)
    page.action:SetWidth(PAGE_W - 20)

    page.session = Text(page, "GameFontDisableSmall")
    page.session:SetPoint("BOTTOMLEFT", 10, 10)
    page.session:SetWidth(PAGE_W - 20)

    -- Button bar
    local scan = NewButton(page, "Scan", 96)
    scan:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 4, 4)
    scan:SetScript("OnClick", function()
        PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
        S.StartScan(true)
    end)
    page.scan = scan

    local auto = NewCheck(page, "Auto-scan", function(on)
        ns.settings.autoScan = on
        ns.Fire("SETTINGS_CHANGED")
    end)
    auto:SetPoint("LEFT", scan, "RIGHT", 8, 0)
    page.auto = auto

    local buy = NewButton(page, "Buy", 230)
    buy:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 4)
    buy:SetScript("OnClick", function()
        S.Buy()
        Mark("detail")
    end)
    buy:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Buy")
        GameTooltip:AddLine("Buys the cheapest listing under your max price, one per click. Commodities take two clicks: one for the price, one to confirm.", 1, 1, 1, true)
        GameTooltip:AddLine("Bind a key under Key Bindings > AddOns > Forever Sniper (Buy next deal) to snipe without clicking.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    buy:SetScript("OnLeave", HideTooltip)
    page.buy = buy
end

local function UpdateDeals()
    local page = pages[1]
    local items = DealItems()
    page.list:SetItems(items)
    page.empty:SetShown(#items == 0)
end

local function UpdateDetail()
    local page = pages[1]
    local sel = S.selected
    page.auto:SetChecked(ns.settings.autoScan)
    page.scan:SetEnabled(S.open and not S.IsScanning())
    page.scan:SetText(S.IsScanning() and "Scanning..." or "Scan")

    local buyText, buyEnabled = S.BuyButtonState()
    page.buy:SetText(buyText)
    page.buy:SetEnabled(buyEnabled)

    if not sel then
        page.icon:SetTexture(ns.ICON)
        if not S.open then
            page.selName:SetText(ns.Color(ns.GRAY, "Auction house closed"))
            page.selInfo:SetText("Deals show up here while the auction house is open.")
        elseif #S.deals > 0 then
            page.selName:SetText("Deals found")
            page.selInfo:SetText("Click a green row, or press Buy to load the best one.")
        else
            page.selName:SetText(ns.Color(ns.GRAY, "No deals right now"))
            page.selInfo:SetText("Green rows are under your max price. Click any row to see its listings.")
        end
        page.qtyBox:Hide()
        page.qtyLabel:Hide()
    else
        local id = sel.itemID
        page.icon:SetTexture(ns.ItemIcon(id))
        page.selName:SetText(ns.ItemLabel(id))
        local info
        if sel.state == "loading" then
            info = "Loading listings..."
        elseif sel.state == "failed" then
            info = ns.Color(ns.ORANGE, "Couldn't load the listings. Press Retry.")
        elseif sel.state == "idle" then
            info = S.open and "Not listed at the last scan." or "Open the auction house to see listings."
        else
            local underQty, underCount, total = 0, 0, 0
            for _, listing in ipairs(sel.listings) do
                total = total + listing.qty
                if sel.max and listing.price <= sel.max then
                    underQty = underQty + listing.qty
                    underCount = underCount + 1
                end
            end
            local cheapest = sel.listings[1]
            if not cheapest then
                info = "Nothing listed (except maybe your own auctions)."
            else
                info = ("%s under your max (%s). Cheapest %s, %d listed in total."):format(
                    underQty > 0 and ns.Color(ns.GREEN, underQty .. (sel.isCommodity and "" or (underQty == 1 and " auction" or " auctions"))) or ns.Color(ns.GRAY, "None"),
                    sel.max and ns.Money(sel.max) or "no price",
                    ns.Money(cheapest.price), total)
            end
        end
        page.selInfo:SetText(info)
        local showQty = sel.isCommodity and sel.state == "ready"
        page.qtyBox:SetShown(showQty)
        page.qtyLabel:SetShown(showQty)
        if showQty and not page.qtyBox:HasFocus() then
            page.qtyBox:SetText(sel.wantQty and tostring(sel.wantQty) or "")
        end
    end

    local status = S.status
    if status then
        page.action:SetText(status.color and ns.Color(status.color, status.text) or status.text)
    else
        page.action:SetText("")
    end
    local session = S.session
    if session.bought > 0 then
        page.session:SetText(("This session: bought %d for %s. Watching %d items."):format(session.bought, ns.Money(session.spent), ns.WatchCount()))
    else
        page.session:SetText(("Watching %d items."):format(ns.WatchCount()))
    end
end

--------------------------------------------------------------------------------
-- Watchlist tab
--------------------------------------------------------------------------------

local W_PRICE_X, W_VALUE_R, W_MARKET_R = 236, 500, 580
local S_AH_R, S_MARKET_R = 430, 512

local function BuildWatchRow(row)
    row.icon = RowIcon(row, 18)
    row.name = Text(row, "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetWidth(W_PRICE_X - 40)

    row.box = NewInput(row, 150, false, function(box, text)
        if not box.itemID then return end
        text = Trim(text)
        if text ~= "" then
            local ok, err = ns.TSM.Validate(text)
            if not ok then
                ns.Print(("Max price for %s not saved: %s"):format(ns.ItemLabel(box.itemID), tostring(err)))
                box:Revert()
                return
            end
        end
        ns.SetWatchPrice(box.itemID, text)
    end)
    row.box:SetPoint("LEFT", row, "LEFT", W_PRICE_X + 6, 0)
    row.box.Revert = function(box)
        local entry = box.itemID and ns.db.watch[box.itemID]
        box:SetText(entry and entry.price or "")
        box.hint:SetShown(box:GetText() == "")
    end
    row.box.hint = Text(row.box, "GameFontDisableSmall")
    row.box.hint:SetPoint("LEFT", 2, 0)
    row.box.hint:SetWidth(140)
    row.box.hint:SetText("default")
    row.box:HookScript("OnTextChanged", function(box)
        box.hint:SetShown(box:GetText() == "" and not box:HasFocus())
    end)
    row.box:HookScript("OnEditFocusGained", function(box) box.hint:Hide() end)
    row.box:HookScript("OnEditFocusLost", function(box) box.hint:SetShown(box:GetText() == "") end)
    row.box:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Max price for this item")
        GameTooltip:AddLine("A gold amount (5g, 1g 50s) or any TSM price, e.g. 60% DBMarket or min(5g, 70% DBRecent).", 1, 1, 1, true)
        GameTooltip:AddLine("Empty uses the default: " .. ns.settings.defaultPrice, 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)
    row.box:SetScript("OnLeave", HideTooltip)

    row.value = Text(row, "PriceFontWhite", "RIGHT")
    row.value:SetPoint("RIGHT", row, "LEFT", W_VALUE_R, 0)
    row.market = Text(row, "PriceFontWhite", "RIGHT")
    row.market:SetPoint("RIGHT", row, "LEFT", W_MARKET_R, 0)

    row.remove = CreateFrame("Button", nil, row, "UIPanelCloseButtonNoScripts")
    row.remove:SetSize(20, 20)
    row.remove:SetPoint("RIGHT", -2, 0)
    row.remove:SetScript("OnClick", function(self)
        local id = self:GetParent().itemID
        if id then
            PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
            ns.RemoveWatch(id)
        end
    end)
    row.remove:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Stop watching")
        GameTooltip:Show()
    end)
    row.remove:SetScript("OnLeave", HideTooltip)

    RowHighlight(row)
    row:SetScript("OnClick", function(self)
        if self.itemID then ModifiedClick(self.itemID) end
    end)
    row:SetScript("OnEnter", function(self)
        if self.itemID then ItemTooltip(self, self.itemID) end
    end)
    row:SetScript("OnLeave", HideTooltip)
    row.built = true
end

local function PaintWatchRow(row, data)
    local id = data.itemID
    row.itemID = id
    Stripe(row, data.index)
    row.box.itemID = id
    row.icon:SetTexture(ns.ItemIcon(id))
    row.name:SetText(ns.ItemLabel(id))
    if not row.box:HasFocus() then
        local entry = ns.db.watch[id]
        row.box:SetText(entry and entry.price or "")
        row.box.hint:SetShown(row.box:GetText() == "")
    end
    local max, err, vendor = ns.MaxPrice(id)
    if max then
        row.value:SetText(vendor and (ns.ShortMoney(max) .. ns.Color(ns.GRAY, " v")) or ns.ShortMoney(max))
    else
        row.value:SetText(ns.Color(ns.RED, err == "no TSM data" and "no TSM data" or "no price"))
    end
    local market = ns.MarketValue(id)
    row.market:SetText(market and ns.ShortMoney(market) or ns.Color(ns.GRAY, "-"))
end

local function InitWatchRow(row, data)
    if not row.built then BuildWatchRow(row) end
    PaintWatchRow(row, data)
end

-- Search rows: items (Watch / Unwatch), TSM groups (Add all) and notes.
local function BuildSearchRow(row)
    row.icon = RowIcon(row, 18)
    row.name = Text(row, "GameFontHighlightSmall")
    row.name:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
    row.name:SetWidth(S_AH_R - 150)
    row.ah = Text(row, "PriceFontWhite", "RIGHT")
    row.ah:SetPoint("RIGHT", row, "LEFT", S_AH_R, 0)
    row.market = Text(row, "PriceFontWhite", "RIGHT")
    row.market:SetPoint("RIGHT", row, "LEFT", S_MARKET_R, 0)
    row.note = Text(row, "GameFontDisableSmall")
    row.note:SetPoint("LEFT", 8, 0)
    row.note:SetWidth(PAGE_W - 60)

    row.button = NewButton(row, "Watch", 72, 20)
    row.button:SetPoint("RIGHT", -2, 0)
    row.button:SetScript("OnClick", function(self)
        local data = self:GetParent().data
        if not data then return end
        if data.kind == "group" then
            local added = 0
            local ids = ns.TSM.GroupItemIDs(data.group.path)
            for _, id in ipairs(ids) do
                if ns.AddWatch(id) then added = added + 1 end
            end
            ns.Print(("Added %d of %d items from TSM group %s."):format(added, #ids, data.group.label))
        elseif ns.IsWatched(data.itemID) then
            ns.RemoveWatch(data.itemID)
        else
            ns.AddWatch(data.itemID)
        end
        PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
        Mark("search")
    end)

    RowHighlight(row)
    row:SetScript("OnClick", function(self)
        local data = self.data
        if data and data.kind == "item" then ModifiedClick(data.itemID) end
    end)
    row:SetScript("OnEnter", function(self)
        local data = self.data
        if data and data.kind == "item" then
            ItemTooltip(self, data.itemID)
        elseif data and data.kind == "group" then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("TSM group")
            GameTooltip:AddLine(data.group.label, 1, 1, 1, true)
            GameTooltip:AddLine("Add all adds every item in it (and its subgroups) to your watchlist.", 0.6, 0.6, 0.6, true)
            GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", HideTooltip)
    row.built = true
end

local function PaintSearchRow(row, data)
    row.data = data
    Stripe(row, data.index)
    local isItem = data.kind == "item"
    local isGroup = data.kind == "group"
    row.icon:SetShown(isItem or isGroup)
    row.icon.border:SetShown(isItem or isGroup)
    row.name:SetShown(isItem or isGroup)
    row.ah:SetShown(isItem)
    row.market:SetShown(isItem)
    row.button:SetShown(isItem or isGroup)
    row.note:SetShown(data.kind == "note")
    if data.kind == "note" then
        row.note:SetText(data.text)
    elseif isGroup then
        row.icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10")
        row.name:SetText(ns.Color(ns.GOLD, "TSM group: ") .. data.group.label)
        row.button:SetText("Add all")
    else
        local id = data.itemID
        row.icon:SetTexture(ns.ItemIcon(id))
        row.name:SetText(ns.ItemLabel(id))
        if data.ahPrice then
            row.ah:SetText(ns.ShortMoney(data.ahPrice) .. ns.Color(ns.GRAY, " x" .. (data.ahQty or 0)))
        else
            row.ah:SetText("")
        end
        local market = ns.MarketValue(id)
        row.market:SetText(market and ns.ShortMoney(market) or ns.Color(ns.GRAY, "-"))
        row.button:SetText(ns.IsWatched(id) and "Unwatch" or "Watch")
    end
end

local function InitSearchRow(row, data)
    if not row.built then BuildSearchRow(row) end
    PaintSearchRow(row, data)
end

local function SearchItems(text)
    local items, seen = {}, {}
    local function AddItem(id, ahPrice, ahQty)
        if seen[id] then return end
        seen[id] = true
        items[#items + 1] = { kind = "item", itemID = id, ahPrice = ahPrice, ahQty = ahQty }
    end
    local function Note(line)
        items[#items + 1] = { kind = "note", text = line }
    end

    local id = ns.ParseItemID(text)
    if id then
        AddItem(id)
        return items
    end

    for _, group in ipairs(ns.TSM.SearchGroups(text)) do
        items[#items + 1] = { kind = "group", group = group }
    end

    local ah = S.nameResults
    if ah and ah.text:lower() == text:lower() then
        if ah.loading then
            Note("Searching the auction house...")
        elseif ah.failed then
            Note("The auction house search didn't answer. Press Enter to try again.")
        else
            for _, result in ipairs(ah.items) do
                AddItem(result.itemID, result.minPrice, result.quantity)
            end
            if #ah.items == 0 then
                Note("Nothing by that name on the auction house right now.")
            end
        end
    end

    if not ns.TSM.IndexReady() then
        ns.TSM.BuildIndex()
        Note("Loading item names...")
    else
        local found, total = ns.TSM.Search(text, 60)
        for _, itemID in ipairs(found) do
            AddItem(itemID)
        end
        if total and total > #found then
            Note(("Showing %d of %d matches. Type more to narrow it down."):format(#found, total))
        end
    end

    if #items == 0 then
        if #Trim(text) < 2 then
            Note("Type at least 2 letters.")
        elseif S.open then
            Note("No matches in your TSM data. Press Enter to search the auction house.")
        else
            Note("No matches in your TSM data. Open the auction house and press Enter to search it.")
        end
    end
    for i, item in ipairs(items) do item.index = i end
    return items
end

local function BuildWatchPage(page)
    local search = CreateFrame("EditBox", nil, page, "SearchBoxTemplate")
    search:SetSize(260, 20)
    search:SetPoint("TOPLEFT", 16, -8)
    search:SetAutoFocus(false)
    search.Instructions:SetText("Item name, ID, or Shift-click an item")
    search:HookScript("OnTextChanged", function(_, userInput)
        if userInput then
            page.searchAt = GetTime() + 0.15
        else
            Mark("search")
        end
    end)
    search:SetScript("OnEnterPressed", function(self)
        local text = Trim(self:GetText())
        local id = ns.ParseItemID(text)
        if id then
            UI.AddFromText(text)
            self:SetText("")
        elseif S.open and #text >= 2 then
            S.NameSearch(text)
        end
        self:ClearFocus()
        Mark("search")
    end)
    page.search = search

    local ahSearch = NewButton(page, "Search AH", 96)
    ahSearch:SetPoint("LEFT", search, "RIGHT", 8, 0)
    ahSearch:SetScript("OnClick", function()
        local text = Trim(search:GetText())
        if #text >= 2 then
            S.NameSearch(text)
            Mark("search")
        end
    end)
    ahSearch:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Search the auction house")
        GameTooltip:AddLine("Finds items by name with their current lowest price. Same as pressing Enter in the search box.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    ahSearch:SetScript("OnLeave", HideTooltip)
    page.ahSearch = ahSearch

    page.count = Text(page, "GameFontNormalSmall", "RIGHT")
    page.count:SetPoint("TOPRIGHT", -12, -12)

    -- Column headers for both lists
    local function Header(label, x, justify)
        local fs = Text(page, "GameFontNormalSmall", justify)
        if justify == "RIGHT" then
            fs:SetPoint("TOPRIGHT", page, "TOPLEFT", x + 4, -38)
        else
            fs:SetPoint("TOPLEFT", x + 4, -38)
        end
        fs:SetText(label)
        return fs
    end
    page.watchHeaders = {
        Header("Item", 30), Header("Max price (empty = default)", W_PRICE_X + 6),
        Header("= Max now", W_VALUE_R, "RIGHT"), Header("Market", W_MARKET_R, "RIGHT"),
    }
    page.searchHeaders = {
        Header("Item", 30), Header("On the AH", S_AH_R, "RIGHT"), Header("Market", S_MARKET_R, "RIGHT"),
    }

    page.watchList = NewList(page, WATCH_ROW_H, InitWatchRow)
    page.watchList:SetPoint("TOPLEFT", 4, -54)
    page.watchList:SetPoint("BOTTOMRIGHT", -20, 4)

    page.searchList = NewList(page, ROW_H + 2, InitSearchRow)
    page.searchList:SetPoint("TOPLEFT", 4, -54)
    page.searchList:SetPoint("BOTTOMRIGHT", -20, 4)

    page.empty = Text(page, "GameFontDisable", "CENTER")
    page.empty:SetPoint("TOP", page, "TOP", 0, -100)
    page.empty:SetWidth(PAGE_W - 60)
    page.empty:SetWordWrap(true)
    page.empty:SetText("Nothing watched yet.\n\nSearch above, Shift-click an item into the search box, or type a TSM group name to add a whole group.")

    -- Button bar
    local import = NewButton(page, "Import", 90)
    import:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 4, 4)
    import:SetScript("OnClick", function() UI.ShowIO("import") end)
    import:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Import")
        GameTooltip:AddLine("Paste a TSM group export (Groups > Export in TSM), a Forever Sniper export, item links or item IDs.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    import:SetScript("OnLeave", HideTooltip)
    local export = NewButton(page, "Export", 90)
    export:SetPoint("LEFT", import, "RIGHT", 4, 0)
    export:SetScript("OnClick", function() UI.ShowIO("export") end)
    local clear = NewButton(page, "Clear", 70)
    clear:SetPoint("LEFT", export, "RIGHT", 4, 0)
    clear:SetScript("OnClick", function() ns.Fire("CONFIRM_CLEAR") end)
    clear:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Clear watchlist")
        GameTooltip:AddLine("Removes every item from your watchlist. Asks first.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    clear:SetScript("OnLeave", HideTooltip)
    page.clear = clear
    page.defaultLine = Text(page, "GameFontDisableSmall", "RIGHT")
    page.defaultLine:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    page.defaultLine:SetWidth(PAGE_W - 300)
end

local function SearchActive()
    local page = pages[2]
    return Trim(page.search:GetText()) ~= ""
end

local function UpdateWatch()
    local page = pages[2]
    local searching = SearchActive()
    page.count:SetText(ns.WatchCount() .. " watched")
    page.ahSearch:SetEnabled(S.open)
    page.defaultLine:SetText("Default max price: " .. ns.settings.defaultPrice)
    for _, fs in ipairs(page.watchHeaders) do fs:SetShown(not searching) end
    for _, fs in ipairs(page.searchHeaders) do fs:SetShown(searching) end
    page.watchList:ShowList(not searching)
    page.searchList:ShowList(searching)
    if searching then
        page.empty:Hide()
        page.searchList:SetItems(SearchItems(Trim(page.search:GetText())))
    else
        local items = {}
        for _, id in ipairs(ns.WatchIDs()) do
            items[#items + 1] = { itemID = id, name = ns.ItemName(id) or "" }
        end
        table.sort(items, function(a, b)
            if a.name ~= b.name then return a.name < b.name end
            return a.itemID < b.itemID
        end)
        for i, item in ipairs(items) do item.index = i end
        page.watchList:SetItems(items)
        page.empty:SetShown(#items == 0)
    end
end

-- Add from a link, an ID or an exact name. Used by the search box and Shift-click.
function UI.AddFromText(text)
    local id = ns.ParseItemID(text) or ns.TSM.FindByName(Trim(text))
    if not id then
        ns.Print("Couldn't find that item.")
        return false
    end
    if ns.AddWatch(id) then
        ns.Print("Watching " .. (ns.ItemLink(id) or ns.ItemLabel(id)))
    else
        ns.Print("Already watching " .. (ns.ItemLink(id) or ns.ItemLabel(id)))
    end
    return true
end

-- Shift-clicking an item (bags, chat, AH list) while our search box has focus adds it.
local function OnInsertLink(link)
    local page = pages[2]
    if not page or not page.search or not page.search:HasFocus() then return end
    if type(link) ~= "string" or not link:find("|Hitem:", 1, true) then return end
    UI.AddFromText(link)
    page.search:SetText("")
end

if ChatFrameUtil and ChatFrameUtil.InsertLink then
    hooksecurefunc(ChatFrameUtil, "InsertLink", OnInsertLink)
end
if type(ChatEdit_InsertLink) == "function" and ChatEdit_InsertLink ~= (ChatFrameUtil and ChatFrameUtil.InsertLink) then
    hooksecurefunc("ChatEdit_InsertLink", OnInsertLink)
end

--------------------------------------------------------------------------------
-- Options tab
--------------------------------------------------------------------------------

local function BuildOptionsPage(page)
    local y = -12
    local controls = {}
    page.controls = controls

    local function Section(label)
        local fs = Text(page, "GameFontNormal")
        fs:SetPoint("TOPLEFT", 14, y)
        fs:SetText(label)
        y = y - 22
    end

    local function PriceSetting(label, key, tooltip)
        local fs = Text(page, "GameFontHighlightSmall")
        fs:SetPoint("TOPLEFT", 20, y - 4)
        fs:SetText(label)
        local box = NewInput(page, 330, false, function(self, text)
            text = Trim(text)
            local ok, err = ns.TSM.Validate(text)
            if not ok then
                self.error:SetText(ns.Color(ns.RED, tostring(err)))
                return
            end
            self.error:SetText("")
            ns.settings[key] = text
            ns.Fire("SETTINGS_CHANGED")
        end)
        box:SetPoint("TOPLEFT", 200, y)
        box.Revert = function(self) self:SetText(ns.settings[key]) self.error:SetText("") end
        box.error = Text(page, "GameFontHighlightSmall")
        box.error:SetPoint("LEFT", box, "RIGHT", 8, 0)
        box.error:SetWidth(80)
        box:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(label)
            GameTooltip:AddLine(tooltip, 1, 1, 1, true)
            GameTooltip:Show()
        end)
        box:SetScript("OnLeave", HideTooltip)
        controls[#controls + 1] = { refresh = function() if not box:HasFocus() then box:SetText(ns.settings[key]) end end }
        y = y - 26
    end

    local function Check(label, key, x, sameLine)
        local check = NewCheck(page, label, function(on)
            ns.settings[key] = on
            ns.Fire("SETTINGS_CHANGED")
        end)
        check:SetPoint("TOPLEFT", x or 16, y)
        controls[#controls + 1] = { refresh = function() check:SetChecked(ns.settings[key]) end }
        if not sameLine then y = y - 26 end
        return check
    end

    local function Number(label, key, minValue, maxValue, x, suffix)
        local fs = Text(page, "GameFontHighlightSmall")
        fs:SetPoint("TOPLEFT", x or 20, y - 4)
        fs:SetText(label)
        local box = NewInput(page, 40, true, function(self, text)
            local n = tonumber(text)
            if not n then self:Revert() return end
            n = math.max(minValue, math.min(maxValue, math.floor(n)))
            self:SetText(tostring(n))
            ns.settings[key] = n
            ns.Fire("SETTINGS_CHANGED")
        end)
        box:SetPoint("LEFT", fs, "RIGHT", 10, 0)
        box.Revert = function(self) self:SetText(tostring(ns.settings[key])) end
        if suffix then
            local after = Text(page, "GameFontHighlightSmall")
            after:SetPoint("LEFT", box, "RIGHT", 6, 0)
            after:SetText(suffix)
        end
        controls[#controls + 1] = { refresh = function() if not box:HasFocus() then box:SetText(tostring(ns.settings[key])) end end }
        y = y - 26
    end

    Section("Prices")
    PriceSetting("Default max price", "defaultPrice",
        "What you'll pay at most for items without their own max price. A TSM price (75% DBMarket, first(DBMarket, DBRegionMarketAvg)) or gold (5g).")
    PriceSetting("Market value (for % column)", "marketSource",
        "What the % column compares against. Any TSM price.")
    Check("Listings under vendor sell price always count as deals", "vendorFloor")

    y = y - 6
    Section("Scanning")
    Check("Scan automatically while the auction house is open", "autoScan")
    Number("Seconds between scans", "interval", ns.MIN_INTERVAL, 600)
    local alertLabel = Text(page, "GameFontHighlightSmall")
    alertLabel:SetPoint("TOPLEFT", 20, y - 6)
    alertLabel:SetText("On a new deal:")
    Check("Sound", "sound", 120, true)
    Check("Chat message", "chat", 210, true)
    Check("Flash taskbar", "flash", 340)
    Check("Open with the auction house", "openWithAH", 16, true)
    Check("Dock next to the auction house window", "attachToAH", 260)

    y = y - 6
    Section("TSM data reminder")
    Check("Remind me in chat when my TSM prices are old", "remind")
    Number("TSM prices count as old after", "remindHours", 1, 48, 20, "hours")
    Number("Repeat the reminder every", "remindRepeat", 0, 600, 20, "minutes (0 = once)")
    Check("Popup with a Reload button when I open the auction house", "remindPopup")

    local check = NewButton(page, "Check TSM data now", 160)
    check:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 4, 4)
    check:SetScript("OnClick", function() ns.TSM.Remind(true) end)
    local reset = NewButton(page, "Reset window position", 170)
    reset:SetPoint("LEFT", check, "RIGHT", 4, 0)
    reset:SetScript("OnClick", function()
        ns.db.window = {}
        ns.settings.attachToAH = false
        PlaceWindow()
        ns.Fire("SETTINGS_CHANGED")
    end)
    local version = Text(page, "GameFontDisableSmall", "RIGHT")
    version:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    version:SetText(ns.NAME .. " " .. ns.VERSION)
end

local function UpdateOptions()
    for _, control in ipairs(pages[3].controls) do
        control.refresh()
    end
end

--------------------------------------------------------------------------------
-- Import / export dialog
--------------------------------------------------------------------------------
-- Three views: "export" (copy box), "import" (paste box) and "pick" (the
-- groups of a TSM group export, each with a checkbox).

local io

-- Items in every ticked group, without duplicates.
local function PickedIDs()
    local ids, seen = {}, {}
    for _, group in ipairs(io.export.groups) do
        if group.selected then
            for _, id in ipairs(group.ids) do
                if not seen[id] then
                    seen[id] = true
                    ids[#ids + 1] = id
                end
            end
        end
    end
    return ids
end

local function IsInside(group, parent)
    return parent.path == "" or group.path == parent.path or group.path:sub(1, #parent.path + 1) == parent.path .. "`"
end

local function UpdatePick()
    local n = #PickedIDs()
    io.action:SetText(n == 1 and "Add 1 item" or ("Add %d items"):format(n))
    io.action:SetEnabled(n > 0)
    io.pickList:Repaint(io.paintGroup)
end

-- Ticking a group ticks everything under it too.
local function SetGroupPicked(group, on)
    for _, other in ipairs(io.export.groups) do
        if IsInside(other, group) then other.selected = on end
    end
    UpdatePick()
end

local function BuildGroupRow(row)
    RowHighlight(row)
    row.check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
    row.check:SetSize(22, 22)
    row.check:SetScript("OnClick", function(self)
        PlaySound(self:GetChecked() and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF)
        SetGroupPicked(row.data, self:GetChecked() and true or false)
    end)
    row.label = Text(row, "GameFontHighlightSmall")
    row.label:SetPoint("LEFT", row.check, "RIGHT", 2, 0)
    row.label:SetPoint("RIGHT", row, "RIGHT", -70, 0)
    row.count = Text(row, "PriceFontWhite", "RIGHT")
    row.count:SetPoint("RIGHT", -10, 0)
    row:SetScript("OnClick", function(self)
        SetGroupPicked(self.data, not self.data.selected)
    end)
    row:SetScript("OnEnter", function(self)
        local group = self.data
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(group.path == "" and io.export.name or (io.export.name .. " > " .. group.path:gsub("`", " > ")))
        local shown = 0
        for _, id in ipairs(group.ids) do
            if shown == 12 then
                GameTooltip:AddLine(("...and %d more"):format(#group.ids - shown), 0.6, 0.6, 0.6)
                break
            end
            GameTooltip:AddLine(ns.ItemLabel(id))
            shown = shown + 1
        end
        if #group.ids == 0 then
            GameTooltip:AddLine("No items of its own, only subgroups.", 0.6, 0.6, 0.6)
        end
        GameTooltip:Show()
    end)
    row:SetScript("OnLeave", HideTooltip)
    row.built = true
end

local function PaintGroupRow(row, group)
    row.data = group
    Stripe(row, group.index)
    row.check:ClearAllPoints()
    row.check:SetPoint("LEFT", 4 + group.depth * 16, 0)
    row.check:SetChecked(group.selected)
    row.label:SetText(group.depth == 0 and ns.Color(ns.GOLD, group.label) or group.label)
    row.count:SetText(group.count > 0 and tostring(group.count) or ns.Color(ns.GRAY, "0"))
end

local function SetView(view)
    io.mode = view
    local pick = view == "pick"
    io.scroll:SetShown(not pick)
    io.pickList:ShowList(pick)
    io.all:SetShown(pick)
    io.none:SetShown(pick)
    io.priceLabel:SetShown(pick)
    io.price:SetShown(pick)
    io.close:SetText(pick and (BACK or "Back") or (CLOSE or "Close"))
    io.Inset:SetPoint("TOPLEFT", io, "TOPLEFT", 4, pick and -86 or -60)
end

local function ShowPick(export)
    io.export = export
    for i, group in ipairs(export.groups) do
        group.index = i
        group.selected = true
    end
    io:SetTitle("Import TSM group")
    io.hint:SetText(("TSM group %s: %d items in %d groups. Untick the groups you don't want."):format(
        ns.Color(ns.GOLD, export.name), export.total, #export.groups))
    io.price:SetText("")
    SetView("pick")
    io.pickList:SetItems(export.groups)
    UpdatePick()
end

local function DoImport()
    local text = io.edit:GetText()
    if ns.LooksLikeTSMExport(text) then
        local export, err = ns.DecodeTSMExport(text)
        if export then
            ShowPick(export)
            return
        end
        -- Not a TSM export after all (or TSM isn't loaded): say why, don't guess.
        if not text:find("i:%d") and not text:find("item:%d") then
            ns.Print(err)
            return
        end
    end
    local added, updated, skipped = ns.ImportText(text)
    local line = ("Imported %d new items, %d max prices updated."):format(added, updated)
    if skipped > 0 then
        line = line .. (" Skipped %d IDs that aren't items."):format(skipped)
    end
    ns.Print(line)
    io:Hide()
end

local function DoAddPicked()
    local price = Trim(io.price:GetText())
    if price ~= "" then
        local ok, err = ns.TSM.Validate(price)
        if not ok then
            ns.Print("Max price not valid: " .. tostring(err))
            io.price:SetFocus()
            return
        end
    end
    local added, already = 0, 0
    for _, id in ipairs(PickedIDs()) do
        if ns.IsWatched(id) then
            already = already + 1
            if price ~= "" then ns.SetWatchPrice(id, price) end
        elseif ns.AddWatch(id, price ~= "" and price or nil) then
            added = added + 1
        end
    end
    local line = ("Added %d items from TSM group %s."):format(added, io.export.name)
    if already > 0 then
        line = line .. (" %d were already on your watchlist%s."):format(already, price ~= "" and " (max price updated)" or "")
    end
    ns.Print(line)
    io:Hide()
end

local function BuildIO()
    io = CreateFrame("Frame", "ForeverSniperIOFrame", UIParent, "ButtonFrameTemplate")
    io:SetSize(500, 420)
    io:SetPoint("CENTER")
    io:SetFrameStrata("DIALOG")
    io:SetToplevel(true)
    io:EnableMouse(true)
    io:SetMovable(true)
    io:SetClampedToScreen(true)
    io:RegisterForDrag("LeftButton")
    io:SetScript("OnDragStart", io.StartMoving)
    io:SetScript("OnDragStop", io.StopMovingOrSizing)
    ButtonFrameTemplate_HidePortrait(io)
    tinsert(UISpecialFrames, "ForeverSniperIOFrame")

    io.hint = Text(io, "GameFontHighlightSmall")
    io.hint:SetPoint("TOPLEFT", 14, -32)
    io.hint:SetWidth(470)
    io.hint:SetWordWrap(true)

    local scroll = CreateFrame("ScrollFrame", "ForeverSniperIOScroll", io, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", io.Inset, "TOPLEFT", 8, -8)
    scroll:SetPoint("BOTTOMRIGHT", io.Inset, "BOTTOMRIGHT", -28, 8)
    local edit = CreateFrame("EditBox", nil, scroll)
    edit:SetMultiLine(true)
    edit:SetAutoFocus(false)
    edit:SetMaxLetters(0) -- TSM exports run to thousands of characters
    if edit.SetMaxBytes then edit:SetMaxBytes(0) end
    edit:SetFontObject(ChatFontNormal)
    edit:SetWidth(440)
    edit:SetScript("OnEscapePressed", function() io:Hide() end)
    edit:SetScript("OnTextChanged", function(self, userInput)
        if userInput and io.mode == "export" then
            self:SetText(io.exportText)
            self:HighlightText()
        end
    end)
    scroll:SetScrollChild(edit)
    scroll:EnableMouse(true)
    scroll:SetScript("OnMouseDown", function() edit:SetFocus() end)
    io.scroll = scroll
    io.edit = edit

    -- Group picker for TSM exports
    io.paintGroup = PaintGroupRow
    io.pickList = NewList(io, ROW_H, function(row, group)
        if not row.built then BuildGroupRow(row) end
        PaintGroupRow(row, group)
    end)
    io.pickList:SetPoint("TOPLEFT", io.Inset, "TOPLEFT", 4, -4)
    io.pickList:SetPoint("BOTTOMRIGHT", io.Inset, "BOTTOMRIGHT", -22, 4)

    io.all = NewButton(io, ALL or "All", 60, 20)
    io.all:SetPoint("TOPRIGHT", io, "TOPRIGHT", -10, -60)
    io.all:SetScript("OnClick", function()
        for _, group in ipairs(io.export.groups) do group.selected = true end
        UpdatePick()
    end)
    io.none = NewButton(io, NONE or "None", 60, 20)
    io.none:SetPoint("RIGHT", io.all, "LEFT", -4, 0)
    io.none:SetScript("OnClick", function()
        for _, group in ipairs(io.export.groups) do group.selected = false end
        UpdatePick()
    end)

    io.priceLabel = Text(io, "GameFontNormalSmall")
    io.priceLabel:SetPoint("TOPLEFT", 14, -64)
    io.priceLabel:SetText("Max price")
    io.price = CreateFrame("EditBox", nil, io, "InputBoxTemplate")
    io.price:SetSize(180, 20)
    io.price:SetAutoFocus(false)
    io.price:SetPoint("LEFT", io.priceLabel, "RIGHT", 10, 0)
    io.price:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    io.price:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    io.price.hint = Text(io.price, "GameFontDisableSmall")
    io.price.hint:SetPoint("LEFT", 2, 0)
    io.price.hint:SetText("empty = default")
    io.price:HookScript("OnTextChanged", function(self) self.hint:SetShown(self:GetText() == "") end)
    io.price:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText("Max price for these items")
        GameTooltip:AddLine("A gold amount (5g) or a TSM price (60% DBMarket). Empty uses your default. You can change single items later on the Watchlist tab.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    io.price:SetScript("OnLeave", HideTooltip)

    local action = NewButton(io, "Import", 130)
    action:SetPoint("BOTTOMRIGHT", io, "BOTTOMRIGHT", -6, 4)
    action:SetScript("OnClick", function()
        if io.mode == "import" then
            DoImport()
        elseif io.mode == "pick" then
            DoAddPicked()
        else
            edit:SetFocus()
            edit:HighlightText()
        end
    end)
    io.action = action
    local close = NewButton(io, CLOSE or "Close", 90)
    close:SetPoint("BOTTOMLEFT", io, "BOTTOMLEFT", 4, 4)
    close:SetScript("OnClick", function()
        if io.mode == "pick" then
            -- Back to the paste box, text still there.
            io:SetTitle("Import watchlist")
            io.hint:SetText(io.importHint)
            io.action:SetText("Import")
            io.action:SetEnabled(true)
            SetView("import")
        else
            io:Hide()
        end
    end)
    io.close = close
    io.importHint = "Paste a TSM group export (TSM: Groups > Export), a Forever Sniper export, item links or item IDs. Existing items keep their max price unless the import sets one."
end

function UI.ShowIO(mode)
    if not io then BuildIO() end
    SetView(mode)
    io.action:SetEnabled(true)
    if mode == "export" then
        io:SetTitle("Export watchlist")
        io.exportText = ns.ExportText()
        io.hint:SetText("Ctrl+C to copy. Share it, or paste it into Import on another character.")
        io.edit:SetText(io.exportText)
        io.action:SetText("Select all")
    else
        io:SetTitle("Import watchlist")
        io.hint:SetText(io.importHint)
        io.edit:SetText("")
        io.action:SetText("Import")
    end
    io:Show()
    io.edit:SetFocus()
    if mode == "export" then io.edit:HighlightText() end
end

--------------------------------------------------------------------------------
-- Clear the watchlist
--------------------------------------------------------------------------------

StaticPopupDialogs["FOREVERSNIPER_CLEAR"] = {
    text = "Remove all %d items from your Forever Sniper watchlist?",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function()
        local n = ns.ClearWatch()
        ns.Print(("Watchlist cleared (%d items removed)."):format(n))
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

ns.On("CONFIRM_CLEAR", function()
    local n = ns.WatchCount()
    if n == 0 then
        ns.Print("Your watchlist is already empty.")
        return
    end
    StaticPopup_Show("FOREVERSNIPER_CLEAR", n)
end)

--------------------------------------------------------------------------------
-- TSM popup
--------------------------------------------------------------------------------

StaticPopupDialogs["FOREVERSNIPER_TSM_OLD"] = {
    text = "%s",
    button1 = RELOADUI or "Reload UI",
    button2 = LATER or "Later",
    OnAccept = function() ReloadUI() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

local lastPopup

local function MaybePopup()
    if not ns.settings.remindPopup or not ns.TSM.IsStale() then return end
    if lastPopup and GetTime() - lastPopup < 15 * 60 then return end
    lastPopup = GetTime()
    StaticPopup_Show("FOREVERSNIPER_TSM_OLD", ns.NAME .. "\n\n" .. ns.TSM.ReminderText())
end

--------------------------------------------------------------------------------
-- Build + refresh
--------------------------------------------------------------------------------

local function Build()
    S = ns.Scanner
    f = CreateFrame("Frame", "ForeverSniperFrame", UIParent, "ButtonFrameTemplate")
    f:SetSize(W, H)
    f:SetToplevel(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self)
        self:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        if ns.settings.attachToAH and S.open then
            ns.settings.attachToAH = false -- you moved it, so it stays where you put it
            ns.Fire("SETTINGS_CHANGED")
        end
        SavePosition()
    end)
    f:SetTitle(ns.NAME)
    f:SetPortraitToAsset(ns.ICON)
    f:Hide()
    tinsert(UISpecialFrames, "ForeverSniperFrame")

    BuildHeader()

    for i, builder in ipairs({ BuildSniperPage, BuildWatchPage, BuildOptionsPage }) do
        local page = CreateFrame("Frame", nil, f)
        page:SetPoint("TOPLEFT", f.Inset, "TOPLEFT", 0, 0)
        page:SetPoint("BOTTOMRIGHT", f.Inset, "BOTTOMRIGHT", 0, 0)
        page:Hide()
        pages[i] = page
        builder(page)
    end

    f.Tabs = {}
    for i, label in ipairs({ "Sniper", "Watchlist", "Options" }) do
        local tab = CreateFrame("Button", "ForeverSniperFrameTab" .. i, f, "PanelTabButtonTemplate")
        f.Tabs[i] = tab
        tab:SetID(i)
        tab:SetText(label)
        tab:SetScript("OnClick", function(self)
            PlaySound(SOUNDKIT.IG_CHARACTER_INFO_TAB)
            UI.SelectTab(self:GetID())
        end)
        if i == 1 then
            tab:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 5, 2)
        end
    end
    PanelTemplates_SetNumTabs(f, 3)

    local elapsed, slow = 0, 0
    f:SetScript("OnUpdate", function(_, dt)
        elapsed = elapsed + dt
        slow = slow + dt
        if elapsed < 0.2 then return end
        elapsed = 0
        local tab = f.selectedTabIndex
        local watchPage = pages[2]
        if watchPage.searchAt and GetTime() >= watchPage.searchAt then
            watchPage.searchAt = nil
            dirty.search = true
        end
        if slow >= 1 then
            slow = 0
            dirty.header = true
            dirty.detail = true
        end
        if dirty.header then
            dirty.header = nil
            UpdateHeader()
        end
        if tab == 1 then
            if dirty.deals then
                dirty.deals = nil
                UpdateDeals()
            end
            if dirty.detail then
                dirty.detail = nil
                UpdateDetail()
            end
        elseif tab == 2 then
            if (dirty.watch or dirty.search) and editing == 0 then
                dirty.watch, dirty.search = nil, nil
                UpdateWatch()
            end
        elseif tab == 3 then
            if dirty.options then
                dirty.options = nil
                UpdateOptions()
            end
        end
    end)
    f:SetScript("OnShow", function()
        Mark("deals", "watch", "search", "options", "header", "detail")
        PlaySound(SOUNDKIT.IG_CHARACTER_INFO_OPEN or SOUNDKIT.IG_MAINMENU_OPEN)
    end)
    f:SetScript("OnHide", function()
        f.openedByAH = nil
        PlaySound(SOUNDKIT.IG_CHARACTER_INFO_CLOSE or SOUNDKIT.IG_MAINMENU_CLOSE)
    end)

    UI.SelectTab(ns.db.tab or 1)
end

local function Ensure()
    if not f then Build() end
    return f
end

function UI.Show()
    Ensure()
    PlaceWindow()
    f:Show()
end

function UI.Toggle()
    Ensure()
    if f:IsShown() then
        f:Hide()
    else
        UI.Show()
    end
end

ns.On("TOGGLE_WINDOW", UI.Toggle)
ns.On("RESET_WINDOW", function()
    if f then
        ns.settings.attachToAH = false
        PlaceWindow()
        ns.Fire("SETTINGS_CHANGED")
    end
end)

-- "Sniper" button under the right edge of the AH window, to bring the window back.
local ahButton

local function EnsureAHButton()
    if ahButton or not AuctionHouseFrame then return end
    ahButton = NewButton(AuctionHouseFrame, "Sniper", 96, 22)
    ahButton:SetPoint("TOPRIGHT", AuctionHouseFrame, "BOTTOMRIGHT", -4, -2)
    ahButton:SetScript("OnClick", function()
        PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON)
        UI.Toggle()
    end)
    ahButton:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(ns.NAME)
        GameTooltip:AddLine("Show or hide the sniper window. Also /snipe.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    ahButton:SetScript("OnLeave", HideTooltip)
end

ns.On("AH_OPEN", function()
    C_Timer.After(0, function()
        EnsureAHButton()
        Ensure()
        if ns.settings.openWithAH and not f:IsShown() then
            UI.Show()
            f.openedByAH = true
        elseif f:IsShown() then
            PlaceWindow()
        end
        MaybePopup()
        Mark("deals", "detail", "watch", "header")
    end)
end)

ns.On("AH_CLOSED", function()
    if f and f:IsShown() and f.openedByAH then
        f:Hide()
    end
    if f and f:IsShown() then
        PlaceWindow()
    end
    Mark("deals", "detail", "watch", "header")
end)

ns.On("RESULTS", function() Mark("deals", "detail") end)
ns.On("SELECTED", function()
    Mark("detail")
    local page = pages[1]
    if page and f and f:IsShown() and f.selectedTabIndex == 1 then
        page.list:Repaint(PaintDealRow)
    end
end)
ns.On("STATUS", function() Mark("detail", "header") end)
ns.On("WATCH_CHANGED", function() Mark("deals", "watch", "search", "detail") end)
ns.On("NAME_RESULTS", function() Mark("search") end)
ns.On("INDEX_READY", function() Mark("search") end)
ns.On("TSM_STATUS", function() Mark("header", "deals", "watch") end)
ns.On("SETTINGS_CHANGED", function() Mark("deals", "watch", "options", "detail", "header") end)
ns.On("ITEM_INFO", function(itemID)
    if ns.IsWatched(itemID) then Mark("deals", "watch") end
    if pages[2] and pages[2]:IsShown() then Mark("search") end
end)
