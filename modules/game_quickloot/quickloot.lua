QuickLoot = {}

local quickLootActionRoles = {
    [0] = 'obtain',
    [1] = 'obtain',
    [2] = 'loot',
    [4] = 'loot',
    [5] = 'loot',
    [6] = 'obtain'
}

local function getQuickLootActionRole(actionId)
    return quickLootActionRoles[actionId]
end

local function normalizeQuickLootPosition(position)
    if not position then
        return nil
    end

    return {
        x = tonumber(position.x) or 0,
        y = tonumber(position.y) or 0,
        z = tonumber(position.z) or 0
    }
end

local function areQuickLootPositionsEqual(a, b)
    return a and b and a.x == b.x and a.y == b.y and a.z == b.z
end

local function getQuickLootContainerRefKey(slotId, role)
    if not slotId or not role then
        return nil
    end

    return string.format('%s:%s', tostring(slotId), role)
end

local function getFilter(id)
    local filter = {
        [1] = 0,
        [2] = 1
    }
    return filter[id]
end

quickLootController = Controller:new()
quickLootController:setUI('quickloot')
function quickLootController:onInit()

    QuickLoot.Define()

    QuickLoot.data = {
        filter = 1,
        loots = {
            [0] = {},
            {}
        },
        containerRefs = {}
    }

    quickLootController.ui:hide()

    quickLootController:registerEvents(g_game, {
        onQuickLootContainers = QuickLoot.start
    })
    Keybind.new("Loot", "Quick Loot Nearby Corpses", "Alt+Q", "")
    Keybind.bind("Loot", "Quick Loot Nearby Corpses", {
      {
        type = KEY_DOWN,
        callback = function() g_game.sendQuickLoot(2) end,
      }
    })

end

function quickLootController:onTerminate()
    Keybind.delete("Loot", "Quick Loot Nearby Corpses")
    if QuickLoot.mouseGrabberWidget then
        QuickLoot.mouseGrabberWidget:destroy()
        QuickLoot.mouseGrabberWidget = nil
    end

    QuickLoot = {}
end

function quickLootController:onGameStart()
    if not g_game.getFeature(GameThingQuickLoot) then
        return
    end
    if not QuickLoot.mouseGrabberWidget then
        QuickLoot.mouseGrabberWidget = g_ui.createWidget("UIWidget")
    end
    QuickLoot.mouseGrabberWidget:setVisible(false)
    QuickLoot.mouseGrabberWidget:setFocusable(false)

    QuickLoot.mouseGrabberWidget.onMouseRelease = QuickLoot.onChooseItem
    QuickLoot.lastSelectBag = nil
    QuickLoot.ErrorWindow = nil
    QuickLoot.lootContainers = {}

    quickLootController.ui.information.vipPanel.premium:setOn(not g_game.getLocalPlayer():isPremium())
    QuickLoot.load()
    QuickLoot.updatePlayerBackpackIndicator()
    QuickLoot.updateAllContainerIndicators()

    g_game.requestQuickLootBlackWhiteList(getFilter(QuickLoot.data.filter),
        #QuickLoot.data.loots[QuickLoot.data.filter], QuickLoot.data.loots[QuickLoot.data.filter])
end

function quickLootController:onGameEnd()
    if not g_game.getFeature(GameThingQuickLoot) then
        return
    end
    QuickLoot.save()
    QuickLoot.toggle()
    QuickLoot.lootContainers = {}
    QuickLoot.updatePlayerBackpackIndicator()
    QuickLoot.updateAllContainerIndicators()
    if quickLootController.ui:isVisible() then
        quickLootController.ui:hide()
    end
end

function QuickLoot.Define()
    function QuickLoot.isItemConfiguredAsLootContainer(itemId)
        if not itemId or itemId <= 0 or not QuickLoot.lootContainers then
            return false
        end

        for _, container in pairs(QuickLoot.lootContainers) do
            local obtainContainerId = tonumber(container[2]) or 0
            local lootContainerId = tonumber(container[3]) or 0
            if itemId == obtainContainerId or itemId == lootContainerId then
                return true
            end
        end

        return false
    end

    function QuickLoot.getTrackedContainerRef(slotId, role)
        if not QuickLoot.data or type(QuickLoot.data.containerRefs) ~= 'table' then
            return nil
        end

        local key = getQuickLootContainerRefKey(slotId, role)
        return key and QuickLoot.data.containerRefs[key] or nil
    end

    function QuickLoot.setTrackedContainerRef(slotId, role, item, position)
        if not slotId or not role or not item then
            return false
        end

        local key = getQuickLootContainerRefKey(slotId, role)
        local trackedPosition = normalizeQuickLootPosition(position or item:getPosition())
        if not key or not trackedPosition then
            return false
        end

        QuickLoot.data.containerRefs[key] = {
            itemId = item:getId(),
            position = trackedPosition,
            stackPos = item:getStackPos()
        }
        return true
    end

    function QuickLoot.clearTrackedContainerRef(slotId, role)
        if not QuickLoot.data or type(QuickLoot.data.containerRefs) ~= 'table' then
            return false
        end

        local key = getQuickLootContainerRefKey(slotId, role)
        if not key or not QuickLoot.data.containerRefs[key] then
            return false
        end

        QuickLoot.data.containerRefs[key] = nil
        return true
    end

    function QuickLoot.itemMatchesContainerRef(item, ref, position)
        if not item or not ref then
            return false
        end

        local expectedItemId = tonumber(ref.itemId) or 0
        if item:getId() <= 0 or item:getId() ~= expectedItemId then
            return false
        end

        local itemPosition = normalizeQuickLootPosition(position or item:getPosition())
        local refPosition = normalizeQuickLootPosition(ref.position)
        if not areQuickLootPositionsEqual(itemPosition, refPosition) then
            return false
        end

        if ref.stackPos ~= nil and item:getStackPos() ~= ref.stackPos then
            return false
        end

        return true
    end

    function QuickLoot.itemMatchesAnyOpenContainer(item, position)
        if not item then
            return false
        end

        for _, container in pairs(g_game.getContainers()) do
            local containerItem = container:getContainerItem()
            if containerItem and QuickLoot.itemMatchesContainerRef(item, {
                    itemId = containerItem:getId(),
                    position = containerItem:getPosition(),
                    stackPos = containerItem:getStackPos()
                }, position) then
                return true
            end
        end

        return false
    end

    function QuickLoot.isTrackedLootContainerItem(item, position)
        if not item or item:getId() <= 0 or not QuickLoot.lootContainers then
            return false
        end

        local itemId = item:getId()
        local hasConfiguredMatch = false
        local hasTrackedReference = false

        for _, container in pairs(QuickLoot.lootContainers) do
            local slotId = container[1]
            local obtainContainerId = tonumber(container[2]) or 0
            local lootContainerId = tonumber(container[3]) or 0

            if itemId == obtainContainerId then
                hasConfiguredMatch = true
                local trackedRef = QuickLoot.getTrackedContainerRef(slotId, 'obtain')
                if trackedRef then
                    hasTrackedReference = true
                    if QuickLoot.itemMatchesContainerRef(item, trackedRef, position) then
                        return true
                    end
                end
            end

            if itemId == lootContainerId then
                hasConfiguredMatch = true
                local trackedRef = QuickLoot.getTrackedContainerRef(slotId, 'loot')
                if trackedRef then
                    hasTrackedReference = true
                    if QuickLoot.itemMatchesContainerRef(item, trackedRef, position) then
                        return true
                    end
                end
            end
        end

        if not hasConfiguredMatch then
            return false
        end

        if hasTrackedReference then
            return false
        end

        return QuickLoot.itemMatchesAnyOpenContainer(item, position)
    end

    function QuickLoot.pruneTrackedContainerRefs()
        if type(QuickLoot.data.containerRefs) ~= 'table' then
            QuickLoot.data.containerRefs = {}
            return false
        end

        local validRefs = {}
        if QuickLoot.lootContainers then
            for _, container in pairs(QuickLoot.lootContainers) do
                local slotId = container[1]
                local obtainContainerId = tonumber(container[2]) or 0
                local lootContainerId = tonumber(container[3]) or 0

                if obtainContainerId > 0 then
                    validRefs[getQuickLootContainerRefKey(slotId, 'obtain')] = obtainContainerId
                end

                if lootContainerId > 0 then
                    validRefs[getQuickLootContainerRefKey(slotId, 'loot')] = lootContainerId
                end
            end
        end

        local changed = false
        for key, ref in pairs(QuickLoot.data.containerRefs) do
            if not validRefs[key] or (tonumber(ref.itemId) or 0) ~= validRefs[key] then
                QuickLoot.data.containerRefs[key] = nil
                changed = true
            end
        end

        return changed
    end

    function QuickLoot.updatePlayerBackpackIndicator()
        local inventoryModule = modules.game_inventory
        if not inventoryModule or not inventoryModule.inventoryController or not inventoryModule.inventoryController.ui then
            return
        end

        local backpackSlot = inventoryModule.inventoryController.ui.onPanel and inventoryModule.inventoryController.ui.onPanel.backpack
        if not backpackSlot then
            return
        end

        local indicator = backpackSlot:getChildById('quickLootIndicator')
        if not indicator then
            return
        end

        local player = g_game.getLocalPlayer()
        local backpackItem = player and player:getInventoryItem(InventorySlotBack)
        local backpackItemId = backpackItem and backpackItem:getId() or 0

        indicator:setVisible(QuickLoot.isTrackedLootContainerItem(backpackItem))
    end

    function QuickLoot.updateContainerWindowIndicator(container)
        if not container or not container.window or container.window:isDestroyed() then
            return
        end

        local miniwindowIcon = container.window:getChildById('miniwindowIcon')
        if not miniwindowIcon then
            return
        end

        miniwindowIcon:setVisible(false)
    end

    function QuickLoot.updateAllContainerIndicators()
        for _, container in pairs(g_game.getContainers()) do
            QuickLoot.updateContainerWindowIndicator(container)
        end

        if modules.game_containers and modules.game_containers.updateQuickLootIndicators then
            modules.game_containers.updateQuickLootIndicators()
        end
    end

    function QuickLoot.filter(widget, isChecked)
        widget:setChecked(true)

        isChecked = true

        local accepted = quickLootController.ui.filters.accepted
        local skipped = quickLootController.ui.filters.skipped
        local add_text = string.format("Add to %s Loot List", widget:getId():gsub("^%l", string.upper))
        local clear_text = string.format("Clear %s Loot List", widget:getId():gsub("^%l", string.upper))

        if widget == skipped and isChecked then
            quickLootController.ui.filters.accepted:setChecked(false)
            quickLootController.ui.filters.add:setText(add_text)
            quickLootController.ui.filters.clear:setText(clear_text)

            QuickLoot.data.filter = 1
        end

        if widget == accepted and isChecked then
            quickLootController.ui.filters.skipped:setChecked(false)
            quickLootController.ui.filters.add:setText(add_text)
            quickLootController.ui.filters.clear:setText(clear_text)

            QuickLoot.data.filter = 2
        end

        g_game.requestQuickLootBlackWhiteList(getFilter(QuickLoot.data.filter),
            #QuickLoot.data.loots[QuickLoot.data.filter], QuickLoot.data.loots[QuickLoot.data.filter])
        QuickLoot.loadFilterItems()
    end

    function QuickLoot.lootExists(itemId, filter)
        if not filter then
            filter = QuickLoot.data.filter
        end
        return table.contains(QuickLoot.data.loots[filter], itemId)
    end

    function QuickLoot.addLootList(itemId,filter)
        if not filter then
            filter = QuickLoot.data.filter
        end
        if table.contains(QuickLoot.data.loots[filter], itemId) then
            return
        end

        table.insert(QuickLoot.data.loots[filter], itemId)

        g_game.requestQuickLootBlackWhiteList(getFilter(filter),
            #QuickLoot.data.loots[filter], QuickLoot.data.loots[filter])
        if quickLootController.ui:isVisible() then
            QuickLoot.loadFilterItems()
        end
    end
    function QuickLoot.clearFilterItems()
        QuickLoot.data.loots[QuickLoot.data.filter] = {}

        g_game.requestQuickLootBlackWhiteList(getFilter(QuickLoot.data.filter),
            #QuickLoot.data.loots[QuickLoot.data.filter], QuickLoot.data.loots[QuickLoot.data.filter])
        QuickLoot.loadFilterItems()
    end

    function QuickLoot.removeLootList(itemId, filter)
        if not filter then
            filter = QuickLoot.data.filter
        end
        if not table.contains(QuickLoot.data.loots[filter], itemId) then
            return
        end

        table.removevalue(QuickLoot.data.loots[filter], itemId)

        g_game.requestQuickLootBlackWhiteList(getFilter(filter),
            #QuickLoot.data.loots[filter], QuickLoot.data.loots[filter])
        if quickLootController.ui:isVisible() then
            QuickLoot.loadFilterItems()
        end
    end

    function QuickLoot.load()
        local file = string.format("/settings/%s_containers.json",
            g_game.getLocalPlayer():getName():lower():gsub("%s+", "_"))

        if g_resources.fileExists(file) then
            local status, result = pcall(function()
                return json.decode(g_resources.readFileContents(file))
            end)

            if not status then
                return g_logger.error("Error while reading containers settings file. " .. result)
            end

            if result == nil then
                QuickLoot.data = {
                    filter = 1,
                    loots = {{}, {}},
                    containerRefs = {}
                }
            else
                QuickLoot.data = result
            end

        else
            QuickLoot.data = {
                filter = 1,
                loots = {{}, {}},
                containerRefs = {}
            }
        end

        if type(QuickLoot.data.containerRefs) ~= 'table' then
            QuickLoot.data.containerRefs = {}
        end

        if type(QuickLoot.data.lootContainers) == 'table' then
            QuickLoot.lootContainers = QuickLoot.data.lootContainers
        end
    end

    function QuickLoot.save()
        QuickLoot.data.lootContainers = QuickLoot.lootContainers
        local file = string.format("/settings/%s_containers.json",
            g_game.getLocalPlayer():getName():lower():gsub("%s+", "_"))
        local status, result = pcall(function()
            return json.encode(QuickLoot.data, 2)
        end)

        if not status then
            return g_logger.warning("Error while saving QuickLoot settings. Data won't be saved. Details: " .. result)
        end

        if result:len() > 104857600 then
            return g_logger.error("Something went wrong, file is above 100MB, won't be saved")
        end

        -- Safely attempt to write the file, ignoring errors during logout
        local writeStatus, writeError = pcall(function()
            return g_resources.writeFileContents(file, result)
        end)
        
        if not writeStatus then
            -- Log the error but don't spam the console during normal logout
            g_logger.debug("Could not save QuickLoot settings during logout: " .. tostring(writeError))
        end
    end

    function QuickLoot.start(quickLootFallbackToMainContainer, lootContainers)
        local player = g_game.getLocalPlayer()
        local vipPanel = quickLootController.ui.information.vipPanel
        local loots = lootContainers
        local fallback = quickLootFallbackToMainContainer

        -- Store lootContainers globally so other modules can access it
        -- Store a copy to avoid interfering with the local variable
        QuickLoot.lootContainers = {}
        if lootContainers then
            for i, container in ipairs(lootContainers) do
                QuickLoot.lootContainers[i] = {container[1], container[2], container[3]}
            end
        end

        if QuickLoot.pruneTrackedContainerRefs() then
            QuickLoot.save()
        end

        QuickLoot.loadFilterItems()

        local filter = {
            [1] = "skipped",
            [2] = "accepted"
        }

        QuickLoot.filter(quickLootController.ui.filters[filter[QuickLoot.data.filter]], true)
        quickLootController.ui.list:getLayout():disableUpdates()
        quickLootController.ui.list:destroyChildren()

        quickLootController.ui.fallbackPanel.checkbox:setChecked(fallback)
        -- LuaFormatter off
		local slotBags = {
			{ color = "#484848", name = "Unassigned", type = 31 },
			{ color = "#414141", name = "Gold", type = 30 },
			{ color = "#484848", name = "Armors", type = 1 },
			{ color = "#414141", name = "Amulets", type = 2  },
			{ color = "#484848", name = "Boots", type = 3 },
			{ color = "#414141", name = "Containers", type = 4 },
			{ color = "#484848", name = "Creature\nProducts", type = 24 },
			{ color = "#414141", name = "Decoration", type = 5 },
			{ color = "#484848", name = "Food", type = 6 },
			{ color = "#414141", name = "Helmets\nand Hats", type =7 },
			{ color = "#484848", name = "Legs", type = 8 },
			{ color = "#414141", name = "Others", type = 9 },

			{ color = "#414141", name = "Potions", type = 10 },
			{ color = "#484848", name = "Rings", type = 11 },
			{ color = "#414141", name = "Runes", type = 12 },
			{ color = "#484848", name = "Shields", type = 13 },
			{ color = "#414141", name = "Tools", type = 14 },
			{ color = "#484848", name = "Valuables", type = 15 },
			{ color = "#414141", name = "Weapons:\nAmmo", type = 16 },
			{ color = "#484848", name = "Weapons:\nAxes", type = 17 },
			{ color = "#414141", name = "Weapons:\nClubs", type = 18 },
			{ color = "#484848", name = "Weapons:\nDistance", type = 19 },
			{ color = "#414141", name = "Weapons:\nSwords", type = 20 },
			{ color = "#484848", name = "Weapons:\nWands", type = 21 },
			--{ color = "#414141", name = "Quivers" , type = 25 },

		}
		-- LuaFormatter on

        for _, slot in ipairs(slotBags) do
            local widget = g_ui.createWidget("QuicklootBagLabel", quickLootController.ui.list)
            local id = slot.type and slot.type or 0

            widget:setId(id)
            widget:setBackgroundColor(slot.color)
            widget.label:setText(slot.name)

            for _, container in pairs(lootContainers) do
                if container[1] == id then
                    local lootContainerId = container[3]
                    local obtainerContainerId = container[2]

                    widget.item:setItemId(lootContainerId)
                    widget.item2:setItemId(obtainerContainerId)
                    break
                end
            end
        end
        quickLootController.ui.list:getLayout():enableUpdates()
        quickLootController.ui.list:getLayout():update()
        QuickLoot.updatePlayerBackpackIndicator()
        QuickLoot.updateAllContainerIndicators()
    end

    function QuickLoot.loadFilterItems()
        quickLootController.ui.ignoreList:destroyChildren()

        local color = "#484848"

        for _, itemId in ipairs(QuickLoot.data.loots[QuickLoot.data.filter]) do
            local internalData = g_things.getThingType(itemId, ThingCategoryItem):getMarketData()
            local widget = g_ui.createWidget("QuicLootIgnoreItem", quickLootController.ui.ignoreList)

            widget:setId(itemId)
            widget:setBackgroundColor(color)
            widget.label:setText(internalData.name)
            widget.item:setItemId(itemId)

            color = color == "#484848" and "#414141" or "#484848"
        end
    end

    function QuickLoot.search(text)
        return
    end

    function QuickLoot.clearSearch()
        local search = quickLootController.ui.search
        search:clearText()
    end

    function QuickLoot.fallback(widget, isChecked)
        g_game.openContainerQuickLoot(3, nil, {}, nil, nil, isChecked)
    end

    function QuickLoot:chooseItem()
        if g_ui.isMouseGrabbed() then
            return
        end

        QuickLoot.mouseGrabberWidget:grabMouse()
        g_mouse.pushCursor("target")

        QuickLoot.lastSelectBag = self:getParent()
        QuickLoot.actionsId = self.Select

        quickLootController.ui:hide()
    end

    function QuickLoot.confirmError()
        QuickLoot.ErrorWindow:destroy()
        quickLootController.ui:show()
    end

    function QuickLoot:onChooseItem(mousePosition, mouseButton)
        local item
        local selectedWidgetPosition

        if mouseButton == MouseLeftButton then
            local clickedWidget = modules.game_interface.getRootPanel():recursiveGetChildByPos(mousePosition, false)

            if clickedWidget then
                if clickedWidget:getClassName() == "UIGameMap" then
                    local tile = clickedWidget:getTile(mousePosition)

                    if tile then
                        local thing = tile:getTopMoveThing()

                        if thing and thing:isContainer() then
                            item = thing
                        else
                            QuickLoot.ErrorWindow = displayGeneralBox(tr("Invalid Loot Container"), tr(
                                "You can only select containers you carry in your inventory."), {
                                {
                                    text = tr("Ok"),
                                    callback = QuickLoot.confirmError
                                },
                                anchor = AnchorHorizontalCenter
                            })
                        end
                    end
                elseif clickedWidget:getClassName() == "UIItem" and not clickedWidget:isVirtual() then
                    if clickedWidget:getItem() and clickedWidget:getItem():isContainer() then
                        item = clickedWidget:getItem()
                        selectedWidgetPosition = clickedWidget.position
                        g_game.openContainerQuickLoot(QuickLoot.actionsId, QuickLoot.lastSelectBag:getId(),
                            clickedWidget.position or item:getPosition(), item:getId(), item:getStackPos())
                    else
                        QuickLoot.ErrorWindow = displayGeneralBox(tr("Invalid Loot Container"), tr(
                            "You can only select containers you carry in your inventory."), {
                            {
                                text = tr("Ok"),
                                callback = QuickLoot.confirmError
                            },
                            anchor = AnchorHorizontalCenter
                        })
                    end
                end
            end
        end

        if item then
            local selectedRole = getQuickLootActionRole(QuickLoot.actionsId)
            local selectedSlotId = QuickLoot.lastSelectBag and QuickLoot.lastSelectBag:getId()
            local selectedItemWidget = (selectedRole == 'obtain' and QuickLoot.lastSelectBag.item2) or
                                           QuickLoot.lastSelectBag.item
            selectedItemWidget:setItem(item)
            if selectedSlotId and selectedRole and QuickLoot.setTrackedContainerRef(selectedSlotId, selectedRole, item,
                    selectedWidgetPosition) then
                QuickLoot.save()
                QuickLoot.updatePlayerBackpackIndicator()
                QuickLoot.updateAllContainerIndicators()
            end
            quickLootController.ui:show()
        end

        g_mouse.popCursor("target")
        self:ungrabMouse()

        return true
    end

    function QuickLoot:openContainer()
        for _, container in pairs(g_game.getContainers()) do
            if container:getContainerItem():getId() == self:getItemId() then
                return false
            end
        end
        g_game.openContainerQuickLoot(self.click, self:getParent():getId(), {}, nil, nil, nil)
        return true
    end

    function QuickLoot:clearItem()
        local role = getQuickLootActionRole(self.borrar)
        local slotId = self:getParent():getId()
        if self.borrar == 1 then
            self:getParent().item2:setItem(nil)
        else
            self:getParent().item:setItem(nil)
        end
        if role and QuickLoot.clearTrackedContainerRef(slotId, role) then
            QuickLoot.save()
            QuickLoot.updatePlayerBackpackIndicator()
            QuickLoot.updateAllContainerIndicators()
        end
        g_game.openContainerQuickLoot(self.borrar, self:getParent():getId(), {}, nil, nil, nil)
    end

    function QuickLoot:clearFilterItem()
        QuickLoot.removeLootList(self:getParent().item:getItemId())

        QuickLoot.loadFilterItems()
    end

    function QuickLoot.toggle()
        if not quickLootController.ui then
            return
        end

        if quickLootController.ui:isVisible() then
            return QuickLoot.hide()
        end
        QuickLoot.show()
        QuickLoot.loadFilterItems()
        if QuickLoot.data.filter == 2 and not quickLootController.ui.filters.accepted:isChecked() then
            quickLootController.ui.filters.accepted:onClick()
        end
    end

    function QuickLoot.show()
        if not quickLootController.ui then
            return
        end

        quickLootController.ui:show()
        quickLootController.ui:raise()
        quickLootController.ui:focus()

    end

    function QuickLoot.hide()
        if not quickLootController.ui then
            return
        end
        quickLootController.ui:hide()
    end

end
