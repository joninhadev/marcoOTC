--[[
    House System Debug Module
    Allows testing and debugging of the house/bidhouse system
    
    Usage in terminal:
        HouseDebug.test()           - Run full connection test
        HouseDebug.requestHouses()  - Request houses from server
        HouseDebug.showStatus()     - Show current system status
        HouseDebug.enableLogging()  - Enable detailed logging
]]

HouseDebug = {}
if _G then
    _G.HouseDebug = HouseDebug
end
HouseDebug.loggingEnabled = false
HouseDebug.lastRequest = nil
HouseDebug.lastResponse = nil

local function countNumericEntries(t)
    if type(t) ~= "table" then
        return 0
    end

    local count = 0
    for k, v in pairs(t) do
        if type(k) == "number" and type(v) == "table" then
            count = count + 1
        end
    end
    return count
end

-- Color codes for console output
local Colors = {
    Reset = "\27[0m",
    Bold = "\27[1m",
    Green = "\27[32m",
    Red = "\27[31m",
    Yellow = "\27[33m",
    Blue = "\27[34m",
    Cyan = "\27[36m"
}

-- Log function with colors
local function log(message, color)
    color = color or Colors.Reset
    print(color .. "[HouseDebug] " .. message .. Colors.Reset)
end

-- Check if system is properly initialized
function HouseDebug.checkInitialization()
    log("=== HOUSE SYSTEM INITIALIZATION CHECK ===", Colors.Bold)
    
    -- Check if Cyclopedia exists
    if not Cyclopedia then
        log("❌ Cyclopedia module not loaded!", Colors.Red)
        return false
    end
    log("✓ Cyclopedia module loaded", Colors.Green)
    
    -- Check if House namespace exists
    if not Cyclopedia.House then
        log("❌ Cyclopedia.House not initialized!", Colors.Red)
        return false
    end
    log("✓ Cyclopedia.House namespace exists", Colors.Green)
    
    -- Check required functions
    local requiredFunctions = {
        "loadHouseList",
        "houseMessage",
        "bidHouse",
        "selectHouse"
    }
    
    for _, funcName in ipairs(requiredFunctions) do
        if type(Cyclopedia[funcName]) == "function" then
            log("✓ Cyclopedia." .. funcName .. " exists", Colors.Green)
        else
            log("❌ Cyclopedia." .. funcName .. " NOT FOUND", Colors.Red)
        end
    end
    
    -- Check g_game API
    if not g_game then
        log("❌ g_game API not available!", Colors.Red)
        return false
    end
    log("✓ g_game API available", Colors.Green)
    
    local gameFunctions = {
        "requestShowHouses",
        "requestBidHouse",
        "requestMoveOutHouse",
        "requestTransferHouse"
    }
    
    for _, funcName in ipairs(gameFunctions) do
        if type(g_game[funcName]) == "function" then
            log("✓ g_game." .. funcName .. " available", Colors.Green)
        else
            log("❌ g_game." .. funcName .. " NOT AVAILABLE", Colors.Red)
        end
    end
    
    return true
end

-- Request houses from server
function HouseDebug.requestHouses(town)
    town = town or ""
    log("Requesting houses from server..." .. (town ~= "" and " (Town: " .. town .. ")" or ""), Colors.Cyan)
    
    HouseDebug.lastRequest = {
        action = "requestShowHouses",
        town = town,
        timestamp = os.time(),
        clientVersion = g_game.getClientVersion()
    }
    
    log("Client version: " .. HouseDebug.lastRequest.clientVersion, Colors.Yellow)
    
    g_game.requestShowHouses(town)
    
    log("Request sent. Waiting for server response...", Colors.Yellow)
    log("⏳ Response will be handled by Cyclopedia.loadHouseList callback", Colors.Blue)
end

-- Test house data reception
function HouseDebug.testHousesReceived()
    if not Cyclopedia.House.Data or table.empty(Cyclopedia.House.Data) then
        log("❌ No house data received yet", Colors.Red)
        return false
    end
    
    log("✓ House data received! Count: " .. #Cyclopedia.House.Data, Colors.Green)
    
    for i, house in ipairs(Cyclopedia.House.Data) do
        log(string.format("  [%d] %s (ID: %d, State: %d)", i, house.name, house.id, house.state), Colors.Cyan)
        if house.hasBid then
            log(string.format("      Auction Info: Bid=%.0f, Ends in %d seconds", 
                house.bidEnd, house.bidEnd - os.time()), Colors.Yellow)
        end
    end
    
    return true
end

-- Show current system status
function HouseDebug.showStatus()
    log("=== HOUSE SYSTEM STATUS ===", Colors.Bold)
    
    print("\n--- Connection Status ---")
    if g_game.isOnline() then
        log("Online: YES", Colors.Green)
    else
        log("Online: NO", Colors.Red)
    end
    
    print("\n--- Data Status ---")
    if Cyclopedia.House.Data then
        local visible = 0
        for _, house in ipairs(Cyclopedia.House.Data) do
            if house.visible then
                visible = visible + 1
            end
        end
        log("House data loaded: " .. #Cyclopedia.House.Data .. " houses (visible: " .. visible .. ")", Colors.Green)
    else
        log("House data: NOT LOADED", Colors.Yellow)
    end
    
    print("\n--- Last Request ---")
    if HouseDebug.lastRequest then
        log("Action: " .. HouseDebug.lastRequest.action, Colors.Cyan)
        log("Time: " .. os.date("%Y-%m-%d %H:%M:%S", HouseDebug.lastRequest.timestamp), Colors.Cyan)
    else
        log("No requests made yet", Colors.Yellow)
    end
    
    print("\n--- Callbacks Registered ---")
    log("Watching for server callbacks: onShowHouses, onHouseMessage", Colors.Blue)
    
    print()
end

-- Run full connection test
function HouseDebug.test()
    log("=== STARTING HOUSE SYSTEM CONNECTION TEST ===", Colors.Bold)
    
    -- Step 1: Check initialization
    print("\nStep 1: System Initialization Check")
    if not HouseDebug.checkInitialization() then
        log("❌ System not properly initialized!", Colors.Red)
        return false
    end
    
    -- Step 2: Show status
    print("\nStep 2: Current System Status")
    HouseDebug.showStatus()
    
    -- Step 3: Request houses
    print("\nStep 3: Requesting Houses from Server")
    if g_game.isOnline() then
        HouseDebug.requestHouses("")
    else
        log("⚠️  Game not online. Cannot request houses.", Colors.Yellow)
    end
    
    log("=== TEST COMPLETE ===", Colors.Bold)
    log("Monitor the console for house data reception", Colors.Blue)
    
    return true
end

-- Enable or disable logging
function HouseDebug.enableLogging(enabled)
    HouseDebug.loggingEnabled = enabled
    if enabled then
        log("Logging ENABLED", Colors.Green)
        log("All house events will be logged to console", Colors.Green)
        
        -- Wrap Cyclopedia functions with logging
        local originalLoadHouseList = Cyclopedia.loadHouseList
        function Cyclopedia.loadHouseList(data, other)
            local received = countNumericEntries(data)
            log("onShowHouses event triggered - Houses received: " .. received, Colors.Green)
            if data then
                local shown = 0
                for i, houseData in pairs(data) do
                    if type(i) == "number" and type(houseData) == "table" then
                        log("  - House: " .. (HOUSE[houseData.houseId] and HOUSE[houseData.houseId].name or "Unknown") ..
                            " (ID: " .. tostring(houseData.houseId) .. ", idx=" .. tostring(i) .. ")", Colors.Cyan)
                        shown = shown + 1
                        if shown >= 3 then
                            break
                        end
                    end
                end
                if received > 3 then
                    log("  ... and " .. (received - 3) .. " more", Colors.Cyan)
                end
            end
            return originalLoadHouseList(data, other)
        end

        local originalHouseMessage = Cyclopedia.houseMessage
        function Cyclopedia.houseMessage(houseId, type, message)
            log("📨 onHouseMessage event - HouseID: " .. houseId .. ", Type: " .. type .. ", Message: " .. message, Colors.Green)
            return originalHouseMessage(houseId, type, message)
        end
    else
        log("Logging DISABLED", Colors.Yellow)
    end
end

-- Print house data in table format
function HouseDebug.showHouses()
    if not Cyclopedia.House.Data or table.empty(Cyclopedia.House.Data) then
        log("No house data to display", Colors.Yellow)
        return
    end
    
    log("=== AVAILABLE HOUSES ===", Colors.Bold)
    
    for i, house in ipairs(Cyclopedia.House.Data) do
        local status = ""
        if house.state == 0 then
            status = "🔨 Auctioned"
            if house.isYourBid then status = status .. " (Your Bid)" end
        elseif house.state == 2 then
            status = "🏠 Rented by " .. (house.owner or "?")
            if house.isYourOwner then status = "🏠 Your House" end
        else
            status = "Status: " .. house.state
        end
        
        log(string.format("[%d] %s - %d sqm, %d beds, Rent: %s gold", 
            i, house.name, house.sqm, house.beds, house.rent), Colors.Cyan)
        log("    " .. status, Colors.Yellow)
    end
    
    print()
end

-- Test a house bid  
function HouseDebug.testBid(houseIndex, bidAmount)
    houseIndex = houseIndex or 1
    bidAmount = bidAmount or 1000
    
    if not Cyclopedia.House.Data or #Cyclopedia.House.Data < houseIndex then
        log("Invalid house index", Colors.Red)
        return
    end
    
    local house = Cyclopedia.House.Data[houseIndex]
    log("Testing bid on house: " .. house.name .. " (ID: " .. house.id .. ")", Colors.Cyan)
    log("Bid amount: " .. bidAmount, Colors.Cyan)
    
    g_game.requestBidHouse(house.id, bidAmount)
    log("Bid request sent to server", Colors.Yellow)
end

-- Display help
function HouseDebug.help()
    print([===[
╔════════════════════════════════════════════════════════════════╗
║           HOUSE SYSTEM DEBUG COMMANDS                          ║
╚════════════════════════════════════════════════════════════════╝

🔍 Diagnóstico:
  HouseDebug.test()              - Full connection test
  HouseDebug.checkInitialization() - Check module setup
  HouseDebug.showStatus()        - Show current status
  
📡 Servidor:
  HouseDebug.requestHouses()     - Request houses (all towns)
  HouseDebug.requestHouses("town") - Request from specific town
  
📊 Dados:
  HouseDebug.showHouses()        - Show received houses
  HouseDebug.testHousesReceived() - Check if data exists
  
🔧 Debug:
  HouseDebug.enableLogging()     - Enable detailed logging
  HouseDebug.enableLogging(false) - Disable logging
  HouseDebug.testBid(1, 5000)    - Test bid on house 1 for 5000
  
ℹ️  Ajuda:
  HouseDebug.help()              - Show this message

]===])
end

-- Auto-print help on module load
print("\n")
log("House Debug Module Loaded! Type: HouseDebug.help()", Colors.Green)
print()
