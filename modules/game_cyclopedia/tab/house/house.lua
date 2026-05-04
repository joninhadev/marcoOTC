local UI = nil

local HOUSE_OPCODE = 0xAD
local HOUSE_MESSAGE_OPCODE = 0xC3
local HOUSE_LIST_OPCODE = 0xC7
local HOUSE_ACTIONS = {
    SHOW = 0,
    BID = 1,
    MOVE_OUT = 2,
    TRANSFER = 3,
    CANCEL_TRANSFER = 5,
    ACCEPT_TRANSFER = 6,
    REJECT_TRANSFER = 7
}
local houseTransportWarningShown = false
local houseShowFormat = "action" -- "action" = [0xAD][0][town], "legacy" = [0xAD][town]
local houseLastShowResponseAt = 0
local houseShowFallbackEvent = nil
local houseLegacyProbePending = false
local houseLegacyFallbackEnabled = false
local houseStaticDataLoaded = false

if type(HOUSE) ~= "table" then
    local ok = pcall(dofile, "modules/game_cyclopedia/tab/house/house_data.lua")
    if not ok or type(HOUSE) ~= "table" then
        HOUSE = {}
    else
        houseStaticDataLoaded = true
    end
elseif next(HOUSE) ~= nil then
    houseStaticDataLoaded = true
end

local BID_ERROR_TOOLTIPS = {
    [3] = "Characters from Rookgaard cannot bid on houses.",
    [5] = "Only premium characters can bid on houses.",
    [6] = "Only guild leaders can bid on guildhalls.",
    [7] = "Your account already has an active house bid.",
    [11] = "A character on your account already holds the highest bid for another house.",
    [17] = "You do not have enough money in your bank account to cover the bid and the first rent payment.",
    [21] = "Your guild bank balance is too low to cover the bid and the first guildhall rent payment.",
    [24] = "The server could not validate this bid right now.",
}

local function _asUInt(value)
    value = tonumber(value) or 0
    if value < 0 then
        return 0
    end
    return math.floor(value)
end

local function _addU64(message, value)
    value = _asUInt(value)
    if message.addU64 then
        message:addU64(value)
        return
    end

    -- Fallback for clients without native addU64 binding.
    local low = value % 4294967296
    local high = math.floor(value / 4294967296)
    message:addU32(low)
    message:addU32(high)
end

local function _safePlayerName()
    local localPlayer = g_game and g_game.getLocalPlayer and g_game.getLocalPlayer()
    return localPlayer and localPlayer:getName() or ""
end

local function _houseSend(action, ...)
    if not g_game or not g_game.isOnline() then
        return false
    end

    local protocol = g_game.getProtocolGame and g_game.getProtocolGame() or nil
    if not protocol then
        return false
    end

    local args = { ... }

    -- Preferred path: send the same raw packet expected by protocolgame.cpp (opcode 0xAD).
    if protocol.send and OutputMessage and OutputMessage.create then
        local msg = OutputMessage.create()
        msg:addU8(HOUSE_OPCODE)

        if action == HOUSE_ACTIONS.SHOW then
            if houseShowFormat == "action" then
                msg:addU8(action)
            end
            msg:addString(args[1] or "")
        else
            msg:addU8(action)
            msg:addU32(_asUInt(args[1]))

            if action == HOUSE_ACTIONS.BID then
                _addU64(msg, args[2])
            elseif action == HOUSE_ACTIONS.TRANSFER then
                msg:addString(args[2] or "")
                _addU64(msg, args[3])
            end
        end

        protocol:send(msg)
        if action == HOUSE_ACTIONS.SHOW then
            g_logger.info(string.format(
                "[House] requestShowHouses sent via raw opcode 0x%X format=%s (town='%s')",
                HOUSE_OPCODE, houseShowFormat, tostring(args[1] or "")))
        end
        return true
    end

    -- Compatibility fallback: custom servers may bridge house traffic via extended opcode.
    local payload = nil
    if action == HOUSE_ACTIONS.SHOW then
        payload = { action = action, town = args[1] or "" }
    elseif action == HOUSE_ACTIONS.BID then
        payload = { action = action, houseId = _asUInt(args[1]), bidAmount = _asUInt(args[2]) }
    elseif action == HOUSE_ACTIONS.MOVE_OUT then
        payload = { action = action, houseId = _asUInt(args[1]) }
    elseif action == HOUSE_ACTIONS.TRANSFER then
        payload = {
            action = action,
            houseId = _asUInt(args[1]),
            targetName = args[2] or "",
            price = _asUInt(args[3])
        }
    elseif action == HOUSE_ACTIONS.CANCEL_TRANSFER or action == HOUSE_ACTIONS.ACCEPT_TRANSFER or action == HOUSE_ACTIONS.REJECT_TRANSFER then
        payload = { action = action, houseId = _asUInt(args[1]) }
    else
        return false
    end

    if protocol.sendExtendedJSONOpcode then
        protocol:sendExtendedJSONOpcode(HOUSE_OPCODE, payload)
        if action == HOUSE_ACTIONS.SHOW then
            g_logger.warning(string.format("[House] requestShowHouses sent via extended JSON fallback (opcode=0x%X, town='%s')",
                HOUSE_OPCODE, tostring(args[1] or "")))
        end
        return true
    end

    if protocol.sendExtendedOpcode and json and json.encode then
        protocol:sendExtendedOpcode(HOUSE_OPCODE, json.encode(payload))
        if action == HOUSE_ACTIONS.SHOW then
            g_logger.warning(string.format("[House] requestShowHouses sent via extended string fallback (opcode=0x%X, town='%s')",
                HOUSE_OPCODE, tostring(args[1] or "")))
        end
        return true
    end

    if not houseTransportWarningShown then
        houseTransportWarningShown = true
        g_logger.error("[House] Could not send house request: protocol transport unavailable.")
    end
    return false
end

local function onHouseAuctionMessageOpcode(protocol, msg)
    local houseId = msg:getU32()
    local messageType = msg:getU8()
    local message = 0

    while not msg:eof() do
        message = msg:getU8()
    end

    g_logger.info(string.format("[House] opcode 0x%X received: houseId=%d type=%d message=%d",
        HOUSE_MESSAGE_OPCODE, houseId, messageType, message))

    if Cyclopedia.houseMessage then
        Cyclopedia.houseMessage(houseId, messageType, message)
    end
end

local function onHouseListOpcode(protocol, msg)
    local count = msg:getU16()
    local data = {}
    local other = {}
    local playerName = _safePlayerName():lower()

    for i = 1, count do
        local value = {}
        local info = {}

        value.houseId = msg:getU32()
        value.category = msg:getU8()
        value.state = msg:getU8()

        if value.state == 0 then
            info.bidName = msg:getString()
            local isBidOwner = msg:getU8() == 1
            value.selfCanBid = msg:getU8()

            if info.bidName ~= "" then
                value.bidEnd = msg:getU32()
                value.hightestBid = msg:getU64()
                if isBidOwner then
                    value.bidHolderLimit = msg:getU64()
                end
            end
        elseif value.state == 2 then
            info.owner = msg:getString()
            value.paidUntil = msg:getU32()
            local isOwner = msg:getU8() == 1
            if isOwner then
                msg:getU8()
                msg:getU8()
            end
        elseif value.state == 3 then
            info.owner = msg:getString()
            value.paidUntil = msg:getU32()
            local isOwner = msg:getU8() == 1
            if isOwner then
                msg:getU8()
                msg:getU8()
            end
            value.time = msg:getU32()
            info.transferPlayer = msg:getString()
            msg:getU8()
            value.transferValue = msg:getU64()

            local isNewOwner = msg:getU8() == 1
            value.hasTransferOwner = isNewOwner and 1 or 0
            if isNewOwner then
                value.canAcceptTransfer = msg:getU8()
                msg:getU8()
            end

            if isOwner then
                msg:getU8()
            end
        elseif value.state == 4 then
            info.owner = msg:getString()
            value.paidUntil = msg:getU32()
            local isOwner = msg:getU8() == 1
            if isOwner then
                msg:getU8()
                msg:getU8()
                value.time = msg:getU32()
                msg:getU8()
            else
                value.time = msg:getU32()
            end
        end

        if info.owner and playerName ~= "" then
            value.isYourOwner = info.owner:lower() == playerName and 1 or 0
        end

        data[i] = value
        other[i] = info
    end

    g_logger.info(string.format("[House] opcode 0x%X received: houses=%d", HOUSE_LIST_OPCODE, count))

    if houseLegacyFallbackEnabled and count == 0 and houseShowFormat == "action" and Cyclopedia.House and Cyclopedia.House.lastTown ~= nil then
        if not houseLegacyProbePending then
            local retryTown = Cyclopedia.House.lastTown or ""
            if retryTown ~= "" then
                houseLegacyProbePending = true
                g_logger.warning(string.format(
                    "[House] Empty house list received with action format. Retrying legacy format once (town='%s').",
                    retryTown))
                local previousFormat = houseShowFormat
                houseShowFormat = "legacy"
                g_game.requestShowHouses(retryTown)
                houseShowFormat = previousFormat
            end
        end
    end

    Cyclopedia.loadHouseList(data, other)
end

if not g_game.requestShowHouses then
    function g_game.requestShowHouses(town)
        return _houseSend(HOUSE_ACTIONS.SHOW, town)
    end
end
if not g_game.requestBidHouse then
    function g_game.requestBidHouse(houseId, bidAmount)
        return _houseSend(HOUSE_ACTIONS.BID, houseId, bidAmount)
    end
end
if not g_game.requestMoveOutHouse then
    function g_game.requestMoveOutHouse(houseId)
        return _houseSend(HOUSE_ACTIONS.MOVE_OUT, houseId)
    end
end
if not g_game.requestTransferHouse then
    function g_game.requestTransferHouse(houseId, targetName, price)
        return _houseSend(HOUSE_ACTIONS.TRANSFER, houseId, targetName, price)
    end
end
if not g_game.requestCancelHouseTransfer then
    function g_game.requestCancelHouseTransfer(houseId)
        return _houseSend(HOUSE_ACTIONS.CANCEL_TRANSFER, houseId)
    end
end
if not g_game.requestAcceptHouseTransfer then
    function g_game.requestAcceptHouseTransfer(houseId)
        return _houseSend(HOUSE_ACTIONS.ACCEPT_TRANSFER, houseId)
    end
end
if not g_game.requestRejectHouseTransfer then
    function g_game.requestRejectHouseTransfer(houseId)
        return _houseSend(HOUSE_ACTIONS.REJECT_TRANSFER, houseId)
    end
end

function showHouse()
    UI = g_ui.loadUI("house", contentContainer)
    UI:show()
    UI.LateralBase.LayerScrollbar.decrementButton:setVisible(false)
    UI.LateralBase.LayerScrollbar.incrementButton:setVisible(false)
    UI.LateralBase.LayerScrollbar.sliderButton:setImageSource("")
    --[[
    g_ui.createWidget("MapLayerSelector", UI.LateralBase.LayerScrollbar.sliderButton)
    function UI.LateralBase.LayerScrollbar:onValueChange(value)
        local rect = {
            width = 14,
            height = 67,
            y = 0,
            x = Cyclopedia.ConvertLayer(value) * 14
        }

        UI.LateralBase.LayerIndicator:setImageClip(rect)
    end
    ]]--

    UI.LateralBase.LayerScrollbar:setValue(150)

    controllerCyclopedia.ui.CharmsBase:setVisible(false)
    controllerCyclopedia.ui.GoldBase:setVisible(true)
    controllerCyclopedia.ui.BestiaryTrackerButton:setVisible(false)
    if g_game.getClientVersion() >= 1410 then
        controllerCyclopedia.ui.CharmsBase1410:setVisible(false)
    end
    -- Cyclopedia.House.Data = json_data

    if not Cyclopedia.House.Loaded then
        for i = 1, #Cyclopedia.StateList do
            UI.TopBase.StatesOption:addOption(Cyclopedia.StateList[i].Title, i)
            UI.TopBase.StatesOption.onOptionChange = Cyclopedia.houseChangeState
        end

        for i = 1, #Cyclopedia.SortList do
            UI.TopBase.SortOption:addOption(Cyclopedia.SortList[i].Title, i)
            UI.TopBase.SortOption.onOptionChange = Cyclopedia.houseSort
        end

        Cyclopedia.House.Loaded = true
        Cyclopedia.houseFilter(UI.TopBase.HousesCheck)
    end

    if UI.TopBase.CityOption.clearOptions then
        UI.TopBase.CityOption:clearOptions()
    end
    for _, city in ipairs(Cyclopedia.getCityEntries()) do
        UI.TopBase.CityOption:addOption(city.title, city.data)
    end
    UI.TopBase.CityOption.onOptionChange = Cyclopedia.selectTown

    UI.bidArea:setVisible(false)
    UI.ListBase:setVisible(true)

    -- House list is server-driven; do not keep stale/mock entries between opens.
    Cyclopedia.House.Data = {}
    Cyclopedia.reloadHouseList()
    UI.TopBase.StatesOption:setOption("All States", true)
    UI.TopBase.SortOption:setOption("Sort by name", true)
    UI.TopBase.CityOption:setCurrentOptionByData(0, true)
    Cyclopedia.House.lastTown = ""
    if UI.LateralBase and UI.LateralBase.MapViewbase and UI.LateralBase.MapViewbase.noHouseLabel then
        UI.LateralBase.MapViewbase.noHouseLabel:setText("No house selected")
    end
    if UI.LateralBase and UI.LateralBase.MapViewbase and UI.LateralBase.MapViewbase.houseMinimap then
        local minimap = UI.LateralBase.MapViewbase.houseMinimap
        minimap:setVisible(false)
        minimap:disableAutoWalk()
        minimap:hideFloor()
        minimap:hideZoom()
        if minimap.getChildById then
            local resetButton = minimap:getChildById("resetButton")
            if resetButton then
                resetButton:hide()
            end
        end
    end
end

Cyclopedia.House = {}
Cyclopedia.StateList = {
    { Title = "All States" },
    { Title = "Auctioned" },
    { Title = "Rented" }
}

Cyclopedia.CityList = {
    [0] = { Title = "Own Houses" },
    { Title = "Ab'Dendriel" },
    { Title = "Ankrahmun" },
    { Title = "Carlin" },
    { Title = "Darashia" },
    { Title = "Edron" },
    { Title = "Farmine" },
    { Title = "Gray Beach" },
    { Title = "Issavi" },
    { Title = "Kazordoon" },
    { Title = "Liberty Bay" },
    { Title = "Moonfall" },
    { Title = "Port Hope" },
    { Title = "Rathleton" },
    { Title = "Silvertides" },
    { Title = "Svargrond" },
    { Title = "Thais" },
    { Title = "Venore" },
    { Title = "Yalahar" }
}

function Cyclopedia.getCityEntries()
    local cities = {}
    local cityList = Cyclopedia.CityList or {}

    if cityList[0] and cityList[0].Title then
        table.insert(cities, {
            data = 0,
            title = cityList[0].Title
        })
    else
        table.insert(cities, {
            data = 0,
            title = "Own Houses"
        })
    end

    local indexedCities = {}
    for idx, city in pairs(cityList) do
        if type(idx) == "number" and idx > 0 and type(city) == "table" and city.Title then
            table.insert(indexedCities, {
                data = idx,
                title = city.Title
            })
        end
    end

    table.sort(indexedCities, function(a, b)
        return a.data < b.data
    end)

    for _, city in ipairs(indexedCities) do
        table.insert(cities, city)
    end

    return cities
end

Cyclopedia.SortList = {
    { Title = "Sort by name" },
    { Title = "Sort by size" },
    { Title = "Sort by rent" },
    { Title = "Sort by bid" },
    { Title = "Sort by auction end" }
}

local function resetButtons()
    if UI.LateralBase:getChildById("bidButton") then
        UI.LateralBase:getChildById("bidButton"):destroy()
    end

    if UI.LateralBase:getChildById("transferButton") then
        UI.LateralBase:getChildById("transferButton"):destroy()
    end

    if UI.LateralBase:getChildById("moveOutButton") then
        UI.LateralBase:getChildById("moveOutButton"):destroy()
    end

    if UI.LateralBase:getChildById("cancelTransfer") then
        UI.LateralBase:getChildById("cancelTransfer"):destroy()
    end

    if UI.LateralBase:getChildById("acceptTransfer") then
        UI.LateralBase:getChildById("acceptTransfer"):destroy()
    end

    if UI.LateralBase:getChildById("rejectTransfer") then
        UI.LateralBase:getChildById("rejectTransfer"):destroy()
    end
end

local function resetSelectedInfo()
    UI.LateralBase.yourLimitBidGold:setVisible(false)
    UI.LateralBase.yourLimitBid:setVisible(false)
    UI.LateralBase.yourLimitLabel:setVisible(false)
    UI.LateralBase.highestBid:setVisible(false)
    UI.LateralBase.highestBidGold:setVisible(false)
    UI.LateralBase.subAuctionLabel:setVisible(false)
    UI.LateralBase.subAuctionText:setVisible(false)
    UI.LateralBase.transferLabel:setVisible(false)
    UI.LateralBase.transferValue:setVisible(false)
    UI.LateralBase.transferGold:setVisible(false)
end

local function _collectHouseEntries(data)
    local entries = {}
    if type(data) ~= "table" then
        return entries
    end

    for index, value in pairs(data) do
        if type(index) == "number" and type(value) == "table" then
            table.insert(entries, {
                index = index,
                value = value
            })
        end
    end

    table.sort(entries, function(a, b)
        return a.index < b.index
    end)

    return entries
end

local function _countNumericEntries(data)
    if type(data) ~= "table" then
        return 0
    end

    local count = 0
    for index, value in pairs(data) do
        if type(index) == "number" and type(value) == "table" then
            count = count + 1
        end
    end
    return count
end

local function _getHouseStaticData(houseId)
    if type(HOUSE) ~= "table" then
        return nil
    end
    return HOUSE[houseId]
end

local function _getHousePreviewPosition(house)
    if type(house) ~= "table" then
        return nil
    end

    local x = tonumber(house.entryx) or 0
    local y = tonumber(house.entryy) or 0
    local z = tonumber(house.entryz) or 0
    if x <= 0 or y <= 0 then
        return nil
    end

    return {
        x = x,
        y = y,
        z = z
    }
end

local function _getSelectedHouseData()
    local selected = Cyclopedia and Cyclopedia.House and Cyclopedia.House.lastSelectedHouse or nil
    if not selected or not selected.data then
        g_logger.warning("[House] No selected house is available for this action yet.")
        return nil
    end
    return selected.data
end

local function _applyHouseFilters()
    if not Cyclopedia.House.Data or not UI or not UI.TopBase then
        return
    end

    local onlyGuildHall = UI.TopBase.GuildhallsCheck:isChecked()
    local option = UI.TopBase.StatesOption:getCurrentOption()
    local stateType = option and option.data or 1

    for _, data in ipairs(Cyclopedia.House.Data) do
        local byGuild = onlyGuildHall and data.gh or (not data.gh)
        local byState = true

        if stateType == 2 then
            byState = data.state == 0
        elseif stateType == 3 then
            byState = data.state == 2 or data.state == 3
        end

        data.visible = byGuild and byState
    end
end

function Cyclopedia.houseChangeState(widget)
    if Cyclopedia.House.Data then
        _applyHouseFilters()
        Cyclopedia.reloadHouseList()
        Cyclopedia.House.lastChangeState = widget
    end
end

function Cyclopedia.houseMessage(houseId, type, message)
    local confirmWindow
    local function yesCallback()
        if confirmWindow then
            confirmWindow:destroy()
            confirmWindow = nil
            Cyclopedia.Toggle(true, false, 5)
        end
    end

    if type == 1 then
        if message == 0 then
            if not confirmWindow then
                confirmWindow = displayGeneralBox(tr("Summary"), tr(
                    "Your bid was successfull. You are currently holding the highest bid."), {
                    {
                        text = tr("Ok"),
                        callback = yesCallback
                    },
                    anchor = AnchorHorizontalCenter
                }, yesCallback)

                UI.ListBase:setVisible(true)
                UI.bidArea:setVisible(false)
                Cyclopedia.Toggle(true, false)
            end
        elseif message == 17 then
            confirmWindow = displayGeneralBox(tr("Summary"), tr(
                "Bid failed.\nYour character's bank acocunt balance is too low to pay the bid and the rent for the first month."),
                {
                    {
                        text = tr("Ok"),
                        callback = yesCallback
                    },
                    anchor = AnchorHorizontalCenter
                }, yesCallback)

            UI.ListBase:setVisible(true)
            UI.bidArea:setVisible(false)
            Cyclopedia.Toggle(true, false)
        end
    elseif type == 2 then
        if message == 0 then
            confirmWindow = displayGeneralBox(tr("Summary"), tr("You have sucessfully iniated your move out."), {
                {
                    text = tr("Ok"),
                    callback = yesCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback)

            UI.moveOutArea:setVisible(false)
            UI.ListBase:setVisible(true)
            Cyclopedia.Toggle(true, false)
        end
    elseif type == 3 then
        if message == 0 then
            confirmWindow = displayGeneralBox(tr("Summary"),
                tr("You have sucessfully initiated the transfer of your house."), {
                    {
                        text = tr("Ok"),
                        callback = yesCallback
                    },
                    anchor = AnchorHorizontalCenter
                }, yesCallback)

            UI.transferArea:setVisible(false)
            UI.ListBase:setVisible(true)
            Cyclopedia.Toggle(true, false)
        elseif message == 4 then
            confirmWindow = displayGeneralBox(tr("Summary"), tr(
                "Setting up a house transfer failed.\nA character with this name does not exist."), {
                {
                    text = tr("Ok"),
                    callback = yesCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback)

            UI.transferArea:setVisible(false)
            UI.ListBase:setVisible(true)
            Cyclopedia.Toggle(true, false)
        end
    elseif type == 5 then
        if message == 0 then
            confirmWindow = displayGeneralBox(tr("Summary"), tr(
                "You have sucessfully cancelled the transfer. You will keep the house."), {
                {
                    text = tr("Ok"),
                    callback = yesCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback)

            UI.cancelHouseTransferArea:setVisible(false)
            UI.ListBase:setVisible(true)
            Cyclopedia.Toggle(true, false)
        end
    elseif type == 6 then
        if message == 0 then
            confirmWindow = displayGeneralBox(tr("Summary"), tr("You have sucessfully accepted the transfer."), {
                {
                    text = tr("Ok"),
                    callback = yesCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback)

            UI.acceptTransferHouse:setVisible(false)
            UI.ListBase:setVisible(true)
            Cyclopedia.Toggle(true, false)
        end
    elseif type == 7 and message == 0 then
        confirmWindow = displayGeneralBox(tr("Summary"), tr(
            "You jected the house transfer sucessfully. The old owner will keep the house."), {
            {
                text = tr("Ok"),
                callback = yesCallback
            },
            anchor = AnchorHorizontalCenter
        }, yesCallback)

        UI.rejectTransferHouse:setVisible(false)
        UI.ListBase:setVisible(true)
        Cyclopedia.Toggle(true, false)
    end
end

function Cyclopedia.rejectTransfer()
    local house = _getSelectedHouseData()
    if not house then
        return
    end

    UI.ListBase:setVisible(false)
    UI.rejectTransferHouse:setVisible(true)
    local time = os.date("%Y-%m-%d, %H:%M CET", house.paidUntil)
    local transferTime = os.date("%Y-%m-%d, %H:%M CET", house.transferTime)

    function UI.rejectTransferHouse.cancel.onClick()
        UI.rejectTransferHouse:setVisible(false)
        UI.ListBase:setVisible(true)
    end

    function UI.rejectTransferHouse.transfer:onClick()
        local confirmWindow
        local function yesCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end

            g_game.requestRejectHouseTransfer(house.id)

            Cyclopedia.House.ignore = true
            if Cyclopedia.House.lastTown then
                g_game.requestShowHouses(Cyclopedia.House.lastTown)
            else
                g_game.requestShowHouses("")
            end

            UI.TopBase.StatesOption:setOption("All States", true)
            UI.TopBase.SortOption:setOption("Sort by name", true)
        end

        local function noCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end
        end

        if not confirmWindow then
            confirmWindow = displayGeneralBox(tr("Confirm House Action"), tr(
                "Do you really want to reject the transfer for the house '%s' offered by %s?\nYou will not get the house. %s will keep the house and can set up a new transfer anytime.",
                house.name, house.owner, house.owner), {
                {
                    text = tr("Yes"),
                    callback = yesCallback
                },
                {
                    text = tr("No"),
                    callback = noCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback, noCallback)

            Cyclopedia.Toggle(true, false)
        end
    end

    UI.rejectTransferHouse.name:setText(house.name)
    UI.rejectTransferHouse.size:setText(house.sqm .. " sqm")
    UI.rejectTransferHouse.beds:setText(house.beds)
    UI.rejectTransferHouse.rent:setText((house.rent))
    UI.rejectTransferHouse.paid:setText(time)
    UI.rejectTransferHouse.owner:setText(house.transferName)
    UI.rejectTransferHouse.transferDate:setText(transferTime)
    UI.rejectTransferHouse.transferPrice:setText(comma_value(house.transferValue))
end

function Cyclopedia.acceptTransfer()
    local house = _getSelectedHouseData()
    if not house then
        return
    end

    UI.ListBase:setVisible(false)
    UI.acceptTransferHouse:setVisible(true)
    local time = os.date("%Y-%m-%d, %H:%M CET", house.paidUntil)
    local transferTime = os.date("%Y-%m-%d, %H:%M CET", house.transferTime)

    function UI.acceptTransferHouse.cancel.onClick()
        UI.acceptTransferHouse:setVisible(false)
        UI.ListBase:setVisible(true)
    end

    function UI.acceptTransferHouse.transfer:onClick()
        local confirmWindow

        local function yesCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end

            g_game.requestAcceptHouseTransfer(house.id)
            Cyclopedia.House.ignore = true

            g_game.requestShowHouses("")
            UI.TopBase.StatesOption:setOption("All States", true)
            UI.TopBase.SortOption:setOption("Sort by name", true)
        end

        local function noCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end
        end

        if not confirmWindow then
            confirmWindow = displayGeneralBox(tr("Confirm House Action"), tr(
                "Do you want to accept the house transfer offered by %s for the property '%s'?\nThe transfer is scheduled for %s.\nThe transfer price was set to %s.\n\nMake sure to have enough gold in your bank account to pay the costs for this house transfer and the next rent.\nRemember to edit the door rights as only the guest list will be reset after the transfer!",
                house.owner, house.name, transferTime, comma_value(house.transferValue)), {
                {
                    text = tr("Yes"),
                    callback = yesCallback
                },
                {
                    text = tr("No"),
                    callback = noCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback, noCallback)

            Cyclopedia.Toggle(true, false)
        end
    end

    UI.acceptTransferHouse.name:setText(house.name .. "22222")
    UI.acceptTransferHouse.size:setText(house.sqm .. " sqm")
    UI.acceptTransferHouse.beds:setText(house.beds)
    UI.acceptTransferHouse.rent:setText((house.rent))
    UI.acceptTransferHouse.paid:setText(time)
    UI.acceptTransferHouse.owner:setText(house.transferName)
    UI.acceptTransferHouse.transferDate:setText(transferTime)
    UI.acceptTransferHouse.transferPrice:setText(comma_value(house.transferValue))
end

function Cyclopedia.cancelTransfer()
    local house = _getSelectedHouseData()
    if not house then
        return
    end

    UI.ListBase:setVisible(false)
    UI.cancelHouseTransferArea:setVisible(true)
    local time = os.date("%Y-%m-%d, %H:%M CET", house.paidUntil)
    local transferTime = os.date("%Y-%m-%d, %H:%M CET", house.transferTime)

    function UI.cancelHouseTransferArea.cancel.onClick()
        UI.cancelHouseTransferArea:setVisible(false)
        UI.ListBase:setVisible(true)
    end

    function UI.cancelHouseTransferArea.transfer:onClick()
        local confirmWindow

        local function yesCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end

            g_game.requestCancelHouseTransfer(house.id)

            Cyclopedia.House.ignore = true
            if Cyclopedia.House.lastTown then
                g_game.requestShowHouses(Cyclopedia.House.lastTown)
            else
                g_game.requestShowHouses("")
            end

            UI.TopBase.StatesOption:setOption("All States", true)
            UI.TopBase.SortOption:setOption("Sort by name", true)
        end

        local function noCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end
        end

        if not confirmWindow then
            confirmWindow = displayGeneralBox(tr("Confirm House Action"),
                tr("Do you really want to keep your house '%s'?\nYou will no longer transfer the house to %s on %s.",
                    house.name, house.transferName, transferTime), {
                    {
                        text = tr("Yes"),
                        callback = yesCallback
                    },
                    {
                        text = tr("No"),
                        callback = noCallback
                    },
                    anchor = AnchorHorizontalCenter
                }, yesCallback, noCallback)

            Cyclopedia.Toggle(true, false)
        end
    end

    UI.cancelHouseTransferArea.name:setText(house.name)
    UI.cancelHouseTransferArea.size:setText(house.sqm .. " sqm")
    UI.cancelHouseTransferArea.beds:setText(house.beds)
    UI.cancelHouseTransferArea.rent:setText((house.rent))
    UI.cancelHouseTransferArea.paid:setText(time)
    UI.cancelHouseTransferArea.owner:setText(house.transferName)
    UI.cancelHouseTransferArea.transferDate:setText(transferTime)
    UI.cancelHouseTransferArea.transferPrice:setText(comma_value(house.transferValue))
end

function Cyclopedia.transferHouse()
    local house = _getSelectedHouseData()
    if not house then
        return
    end

    if UI.moveOutArea:isVisible() then
        UI.moveOutArea:setVisible(false)
    end
    local time = os.date("%Y-%m-%d, %H:%M CET", house.paidUntil)

    local function verify(widget, text, type)
        local timestemp = os.time({
            year = UI.transferArea.year:getCurrentOption().text,
            month = UI.transferArea.month:getCurrentOption().text,
            day = UI.transferArea.day:getCurrentOption().text
        })

        if timestemp < os.time(os.date("!*t")) then
            UI.transferArea.move:setEnabled(false)
            UI.transferArea.error:setVisible(true)
        else
            UI.transferArea.move:setEnabled(true)
            UI.transferArea.error:setVisible(false)
        end
    end

    local function verifyName(widget, text, oldText)
        if text ~= "" then
            UI.transferArea.errorName:setVisible(false)
            UI.transferArea.transfer:setEnabled(false)
        else
            UI.transferArea.transfer:setEnabled(true)
            UI.transferArea.errorName:setVisible(true)
        end
    end

    UI.ListBase:setVisible(false)
    UI.transferArea:setVisible(true)

    function UI.transferArea.cancel.onClick()
        UI.transferArea:setVisible(false)
        UI.ListBase:setVisible(true)
    end

    function UI.transferArea.transfer:onClick()
        local confirmWindow
        local transfer = UI.transferArea.owner:getText()
        local value = UI.transferArea.price:getText()
        local timestemp = os.time({
            year = UI.transferArea.year:getCurrentOption().text,
            month = UI.transferArea.month:getCurrentOption().text,
            day = UI.transferArea.day:getCurrentOption().text
        })

        local function yesCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end

            g_game.requestTransferHouse(house.id, transfer, tonumber(value))

            Cyclopedia.House.ignore = true
            if Cyclopedia.House.lastTown then
                g_game.requestShowHouses(Cyclopedia.House.lastTown)
            else
                g_game.requestShowHouses("")
            end

            UI.TopBase.StatesOption:setOption("All States", true)
            UI.TopBase.SortOption:setOption("Sort by name", true)
        end

        local function noCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end
        end

        if not confirmWindow then
            confirmWindow = displayGeneralBox(tr("Confirm House Action"), tr(
                "Do you really want to transfer your house '%s', to %s?\nThe transfer is scheduled for %s.\nYou have set the transfer price to %s.\n\nThe transfer will only take place if %s accepts it!.\n\nPlease take all your personal belongings out of the house before the daily server save on the day you move\nout. Everything that remains in the house becomes the property of the new owner after the transfer. The only\nexception are items which have been purchased in the Store. They will be wrapped back up and sent to your\ninbox.",
                house.name, transfer, os.date("%Y-%m-%d, %H:%M CET", timestemp), comma_value(value), transfer), {
                {
                    text = tr("Yes"),
                    callback = yesCallback
                },
                {
                    text = tr("No"),
                    callback = noCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback, noCallback)

            Cyclopedia.Toggle(true, false)
        end
    end

    UI.transferArea.name:setText(house.name)
    UI.transferArea.size:setText(house.sqm .. " sqm")
    UI.transferArea.beds:setText(house.beds)
    UI.transferArea.rent:setText((house.rent))
    UI.transferArea.paid:setText(time)
    UI.transferArea.year:clearOptions()
    UI.transferArea.year.onOptionChange = verify

    local yearNumber = tonumber(os.date("%Y"))

    UI.transferArea.year:addOption(yearNumber, 1, true)
    UI.transferArea.year:addOption(yearNumber + 1, 2, true)
    UI.transferArea.month:clearOptions()
    UI.transferArea.month.onOptionChange = verify

    for i = 1, 12 do
        UI.transferArea.month:addOption(i, i, true)
    end

    UI.transferArea.day:clearOptions()
    UI.transferArea.day.onOptionChange = verify

    local days = tonumber(os.date("%d", os.time({
        day = 0,
        year = yearNumber,
        month = os.date("%m") + 1
    })))

    for i = 1, days do
        UI.transferArea.day:addOption(i, i, true)
    end

    UI.transferArea.month:setOption(tonumber(os.date("%m")), true)
    UI.transferArea.day:setOption(tonumber(os.date("%d") + 1), true)
    UI.transferArea.owner.onTextChange = verifyName
    UI.transferArea.owner:setText("")
    verifyName(UI.transferArea.owner, "", "")
    UI.transferArea.price:setText(0)

    function UI.transferArea.price:onTextChange(text, oldText)
        local convertedText = tonumber(text)
        if text ~= "" and type(convertedText) ~= "number" then
            self:setText(oldText)
        end

        if text == "" then
            UI.transferArea.transfer:setEnabled(false)
        elseif convertedText then
            UI.transferArea.transfer:setEnabled(true)
        end
    end
end

function Cyclopedia.moveOutHouse()
    local house = _getSelectedHouseData()
    if not house then
        return
    end

    if UI.transferArea:isVisible() then
        UI.transferArea:setVisible(false)
    end
    local time = os.date("%Y-%m-%d, %H:%M CET", house.paidUntil)

    local function verify(widget, text, type)
        local timestemp = os.time({
            year = UI.moveOutArea.year:getCurrentOption().text,
            month = UI.moveOutArea.month:getCurrentOption().text,
            day = UI.moveOutArea.day:getCurrentOption().text
        })

        if timestemp < os.time(os.date("!*t")) then
            UI.moveOutArea.move:setEnabled(false)
            UI.moveOutArea.error:setVisible(true)
        else
            UI.moveOutArea.move:setEnabled(true)
            UI.moveOutArea.error:setVisible(false)
        end
    end

    UI.ListBase:setVisible(false)
    UI.moveOutArea:setVisible(true)

    function UI.moveOutArea.cancel.onClick()
        UI.moveOutArea:setVisible(false)
        UI.ListBase:setVisible(true)
    end

    function UI.moveOutArea.move:onClick()
        local confirmWindow
        local timestemp = os.time({
            year = UI.moveOutArea.year:getCurrentOption().text,
            month = UI.moveOutArea.month:getCurrentOption().text,
            day = UI.moveOutArea.day:getCurrentOption().text
        })

        local function yesCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end

            g_game.requestMoveOutHouse(house.id)
        end

        local function noCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end
        end

        if not confirmWindow then
            confirmWindow = displayGeneralBox(tr("Confirm House Action"),
                tr("Do you really want to move out of the house '%s'?\nClick on 'Yes' to move out on %s.", house.name,
                    os.date("%Y-%m-%d, %H:%M CET", timestemp)), {
                    {
                        text = tr("Yes"),
                        callback = yesCallback
                    },
                    {
                        text = tr("No"),
                        callback = noCallback
                    },
                    anchor = AnchorHorizontalCenter
                }, yesCallback, noCallback)

            Cyclopedia.Toggle(true, false)
        end
    end

    UI.moveOutArea.name:setText(house.name .. "9999")
    UI.moveOutArea.size:setText(house.sqm .. " sqm")
    UI.moveOutArea.beds:setText(house.beds)
    UI.moveOutArea.rent:setText((house.rent))
    UI.moveOutArea.paid:setText(time)
    UI.moveOutArea.year:clearOptions()
    UI.moveOutArea.year.onOptionChange = verify

    local yearNumber = tonumber(os.date("%Y"))
    UI.moveOutArea.year:addOption(yearNumber, 1, true)
    UI.moveOutArea.year:addOption(yearNumber + 1, 2, true)
    UI.moveOutArea.month:clearOptions()
    UI.moveOutArea.month.onOptionChange = verify

    for i = 1, 12 do
        UI.moveOutArea.month:addOption(i, i, true)
    end

    UI.moveOutArea.day:clearOptions()
    UI.moveOutArea.day.onOptionChange = verify

    local days = tonumber(os.date("%d", os.time({
        day = 0,
        year = yearNumber,
        month = os.date("%m") + 1
    })))

    for i = 1, days do
        UI.moveOutArea.day:addOption(i, i, true)
    end

    UI.moveOutArea.month:setOption(tonumber(os.date("%m")), true)
    UI.moveOutArea.day:setOption(tonumber(os.date("%d") + 1), true)
end

function Cyclopedia.bidHouse(widget)
    local house = _getSelectedHouseData()
    if not house then
        return
    end

    if UI.transferArea:isVisible() then
        UI.transferArea:setVisible(false)
    end

    if UI.moveOutArea:isVisible() then
        UI.moveOutArea:setVisible(false)
    end

    local time = os.date("%Y-%m-%d, %H:%M CET", house.bidEnd)

    UI.ListBase:setVisible(false)
    UI.bidArea:setVisible(true)
    UI.bidArea.name:setText(house.name)
    UI.bidArea.size:setText(house.sqm .. " sqm")
    UI.bidArea.beds:setText(house.beds)
    UI.bidArea.rent:setText((house.rent))

    local labels = {{
        id = "hightestBidder",
        name = "Highest Bidder: ",
        value = house.bidName
    }, {
        id = "endTime",
        name = "End Time: ",
        value = time
    }, {
        id = "highestBid",
        name = "Highest Bid: ",
        value = house.hightestBid
    }}

    for _, value in ipairs(labels) do
        local child = UI.bidArea:getChildById(value.id)
        if child then
            child:destroy()
            UI.bidArea:getChildById(value.id .. "_value"):destroy()

            if UI.bidArea:getChildById("highestBid_gold") then
                UI.bidArea:getChildById("highestBid_gold"):destroy()
            end
        end
    end

    if UI.bidArea:getChildById("yourLimit") then
        UI.bidArea:getChildById("yourLimit"):destroy()
        UI.bidArea:getChildById("yourLimit_value"):destroy()
        UI.bidArea:getChildById("yourLimit_gold"):destroy()
    end

    if house.hasBid then
        for index, data in ipairs(labels) do
            local label = g_ui.createWidget("Label", UI.bidArea)
            label:setId(data.id)
            label:setText(data.name)
            label:setColor("#909090")
            label:setWidth(90)
            label:setHeight(15)
            label:setTextAlign(AlignRight)
            label:setMarginTop(2)

            if index == 1 then
                label:addAnchor(AnchorTop, "prev", AnchorBottom)
                label:addAnchor(AnchorLeft, "parent", AnchorLeft)
            else
                label:addAnchor(AnchorTop, labels[index - 1].id, AnchorBottom)
                label:addAnchor(AnchorLeft, "parent", AnchorLeft)
            end

            label:setMarginLeft(4)

            local value = g_ui.createWidget("Label", UI.bidArea)
            value:setId(data.id .. "_value")
            value:setText(data.value)
            value:setColor("#C0C0C0")
            value:addAnchor(AnchorTop, "prev", AnchorTop)
            value:addAnchor(AnchorLeft, "prev", AnchorRight)
            value:setMarginLeft(5)

            if data.id == "highestBid" then
                value:setWidth(90)
                value:setHeight(15)
                value:setMarginLeft(7)
                value:setTextAlign(AlignRight)

                local gold = g_ui.createWidget("UIWidget", UI.bidArea)
                gold:setId("highestBid_gold")
                gold:setImageSource("/game_cyclopedia/images/icon_gold")
                gold:addAnchor(AnchorTop, "prev", AnchorTop)
                gold:addAnchor(AnchorLeft, "prev", AnchorRight)
                gold:setMarginTop(2)
                gold:setMarginLeft(9)
            end
        end

        if house.bidHolderLimit then
            local label = g_ui.createWidget("Label", UI.bidArea)
            label:setId("yourLimit")
            label:setText("Your Limit: ")
            label:setColor("#909090")
            label:setWidth(90)
            label:setHeight(15)
            label:setTextAlign(AlignRight)
            label:setMarginTop(2)
            label:addAnchor(AnchorTop, "highestBid", AnchorBottom)
            label:addAnchor(AnchorLeft, "parent", AnchorLeft)

            local value = g_ui.createWidget("Label", UI.bidArea)
            value:setWidth(90)
            value:setHeight(15)
            value:setId("yourLimit_value")
            value:setText(comma_value(house.bidHolderLimit))
            value:setColor("#C0C0C0")
            value:addAnchor(AnchorTop, "prev", AnchorTop)
            value:addAnchor(AnchorLeft, "prev", AnchorRight)
            value:setMarginLeft(13)
            value:setTextAlign(AlignRight)

            local gold = g_ui.createWidget("UIWidget", UI.bidArea)
            gold:setId("yourLimit_gold")
            gold:setImageSource("/game_cyclopedia/images/icon_gold")
            gold:addAnchor(AnchorTop, "prev", AnchorTop)
            gold:addAnchor(AnchorLeft, "prev", AnchorRight)
            gold:setMarginTop(2)
            gold:setMarginLeft(7)
        end
    else
        if UI.bidArea:getChildById("soFar") then
            UI.bidArea:getChildById("soFar"):destroy()
        end

        local label = g_ui.createWidget("Label", UI.bidArea)
        label:setId("soFar")
        label:setText("There is not bid so far.")
        label:setColor("#C0C0C0")
        label:addAnchor(AnchorTop, "prev", AnchorBottom)
        label:addAnchor(AnchorLeft, "parent", AnchorLeft)
        label:setMarginTop(2)
    end

    if UI.bidArea:getChildById("bidArea") then
        UI.bidArea:getChildById("bidArea"):destroy()
    end

    local bidArea = g_ui.createWidget("HouseBidArea", UI.bidArea)
    bidArea:setId("bidArea")
    bidArea:addAnchor(AnchorTop, "prev", AnchorBottom)
    bidArea:addAnchor(AnchorLeft, "parent", AnchorLeft)
    bidArea:addAnchor(AnchorRight, "parent", AnchorRight)
    bidArea:setMarginTop(5)

    if house.bidHolderLimit then
        bidArea.textEdit:setText(house.bidHolderLimit)
    else
        bidArea.textEdit:setText(0)
    end

    function bidArea.textEdit:onTextChange(text, oldText)
        local convertedText = tonumber(text)
        if text ~= "" and type(convertedText) ~= "number" then
            self:setText(oldText)
        end

        if text == "" then
            UI.bidArea.bid:setEnabled(false)
        elseif convertedText then
            UI.bidArea.bid:setEnabled(true)
        end
    end

    if house.hasBid then
        bidArea.information:setText(string.format(
            "When the auction ends at %s the\nwinning bid plus the rent for the first month ( %s) will\nbe debited to your bank account.",
            time, (house.rent)))
    else
        bidArea.information:setText("When the auction ends, the winning bid plus the rent for\nthe first month( " ..
                                        (house.rent) .. ") will de debited yo your bank account.")
    end

    function UI.bidArea.cancel.onClick()
        UI.bidArea:setVisible(false)
        UI.ListBase:setVisible(true)
    end

    function UI.bidArea.bid:onClick()
        local value = tonumber(bidArea.textEdit:getText())
        if not value or value <= 0 then
            return
        end

        local confirmWindow
        local function yesCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end

            g_logger.info(string.format("[House] requestBidHouse id=%s value=%s canBid=%s", tostring(house.id),
                tostring(value), tostring(house.canBid)))
            g_game.requestBidHouse(house.id, value)
        end

        local function noCallback()
            if confirmWindow then
                confirmWindow:destroy()
                confirmWindow = nil
                Cyclopedia.Toggle(true, false, 5)
            end
        end

        if not confirmWindow then
            confirmWindow = displayGeneralBox(tr("Confirm House Action"), tr(
                "Do you really want to bid on the house '%s'?\nYour have set your bid limit to %s.\nWhen the auction ends, the winning bid plus the rent of %sfor the first month will be debited from your\nbank account.",
                house.name, comma_value(value), (house.rent)), {
                {
                    text = tr("Yes"),
                    callback = yesCallback
                },
                {
                    text = tr("No"),
                    callback = noCallback
                },
                anchor = AnchorHorizontalCenter
            }, yesCallback, noCallback)

            Cyclopedia.Toggle(true, false)
        end
    end
end

function Cyclopedia.houseRefresh()
    if Cyclopedia.House.lastTown then
        g_game.requestShowHouses(Cyclopedia.House.lastTown)

        if Cyclopedia.House.lastChangeState then
            if Cyclopedia.House.refreshEvent then
                return
            end

            Cyclopedia.House.refreshEvent = scheduleEvent(function()
                Cyclopedia.houseChangeState(Cyclopedia.House.lastChangeState)
                Cyclopedia.House.refreshEvent = nil
            end, 100)
        end
    end
end

function Cyclopedia.houseSort(widget, text, type)
    if Cyclopedia.House.Data then
        if type == 1 then
            table.sort(Cyclopedia.House.Data, function(a, b)
                return a.name < b.name
            end)
        elseif type == 2 then
            table.sort(Cyclopedia.House.Data, function(a, b)
                return a.sqm < b.sqm
            end)
        elseif type == 3 then
            -- block empty
        elseif type == 4 then
            table.sort(Cyclopedia.House.Data, function(a, b)
                if a.hasBid and not b.hasBid then
                    return true
                elseif not a.hasBid and b.hasBid then
                    return false
                else
                    return false
                end
            end)
        elseif type == 5 then
            table.sort(Cyclopedia.House.Data, function(a, b)
                if a.hasBid and not b.hasBid then
                    return true
                elseif not a.hasBid and b.hasBid then
                    return false
                else
                    return false
                end
            end)
        end

        Cyclopedia.reloadHouseList()
    end
end

function Cyclopedia.houseFilter(widget)
    local id = widget:getId()
    local brother

    if id == "HousesCheck" then
        brother = UI.TopBase.GuildhallsCheck
    else
        brother = UI.TopBase.HousesCheck
    end

    brother:setChecked(false)
    widget:setChecked(true)

    if not table.empty(Cyclopedia.House.Data) then
        _applyHouseFilters()
        Cyclopedia.reloadHouseList()
    end
end

function Cyclopedia.reloadHouseList()
    if not table.empty(Cyclopedia.House.Data) then
        UI.LateralBase.MapViewbase.noHouse:setVisible(false)
        UI.LateralBase.MapViewbase.houseImage:setVisible(false)
        if UI.LateralBase.MapViewbase.houseMinimap then
            UI.LateralBase.MapViewbase.houseMinimap:setVisible(false)
        end
        UI.LateralBase.MapViewbase.reload:setVisible(true)
        UI.LateralBase.AuctionLabel:setVisible(true)
        UI.LateralBase.AuctionText:setVisible(true)
        UI.ListBase.AuctionList:destroyChildren()

        for _, data in ipairs(Cyclopedia.House.Data) do
            if data.visible then
                local widget = g_ui.createWidget("House", UI.ListBase.AuctionList)
                widget.data = data
                widget:setId(data.id)
                widget:setText(data.name)
                widget.size:setColoredText("{Size:     , #909090}" .. data.sqm .. " sqm")
                widget.beds:setColoredText("{Max. Beds: ,#909090} " .. data.beds)
                widget.rent:setColoredText(data.rent)

                if data.description ~= "" then
                    local icon = g_ui.createWidget("HouseIcon", widget.icons)
                    -- icon:setImageSource("/game_cyclopedia/images/house-description")
                    icon:setTooltip(data.description)
                end

                if data.state == 0 then
                    if data.hasBid then
                        local function format(timestamp)
                            local difference = timestamp - os.time()
                            local hour = math.floor(difference / 3600)
                            local minutes = math.floor(difference % 3600 / 60)
                            return string.format("%02dh %02dmin", hour, minutes)
                        end

                        widget.status:setColoredText("{Status:  , #909090}{auctioned, #00F000} (Bid: " ..
                                                         data.hightestBid .. " Ends in: " .. format(data.bidEnd) .. ")")
                    else
                        widget.status:setColoredText("{Status:  , #909090}{auctioned, #00F000} (no bid yet)")
                    end
                elseif data.state == 2 then
                    widget.status:setColoredText("{Status:  , #909090}rented by " .. data.owner)
                end

                widget.onClick = Cyclopedia.selectHouse
                widget.onMouseRelease = function(clickedWidget, mousePos, button)
                    if button == MouseLeftButton then
                        Cyclopedia.selectHouse(clickedWidget)
                        return true
                    end
                    return false
                end

                if data.isYourOwner then
                    local icon = g_ui.createWidget("HouseIcon", widget.icons)
                    -- icon:setImageSource("/game_cyclopedia/images/house-owner-icon")
                end

                if widget.data.isTransferOwner then
                    local icon = g_ui.createWidget("HouseIcon", widget.icons)
                    icon:setImageSource("/game_cyclopedia/images/pending-transfer-house")
                end

                if data.isYourOwner and data.inTransfer then
                    local icon = g_ui.createWidget("HouseIcon", widget.icons)
                    icon:setImageSource("/game_cyclopedia/images/transfer-house")
                end

                if data.shop then
                    local icon = g_ui.createWidget("HouseIcon", widget.icons)
                    -- icon:setImageSource("/game_cyclopedia/images/house-shop")
                    icon:setTooltip("This house is a shop.")
                end
            end
        end

        if Cyclopedia.House.lastSelectedHouse then
            local last = UI.ListBase.AuctionList:getChildById(Cyclopedia.House.lastSelectedHouse:getId())
            last = last or UI.ListBase.AuctionList:getChildByIndex(1)
            Cyclopedia.selectHouse(last)
        else
            Cyclopedia.selectHouse(UI.ListBase.AuctionList:getChildByIndex(1))
        end
    else
        UI.LateralBase.MapViewbase.noHouse:setVisible(true)
        UI.LateralBase.MapViewbase.reload:setVisible(false)
        UI.LateralBase.MapViewbase.houseImage:setVisible(false)
        if UI.LateralBase.MapViewbase.houseMinimap then
            UI.LateralBase.MapViewbase.houseMinimap:setVisible(false)
        end
        UI.LateralBase.AuctionLabel:setVisible(false)
        UI.LateralBase.AuctionText:setVisible(false)
        UI.LateralBase.icons:destroyChildren()
        UI.LateralBase.yourLimitBidGold:setVisible(false)
        UI.LateralBase.yourLimitBid:setVisible(false)
        UI.LateralBase.yourLimitLabel:setVisible(false)
        UI.LateralBase.highestBid:setVisible(false)
        UI.LateralBase.highestBidGold:setVisible(false)
        UI.LateralBase.subAuctionLabel:setVisible(false)
        UI.LateralBase.subAuctionText:setVisible(false)
        UI.LateralBase.transferLabel:setVisible(false)
        UI.LateralBase.transferValue:setVisible(false)
        UI.LateralBase.transferGold:setVisible(false)
        resetButtons()
    end
end

function Cyclopedia.loadHouseList(data, other)
    if not UI then
        _cacheHouseList(data, other)
        return
    end

    if g_clock and g_clock.millis then
        houseLastShowResponseAt = g_clock.millis()
    end
    if houseShowFallbackEvent then
        removeEvent(houseShowFallbackEvent)
        houseShowFallbackEvent = nil
    end

    if Cyclopedia.House.ignore then
        Cyclopedia.House.ignore = false
        return
    end

    if houseLegacyFallbackEnabled and houseLegacyProbePending then
        houseLegacyProbePending = false
        if _countNumericEntries(data) > 0 then
            if houseShowFormat ~= "legacy" then
                houseShowFormat = "legacy"
                g_logger.info("[House] Legacy show format confirmed. Using legacy format for next requests.")
            end
        else
            houseShowFormat = "action"
            g_logger.warning("[House] Legacy probe returned empty list. Keeping action format.")
        end
    end

    g_logger.info(string.format("[House] onShowHouses received: entries=%d", _countNumericEntries(data)))

    local houses = {}

    if not table.empty(data) then
        local entries = _collectHouseEntries(data)

        for _, entry in ipairs(entries) do
            local i = entry.index
            local value = entry.value
            local state = tonumber(value.state) or 0
            local otherInfo = type(other) == "table" and (other[i] or other[i + 1]) or nil
            local house = _getHouseStaticData(value.houseId)
            local houseName = house and house.name or value.name or ("House #" .. tostring(value.houseId))
            local houseDescription = house and house.description or value.description or ""
            local houseRent = house and house.rent or value.rent or 0
            local houseBeds = house and house.beds or value.beds or 0
            local houseSqm = house and house.sqm or value.sqm or 0
            local isGuildHall = house and house.GH and house.GH > 0 or false
            local hasShop = (house and house.shop and house.shop > 0) or (value.shop and value.shop > 0) or false

            local data_t = {
                id = value.houseId,
                name = houseName,
                description = houseDescription,
                rent = houseRent,
                beds = houseBeds,
                sqm = houseSqm,
                gh = isGuildHall,
                shop = hasShop,
                visible = not isGuildHall,
                state = state,
                owner = (otherInfo and otherInfo.owner) and otherInfo.owner or "?",
                isYourBid = value.bidHolderLimit and value.bidHolderLimit > 0 and true or false,
                hasBid = value.bidEnd and value.bidEnd > 0 and true or false,
                bidEnd = value.bidEnd and value.bidEnd or nil,
                hightestBid = value.hightestBid and value.hightestBid or nil,
                bidName = (otherInfo and otherInfo.bidName) and otherInfo.bidName or nil,
                bidHolderLimit = value.bidHolderLimit and value.bidHolderLimit or nil,
                canBid = value.selfCanBid or value.canBid or 0,
                rented = state == 2 and true or false,
                paidUntil = value.paidUntil and value.paidUntil or nil,
                isYourOwner = (otherInfo and otherInfo.owner and otherInfo.owner:lower() == g_game.getLocalPlayer():getName():lower()) and true or false,
                inTransfer = state == 3 and true or false,
                transferName = (otherInfo and otherInfo.transferPlayer) and otherInfo.transferPlayer or nil,
                transferTime = value.time and value.time or 0,
                transferValue = value.transferValue and value.transferValue or 0,
                isTransferOwner = value.hasTransferOwner and value.hasTransferOwner > 0 and true or false,
                canAcceptTransfer = value.canAcceptTransfer and value.canAcceptTransfer or 0
            }

            table.insert(houses, data_t)
        end
    else
        UI.ListBase.AuctionList:destroyChildren()
    end

    table.sort(houses, function(a, b)
        return a.name < b.name
    end)

    Cyclopedia.House.Data = houses
    _applyHouseFilters()
    Cyclopedia.reloadHouseList()
end

controllerCyclopedia:registerOpcode(HOUSE_MESSAGE_OPCODE, onHouseAuctionMessageOpcode)
controllerCyclopedia:registerOpcode(HOUSE_LIST_OPCODE, onHouseListOpcode)

function Cyclopedia.selectTown(widget, text, optionData)
    local selectedType = optionData
    if selectedType == nil and type(widget) == "table" then
        if widget.getCurrentOption then
            local option = widget:getCurrentOption()
            if option then
                selectedType = option.data
                if not text and option.text then
                    text = option.text
                end
            end
        elseif widget.data ~= nil then
            selectedType = widget.data
        end
    end

    local name = text
    if selectedType == 0 or name == "Own Houses" then
        name = ""
    end
    if type(name) ~= "string" then
        name = tostring(name or "")
    end

    houseLegacyProbePending = false
    local sent = g_game.requestShowHouses(name)
    if sent == false then
        g_logger.warning(string.format("[House] requestShowHouses failed for town '%s'", name))
    end

    -- Auto-fallback: some servers expect [0xAD][town] while others expect [0xAD][0][town].
    if houseLegacyFallbackEnabled and houseShowFormat == "action" and g_clock and g_clock.millis then
        local requestAt = g_clock.millis()
        if houseShowFallbackEvent then
            removeEvent(houseShowFallbackEvent)
            houseShowFallbackEvent = nil
        end
        houseShowFallbackEvent = scheduleEvent(function()
            houseShowFallbackEvent = nil
            if houseLastShowResponseAt >= requestAt then
                return
            end

            g_logger.warning(string.format(
                "[House] No house response after action-format request. Retrying legacy format once (town='%s').", name))
            houseLegacyProbePending = true
            local previousFormat = houseShowFormat
            houseShowFormat = "legacy"
            g_game.requestShowHouses(name)
            houseShowFormat = previousFormat
        end, 900)
    end

    if name ~= "" then
        Cyclopedia.House.lastTown = name
    else
        Cyclopedia.House.lastTown = ""
    end
end

function Cyclopedia.selectHouse(widget)
    if not widget then
        return
    end

    local parent = widget:getParent()
    for i = 1, parent:getChildCount() do
        local child = parent:getChildByIndex(i)
        child:setChecked(false)
    end

    UI.LateralBase.icons:destroyChildren()

    if widget.data.isYourOwner then
        local icon = g_ui.createWidget("HouseIcon", UI.LateralBase.icons)
        -- icon:setImageSource("/game_cyclopedia/images/house-owner-icon")
    end

    if widget.data.isYourOwner and widget.data.inTransfer then
        local icon = g_ui.createWidget("HouseIcon", UI.LateralBase.icons)
        icon:setImageSource("/game_cyclopedia/images/transfer-house")
    end

    if widget.data.isTransferOwner then
        local icon = g_ui.createWidget("HouseIcon", UI.LateralBase.icons)
        icon:setImageSource("/game_cyclopedia/images/pending-transfer-house")
    end

    if widget.data.shop then
        local icon = g_ui.createWidget("HouseIcon", UI.LateralBase.icons)
        -- icon:setImageSource("/game_cyclopedia/images/house-shop")
        icon:setTooltip("This house is a shop.")
    end

    if widget.data.description ~= "" then
        local icon = g_ui.createWidget("HouseIcon", UI.LateralBase.icons)
        -- icon:setImageSource("/game_cyclopedia/images/house-description")
        icon:setTooltip(widget.data.description)
    end

    resetButtons()
    resetSelectedInfo()

    if widget.data.hasBid then
        UI.LateralBase.AuctionLabel:setText("Auction")

        local formattedDate = os.date("%b %d, %H:%M", widget.data.bidEnd)
        local date = string.format("%s %s", formattedDate, "CET")

        UI.LateralBase.AuctionText:setColoredText("{Hightest Bidder: , #909090}" .. widget.data.bidName ..
                                                      "\n{      End Time: , #909090}" .. date ..
                                                      "\n{   Highest Bid: , #909090}")
        UI.LateralBase.highestBid:setVisible(true)
        UI.LateralBase.highestBidGold:setVisible(true)
        UI.LateralBase.highestBid:setText(comma_value(widget.data.hightestBid))

        if widget.data.isYourBid then
            UI.LateralBase.yourLimitLabel:setVisible(true)
            UI.LateralBase.yourLimitBid:setVisible(true)
            UI.LateralBase.yourLimitBid:setText(comma_value(widget.data.bidHolderLimit))
            UI.LateralBase.yourLimitBidGold:setVisible(true)
        end
    elseif widget.data.rented or widget.data.inTransfer then
        local formattedDate = os.date("%b %d, %H:%M", widget.data.paidUntil)
        local date = string.format("%s %s", formattedDate, "CET")

        UI.LateralBase.AuctionLabel:setText("Rental Details")
        UI.LateralBase.AuctionText:setColoredText("{            Tenant: , #909090}" .. widget.data.owner ..
                                                      "\n{         Paid Until: , #909090}" .. date)

        if widget.data.inTransfer then
            formattedDate = os.date("%b %d, %H:%M", widget.data.transferTime)
            date = string.format("%s %s", formattedDate, "CET")

            UI.LateralBase.subAuctionLabel:setVisible(true)
            UI.LateralBase.subAuctionText:setVisible(true)
            UI.LateralBase.subAuctionText:setColoredText("{      New Owner:  , #909090}" .. widget.data.transferName ..
                                                             "\n{                Date:  , #909090}" .. date)
            UI.LateralBase.transferLabel:setVisible(true)
            UI.LateralBase.transferValue:setVisible(true)
            UI.LateralBase.transferGold:setVisible(true)
            UI.LateralBase.transferValue:setText(comma_value(widget.data.transferValue))
        end
    else
        UI.LateralBase.AuctionLabel:setText("Auction")
        UI.LateralBase.AuctionText:setText("There is no bid so far.\nBe the first to bid on this house.")
    end

    if widget.data.rented then
        if widget.data.isYourOwner then
            local button = g_ui.createWidget("Button", UI.LateralBase)
            button:setId("transferButton")
            button:setText("Transfer")
            button:setColor("#C0C0C0")
            -- button:setFont("verdana-bold-8px-antialiased")
            button:setWidth(64)
            button:setHeight(20)
            button:addAnchor(AnchorBottom, "parent", AnchorBottom)
            button:addAnchor(AnchorRight, "parent", AnchorRight)
            button:setMarginRight(7)
            button:setMarginBottom(7)
            button.onClick = Cyclopedia.transferHouse
            button = g_ui.createWidget("Button", UI.LateralBase)
            button:setId("moveOutButton")
            button:setText("Move Out")
            button:setColor("#C0C0C0")
            -- button:setFont("verdana-bold-8px-antialiased")
            button:setWidth(64)
            button:setHeight(20)
            button:addAnchor(AnchorTop, "prev", AnchorTop)
            button:addAnchor(AnchorRight, "prev", AnchorLeft)
            button:setMarginRight(5)
            button.onClick = Cyclopedia.moveOutHouse
        end
    elseif widget.data.inTransfer and not widget.data.isTransferOwner then
        local button = g_ui.createWidget("Button", UI.LateralBase)
        button:setId("cancelTransfer")
        button:setText("Cancel Transfer")
        button:setColor("#C0C0C0")
        -- button:setFont("verdana-bold-8px-antialiased")
        button:setWidth(86)
        button:setHeight(20)
        button:addAnchor(AnchorBottom, "parent", AnchorBottom)
        button:addAnchor(AnchorRight, "parent", AnchorRight)
        button:setMarginRight(7)
        button:setMarginBottom(7)
        button.onClick = Cyclopedia.cancelTransfer
    elseif widget.data.isTransferOwner then
        local button = g_ui.createWidget("Button", UI.LateralBase)
        button:setId("rejectTransfer")
        button:setText("Reject Transfer")
        button:setColor("#C0C0C0")
        -- button:setFont("verdana-bold-8px-antialiased")
        button:setWidth(86)
        button:setHeight(20)
        button:addAnchor(AnchorBottom, "parent", AnchorBottom)
        button:addAnchor(AnchorRight, "parent", AnchorRight)
        button:setMarginRight(7)
        button:setMarginBottom(7)
        button:setTextOffset(topoint(0 .. " " .. 0))
        button.onClick = Cyclopedia.rejectTransfer

        local transferButton = g_ui.createWidget("Button", UI.LateralBase)
        transferButton:setId("acceptTransfer")
        transferButton:setText("Accept Transfer")
        transferButton:setColor("#C0C0C0")
        -- transferButton:setFont("verdana-bold-8px-antialiased")
        transferButton:setWidth(86)
        transferButton:setHeight(20)
        transferButton:addAnchor(AnchorTop, "prev", AnchorTop)
        transferButton:addAnchor(AnchorRight, "prev", AnchorLeft)
        transferButton:setMarginRight(5)
        transferButton:setTextOffset(topoint(0 .. " " .. 0))
        transferButton.onClick = Cyclopedia.acceptTransfer

        if widget.data.canAcceptTransfer ~= 0 then
            transferButton:setEnabled(false)
        else
            transferButton:setEnabled(true)
        end
    else
        local button = g_ui.createWidget("Button", UI.LateralBase)
        button:setId("bidButton")
        button:setText("Bid")
        button:setColor("#C0C0C0")
        -- button:setFont("verdana-bold-8px-antialiased")
        button:setWidth(64)
        button:setHeight(20)
        button:addAnchor(AnchorBottom, "parent", AnchorBottom)
        button:addAnchor(AnchorRight, "parent", AnchorRight)
        button:setMarginRight(7)
        button:setMarginBottom(7)
        button.onClick = Cyclopedia.bidHouse

        if widget.data.canBid == 0 then
            button:setEnabled(true)
            button:setTooltip("")
        else
            local tooltip = BID_ERROR_TOOLTIPS[widget.data.canBid] or
                                string.format("This house cannot be bid on right now. Server code: %s.", tostring(widget.data.canBid))
            button:setTooltip(tooltip)
            button:setEnabled(false)
        end
    end

    local staticHouse = _getHouseStaticData(widget.data.id)
    local previewPosition = _getHousePreviewPosition(staticHouse)
    g_logger.info(string.format(
        "[House] selectHouse id=%s name='%s' canBid=%s rent=%s sqm=%s beds=%s preview=%s static=%s",
        tostring(widget.data.id), tostring(widget.data.name), tostring(widget.data.canBid), tostring(widget.data.rent),
        tostring(widget.data.sqm), tostring(widget.data.beds),
        previewPosition and string.format("%d,%d,%d", previewPosition.x, previewPosition.y, previewPosition.z) or "none",
        staticHouse and "yes" or "no"))

    widget:setChecked(true)
    UI.LateralBase.MapViewbase.noHouse:setVisible(false)
    UI.LateralBase.MapViewbase.reload:setVisible(false)
    UI.LateralBase.MapViewbase.houseImage:setVisible(false)
    if UI.LateralBase.MapViewbase.houseMinimap then
        UI.LateralBase.MapViewbase.houseMinimap:setVisible(false)
    end

    if previewPosition and UI.LateralBase.MapViewbase.houseMinimap then
        local minimap = UI.LateralBase.MapViewbase.houseMinimap
        minimap:setVisible(true)
        minimap:setCameraPosition(previewPosition)
        minimap:setCrossPosition(previewPosition)
    else
        local imagePath = string.format("/game_cyclopedia/images/houses/%s.png", widget.data.id)
        if g_resources.fileExists(imagePath) then
            UI.LateralBase.MapViewbase.noHouse:setVisible(false)
            UI.LateralBase.MapViewbase.reload:setVisible(false)
            UI.LateralBase.MapViewbase.houseImage:setVisible(true)
            UI.LateralBase.MapViewbase.houseImage:setImageSource(imagePath)
        else
            UI.LateralBase.MapViewbase.noHouse:setVisible(true)
            if UI.LateralBase.MapViewbase.noHouseLabel then
                if houseStaticDataLoaded then
                    UI.LateralBase.MapViewbase.noHouseLabel:setText("Preview not available")
                else
                    UI.LateralBase.MapViewbase.noHouseLabel:setText("House data unavailable")
                end
            end
        end
    end

    --[[
    UI.LateralBase.MapViewbase.houseImage:setVisible(true)
    HTTP.downloadImage("https://next-stage.pl/images/houses/A%20Horse%20farm.jpeg", function(path, err)
        if err then g_logger.warning("HTTP error: " .. err .. " - ") return end
        UI.LateralBase.MapViewbase.houseImage:setImageSource(path)
      end)
    ]]--

    Cyclopedia.House.lastSelectedHouse = widget
end
