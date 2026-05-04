partyList = nil

local partyListButton = nil
local partyButtons = {}
local partyAges = {}
local partyRefreshEvent = nil
local nextPartyAge = 0
local partyEventsConnected = false
local scheduleRefresh = nil

local PARTY_FILTER_PANEL_HEIGHT = 50
local PARTY_MIN_HEIGHT_WITH_FILTER = 115
local PARTY_MIN_HEIGHT_NO_FILTER = 56

local PARTY_SORT_DEFAULT = 'byAgeAscending'

local function canRefreshPartyList()
  return partyList and not partyList:isDestroyed() and partyList:isVisible()
end

local function onLocalPlayerPositionChange()
  if scheduleRefresh then
    scheduleRefresh()
  end
end

local function onMapZoomChange()
  if scheduleRefresh then
    scheduleRefresh()
  end
end

local function onAttackCreatureChange()
  if scheduleRefresh then
    scheduleRefresh()
  end
end

local function onFollowCreatureChange()
  if scheduleRefresh then
    scheduleRefresh()
  end
end

local function onPartyButtonMouseRelease(self, mousePosition, mouseButton)
  if ((g_mouse.isPressed(MouseLeftButton) and mouseButton == MouseRightButton) or
      (g_mouse.isPressed(MouseRightButton) and mouseButton == MouseLeftButton)) then
    g_game.look(self.creature, true)
    return true
  elseif mouseButton == MouseLeftButton and g_keyboard.isShiftPressed() then
    g_game.look(self.creature, true)
    return true
  elseif mouseButton == MouseRightButton and not g_mouse.isPressed(MouseLeftButton) then
    modules.game_interface.createThingMenu(mousePosition, nil, nil, self.creature)
    return true
  elseif mouseButton == MouseLeftButton and not g_mouse.isPressed(MouseRightButton) then
    if self.isTarget then
      g_game.cancelAttack()
    else
      g_game.attack(self.creature)
    end
    return true
  end

  return false
end

local function getPartyPanel()
  return partyList and partyList:recursiveGetChildById('partyPanel') or nil
end

local function getFilterPanel(window)
  local targetWindow = window or partyList
  return targetWindow and targetWindow:recursiveGetChildById('filterPanel') or nil
end

local function getToggleFilterButton(window)
  local targetWindow = window or partyList
  return targetWindow and targetWindow:recursiveGetChildById('toggleFilterButton') or nil
end

local function getFilterBattleButton(window)
  local targetWindow = window or partyList
  return targetWindow and targetWindow:getChildById('filterBattleButton') or nil
end

local function getSeparator(window)
  local targetWindow = window or partyList
  return targetWindow and targetWindow:recursiveGetChildById('HorizontalSeparator') or nil
end

local function getContentsPanel(window)
  local targetWindow = window or partyList
  return targetWindow and targetWindow:recursiveGetChildById('contentsPanel') or nil
end

local function getScrollBar(window)
  local targetWindow = window or partyList
  return targetWindow and targetWindow:getChildById('miniwindowScrollBar') or nil
end

local function getFilterButton(id)
  local filterPanel = getFilterPanel()
  local buttons = filterPanel and filterPanel:getChildById('buttons') or nil
  return buttons and buttons:getChildById(id) or nil
end

local function getFilterValue(id, defaultValue)
  local button = getFilterButton(id)
  if button then
    return button:isChecked()
  end
  return defaultValue
end

local function isFilterHidden(id, defaultValue)
  return getFilterValue(id, defaultValue)
end

local function getSortType()
  return PartyClass.sortType[1] or PARTY_SORT_DEFAULT
end

local function isPartyShield(shield)
  return shield == ShieldWhiteYellow or shield == ShieldWhiteBlue or
         shield == ShieldYellow or shield == ShieldYellowSharedExp or
         shield == ShieldYellowNoSharedExpBlink or shield == ShieldYellowNoSharedExp or
         shield == ShieldBlue or shield == ShieldBlueSharedExp or
         shield == ShieldBlueNoSharedExpBlink or shield == ShieldBlueNoSharedExp
end

local function isCreaturePartyMember(creature)
  if not creature or not creature:isPlayer() then
    return false
  end
  return true
end

local function canBeSeen(creature)
  local mapPanel = modules.game_interface.getMapPanel and modules.game_interface.getMapPanel() or nil
  return creature and creature:canBeSeen() and creature:getPosition() and mapPanel and mapPanel:isInRange(creature:getPosition())
end

local function getDistanceBetween(p1, p2)
  if not p1 or not p2 then
    return 0
  end

  local xd = math.abs(p1.x - p2.x)
  local yd = math.abs(p1.y - p2.y)

  if xd > 0 then
    xd = xd - 1
  end

  if yd > 0 then
    yd = yd - 1
  end

  return xd + yd
end

local function isPartySummon(creature)
  if not creature or not creature:isMonster() then
    return false
  end

  local masterId = creature:getMasterId()
  if not masterId or masterId <= 0 then
    return false
  end

  local master = g_map.getCreatureById(masterId)
  return master and isCreaturePartyMember(master) or false
end

local function getCreatureVocationGroup(creature)
  if not creature or not creature.isPlayer or not creature:isPlayer() then
    return nil
  end

  local ok, vocation = pcall(function()
    return creature:getVocation()
  end)
  if not ok then
    vocation = nil
  end

  local vocationName = nil
  local okName, resolvedName = pcall(function()
    if creature.getVocationNameByClientId then
      return creature:getVocationNameByClientId()
    end
    return nil
  end)
  if okName and type(resolvedName) == 'string' then
    vocationName = resolvedName:lower()
  end

  if creature.isKnight and creature:isKnight() then
    return 'knight'
  elseif creature.isPaladin and creature:isPaladin() then
    return 'paladin'
  elseif creature.isDruid and creature:isDruid() then
    return 'druid'
  elseif creature.isSorcerer and creature:isSorcerer() then
    return 'sorcerer'
  elseif creature.isMonk and creature:isMonk() then
    return 'monk'
  end

  if vocation == VocationsClient.Knight or vocation == VocationsClient.EliteKnight or
     vocation == VocationsServer.Knight or vocation == VocationsServer.EliteKnight then
    return 'knight'
  elseif vocation == VocationsClient.Paladin or vocation == VocationsClient.RoyalPaladin or
         vocation == VocationsServer.Paladin or vocation == VocationsServer.RoyalPaladin then
    return 'paladin'
  elseif vocation == VocationsClient.Druid or vocation == VocationsClient.ElderDruid or
         vocation == VocationsServer.Druid or vocation == VocationsServer.ElderDruid then
    return 'druid'
  elseif vocation == VocationsClient.Sorcerer or vocation == VocationsClient.MasterSorcerer or
         vocation == VocationsServer.Sorcerer or vocation == VocationsServer.MasterSorcerer then
    return 'sorcerer'
  elseif vocation == VocationsClient.Monk or vocation == VocationsClient.ExaltedMonk or
         vocation == VocationsServer.Monk or vocation == VocationsServer.ExaltedMonk then
    return 'monk'
  end

  if vocationName then
    if vocationName:find('knight') then
      return 'knight'
    elseif vocationName:find('paladin') then
      return 'paladin'
    elseif vocationName:find('druid') then
      return 'druid'
    elseif vocationName:find('sorcerer') or vocationName:find('mage') then
      return 'sorcerer'
    elseif vocationName:find('monk') then
      return 'monk'
    end
  end

  return nil
end

local function passesVocationFilter(creature)
  if not creature:isPlayer() then
    return false
  end

  if isFilterHidden('showPlayers', false) then
    return false
  end

  local vocationGroup = getCreatureVocationGroup(creature)

  if vocationGroup == 'knight' then
    return not isFilterHidden('showKnights', false)
  elseif vocationGroup == 'paladin' then
    return not isFilterHidden('showPaladins', false)
  elseif vocationGroup == 'druid' then
    return not isFilterHidden('showDruids', false)
  elseif vocationGroup == 'sorcerer' then
    return not isFilterHidden('showSorcerers', false)
  elseif vocationGroup == 'monk' then
    return not isFilterHidden('showMonks', false)
  end

  return true
end

local function isPartyCreatureVisible(creature)
  if not creature or creature:isDead() then
    return false
  end

  if not creature:getPosition() then
    return false
  end

  if creature:isNpc() then
    return false
  end

  if creature:isMonster() then
    return not isFilterHidden('showSummons', true) and isPartySummon(creature)
  end

  if not creature:isPlayer() then
    return false
  end

  if not isCreaturePartyMember(creature) then
    return false
  end

  return passesVocationFilter(creature)
end

local function getPartyAge(creatureId)
  if not partyAges[creatureId] then
    nextPartyAge = nextPartyAge + 1
    partyAges[creatureId] = nextPartyAge
  end

  return partyAges[creatureId]
end

local function getSortValue(creature, sortType)
  local localPlayer = g_game.getLocalPlayer()

  if sortType == 'byDistanceAscending' or sortType == 'byDistanceDescending' then
    local localPosition = localPlayer and localPlayer:getPosition() or nil
    return getDistanceBetween(localPosition, creature:getPosition())
  elseif sortType == 'byHitpointsAscending' or sortType == 'byHitpointsDescending' then
    return creature:getHealthPercent() or 0
  elseif sortType == 'byNameAscending' or sortType == 'byNameDescending' then
    return creature:getName():lower()
  end

  return getPartyAge(creature:getId())
end

local function compareCreatures(a, b)
  local sortType = getSortType()
  local aValue = getSortValue(a, sortType)
  local bValue = getSortValue(b, sortType)
  local ascending = not sortType:find('Descending')

  if aValue == bValue then
    return a:getName():lower() < b:getName():lower()
  end

  if ascending then
    return aValue < bValue
  end

  return aValue > bValue
end

local function getVisiblePartyCreatures()
  local localPlayer = g_game.getLocalPlayer()
  if not localPlayer then
    return {}
  end

  local spectators = {}
  local mapPanel = modules.game_interface.getMapPanel and modules.game_interface.getMapPanel() or nil
  if mapPanel and mapPanel.getSpectators then
    spectators = mapPanel:getSpectators() or {}
  end
  if #spectators == 0 then
    spectators = g_map.getSpectators(localPlayer:getPosition(), false, true) or {}
  end
  if #spectators == 0 then
    spectators = g_map.getSpectators(localPlayer:getPosition(), false) or {}
  end

  local creatures = {}
  for _, creature in ipairs(spectators) do
    if creature ~= localPlayer and isPartyCreatureVisible(creature) then
      table.insert(creatures, creature)
    end
  end

  table.sort(creatures, compareCreatures)
  return creatures
end

local function releasePartyButton(button)
  if not button then
    return
  end

  if BattleButtonPool and BattleButtonPool.release then
    BattleButtonPool:release(button)
    return
  end

  if button:getParent() then
    button:getParent():removeChild(button)
  end

  button:destroy()
end

local function clearPartyButtons()
  for _, button in pairs(partyButtons) do
    releasePartyButton(button)
  end

  partyButtons = {}
end

local function createPartyButton(creature)
  local panel = getPartyPanel()
  if not panel then
    return nil
  end

  local battleButton = nil
  if BattleButtonPool and BattleButtonPool.get then
    battleButton = BattleButtonPool:get()
  else
    battleButton = g_ui.createWidget('BattleButton', panel)
    battleButton:show()
    battleButton:setOn(true)
  end

  if battleButton:getParent() ~= panel then
    panel:addChild(battleButton)
  end

  if onBattleButtonHoverChange then
    battleButton.onHoverChange = onBattleButtonHoverChange
  end
  battleButton.onMouseRelease = onPartyButtonMouseRelease
  if battleButton.toggleManaBar then
    battleButton:toggleManaBar(true)
  end
  battleButton:setHeight(26)
  battleButton:setup(creature, true)
  battleButton.isTarget = creature == g_game.getAttackingCreature()
  battleButton.isFollowed = creature == g_game.getFollowingCreature()
  battleButton:setVisible(true)
  battleButton:update()

  return battleButton
end

local function refreshPartyListNow()
  if not partyList or not g_game.isOnline() then
    clearPartyButtons()
    return
  end

  local panel = getPartyPanel()
  if not panel then
    clearPartyButtons()
    return
  end

  clearPartyButtons()

  for _, creature in ipairs(getVisiblePartyCreatures()) do
    local button = createPartyButton(creature)
    if button then
      partyButtons[creature:getId()] = button
    end
  end

  local layout = panel:getLayout()
  if layout and layout.update then
    layout:update()
  end
end

scheduleRefresh = function(delay)
  if not canRefreshPartyList() then
    return
  end

  if partyRefreshEvent then
    removeEvent(partyRefreshEvent)
    partyRefreshEvent = nil
  end

  partyRefreshEvent = scheduleEvent(function()
    partyRefreshEvent = nil
    if canRefreshPartyList() then
      refreshPartyListNow()
    end
  end, delay or 30)
end

local function onTrackedCreatureChange(creature)
  if not canRefreshPartyList() then
    return
  end

  if not creature then
    scheduleRefresh()
    return
  end

  local isLocalPlayer = creature.isLocalPlayer and creature:isLocalPlayer() or false
  local shield = creature.getShield and creature:getShield() or nil

  if isLocalPlayer or (shield and isPartyShield(shield)) or isPartySummon(creature) then
    scheduleRefresh()
  end
end

local function connectPartyEvents()
  if partyEventsConnected then
    return
  end

  connect(LocalPlayer, {
    onPositionChange = onLocalPlayerPositionChange
  })

  connect(Creature, {
    onAppear = onTrackedCreatureChange,
    onDisappear = onTrackedCreatureChange,
    onPositionChange = onTrackedCreatureChange,
    onOutfitChange = onTrackedCreatureChange,
    onHealthPercentChange = onTrackedCreatureChange,
    onShieldChange = onTrackedCreatureChange
  })

  connect(UIMap, {
    onZoomChange = onMapZoomChange
  })

  partyEventsConnected = true
end

local function disconnectPartyEvents()
  if not partyEventsConnected then
    return
  end

  disconnect(LocalPlayer, {
    onPositionChange = onLocalPlayerPositionChange
  })

  disconnect(Creature, {
    onAppear = onTrackedCreatureChange,
    onDisappear = onTrackedCreatureChange,
    onPositionChange = onTrackedCreatureChange,
    onOutfitChange = onTrackedCreatureChange,
    onHealthPercentChange = onTrackedCreatureChange,
    onShieldChange = onTrackedCreatureChange
  })

  disconnect(UIMap, {
    onZoomChange = onMapZoomChange
  })

  partyEventsConnected = false
end

function init()
  if partyList and not partyList:isDestroyed() then
    return
  end

  g_ui.importStyle('/game_battle/battlebutton')
  g_ui.importStyle('partyList')

  partyListButton = modules.game_mainpanel.addToggleButton('partyListButton', tr('Party List'), '/images/options/button_partylist', toggle, false, 99999)
  if partyListButton then
    partyListButton:setOn(false)
    partyListButton:show()
  end

  local rightPanel = modules.game_interface.getRightPanel and modules.game_interface.getRightPanel() or nil
  if not rightPanel then
    return
  end

  partyList = g_ui.createWidget('PartyListWindow', rightPanel)
  partyList:setId('PartyWindow')
  partyList:hide()

  PartyClass:configure()
  PartyClass:setup(1, partyList)

  partyList.onOpen = function()
    if partyListButton then
      partyListButton:setOn(true)
    end
    connectPartyEvents()
    scheduleRefresh(10)
  end

  partyList.onClose = function()
    if partyListButton then
      partyListButton:setOn(false)
    end
    disconnectPartyEvents()
  end

  connect(g_game, {
    onGameStart = online,
    onGameEnd = offline,
    onAttackingCreatureChange = onAttackCreatureChange,
    onFollowingCreatureChange = onFollowCreatureChange,
    onUpdateMana = onUpdateMana
  })
end

function terminate()
  if partyRefreshEvent then
    removeEvent(partyRefreshEvent)
    partyRefreshEvent = nil
  end

  disconnectPartyEvents()
  clearPartyButtons()

  disconnect(g_game, {
    onGameStart = online,
    onGameEnd = offline,
    onAttackingCreatureChange = onAttackCreatureChange,
    onFollowingCreatureChange = onFollowCreatureChange,
    onUpdateMana = onUpdateMana
  })

  if partyListButton then
    partyListButton:destroy()
    partyListButton = nil
  end

  if partyList then
    partyList:destroy()
    partyList = nil
  end
end

function online()
  if not partyList then
    return
  end

  connectPartyEvents()
  scheduleRefresh(50)
end

function offline()
  disconnectPartyEvents()
  clearPartyButtons()
end

function toggle()
  if not partyList then
    return
  end

  if partyList:isVisible() then
    partyList:close()
    return
  end

  local panel = modules.game_interface.findContentPanelAvailable(partyList, partyList:getMinimumHeight())
  if panel and partyList:getParent() ~= panel then
    panel:addChild(partyList)
  end

  if not partyList:getParent() then
    return
  end

  partyList:open()
  scheduleRefresh(10)
end

function hide()
  if partyList then
    partyList:close()
  end
end

function show()
  if not partyList then
    return
  end

  if not partyList:isVisible() then
    toggle()
  else
    scheduleRefresh(10)
  end
end

function filterPopUp()
  PartyClass:onFilterPopup()
end

function setHidingFilters(state)
  g_settings.mergeNode('PartyList', { ['hidingFilters'] = state })
end

function hideFilterPanel(window)
  local targetWindow = window or partyList
  local filterPanel = getFilterPanel(targetWindow)
  if not filterPanel then
    return
  end

  PartyClass.showFilters = false
  filterPanel.originalHeight = filterPanel.originalHeight or PARTY_FILTER_PANEL_HEIGHT
  filterPanel:setHeight(0)
  filterPanel:setVisible(false)
  setHidingFilters(true)

  local toggleFilterButton = getToggleFilterButton(targetWindow)
  if toggleFilterButton then
    toggleFilterButton:getParent():setMarginTop(0)
    toggleFilterButton:setOn(false)
  end

  local filterBattleButton = getFilterBattleButton(targetWindow)
  if filterBattleButton then
    filterBattleButton:setOn(false)
  end

  local separator = getSeparator(targetWindow)
  if separator then
    separator:setVisible(false)
  end

  local contentsPanel = getContentsPanel(targetWindow)
  if contentsPanel then
    contentsPanel:setMarginTop(-23)
  end

  local scrollBar = getScrollBar(targetWindow)
  if scrollBar then
    scrollBar:setMarginTop(16)
  end

  targetWindow:setContentMinimumHeight(PARTY_MIN_HEIGHT_NO_FILTER)
end

function showFilterPanel(window)
  local targetWindow = window or partyList
  local filterPanel = getFilterPanel(targetWindow)
  if not filterPanel then
    return
  end

  PartyClass.showFilters = true
  filterPanel:setHeight(filterPanel.originalHeight or PARTY_FILTER_PANEL_HEIGHT)
  filterPanel:setVisible(true)
  setHidingFilters(false)

  local toggleFilterButton = getToggleFilterButton(targetWindow)
  if toggleFilterButton then
    toggleFilterButton:getParent():setMarginTop(4)
    toggleFilterButton:setOn(true)
  end

  local filterBattleButton = getFilterBattleButton(targetWindow)
  if filterBattleButton then
    filterBattleButton:setOn(true)
  end

  local separator = getSeparator(targetWindow)
  if separator then
    separator:setVisible(true)
  end

  local contentsPanel = getContentsPanel(targetWindow)
  if contentsPanel then
    contentsPanel:setMarginTop(0)
  end

  local scrollBar = getScrollBar(targetWindow)
  if scrollBar then
    scrollBar:setMarginTop(82)
  end

  if targetWindow:getHeight() < PARTY_MIN_HEIGHT_WITH_FILTER then
    targetWindow:setHeight(PARTY_MIN_HEIGHT_WITH_FILTER)
  end

  targetWindow:setContentMinimumHeight(PARTY_MIN_HEIGHT_WITH_FILTER)
end

function toggleFilterPanel(self)
  local targetWindow = self or partyList
  local filterPanel = getFilterPanel(targetWindow)
  if not filterPanel then
    return
  end

  if filterPanel:isVisible() then
    hideFilterPanel(targetWindow)
  else
    showFilterPanel(targetWindow)
  end
end

function setFilter(filter, value)
  PartyClass.showFilters = true
  scheduleRefresh(10)
end

function setSortType(state)
  PartyClass.sortType[1] = state or PARTY_SORT_DEFAULT
  scheduleRefresh(10)
end

function onPlayerLoad(config)
  if not config or table.empty(config) then
    showFilterPanel(partyList)
    scheduleRefresh(10)
    return
  end

  PartyClass:setName(config.name)
  PartyClass.sortType[1] = config.battleListSortOrder and config.battleListSortOrder[1] or PARTY_SORT_DEFAULT

  for _, value in pairs(config.battleListFilters or {}) do
    local invertedValue = value:gsub('hide', 'show')
    local button = getFilterButton(invertedValue)
    if button then
      button:setChecked(true)
    end
  end

  if config.contentMaximized then
    partyList:maximize()
  else
    partyList:minimize()
  end

  if config.showFilters == false then
    hideFilterPanel(partyList)
  else
    showFilterPanel(partyList)
  end

  scheduleRefresh(10)
end

function setupPartyPanel(showFilters)
  if showFilters == false then
    hideFilterPanel(partyList)
  else
    showFilterPanel(partyList)
  end
end

function move(panel, height, minimized)
  if not partyList then
    return nil
  end

  partyList:setParent(panel)
  partyList:open()
  partyList:maximize()
  partyList:setHeight(height)
  scheduleRefresh(10)

  return partyList
end

function getUpcomingPartyMembers()
  local members = {}
  for _, creature in ipairs(getVisiblePartyCreatures()) do
    if creature:isPlayer() then
      table.insert(members, creature)
    end
  end
  return members
end

function onUpdateMana(creatureId, manaPercent)
  local battleButton = partyButtons[creatureId]
  if not battleButton or not battleButton.creature then
    return
  end

  if battleButton.creature.setManaPercent then
    battleButton.creature:setManaPercent(manaPercent)
  end

  if battleButton.update then
    battleButton:update()
  end
end
