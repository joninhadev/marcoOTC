if not PartyClass then
  PartyClass = {}
  PartyClass.__index = PartyClass
end

PartyClass.window = nil
PartyClass.filterPanel = nil
PartyClass.toggleFilterButton = nil
PartyClass.showFilters = true
PartyClass.name = ""
PartyClass.sortType = {
  [1] = "byAgeAscending",
  [2] = "byAgeAscending"
}

function PartyClass:configure()
  PartyClass.window = nil
  PartyClass.filterPanel = nil
  PartyClass.toggleFilterButton = nil
  PartyClass.showFilters = true
  PartyClass.name = ""
  PartyClass.sortType = {
    [1] = "byAgeAscending",
    [2] = "byAgeAscending"
  }
end

function PartyClass:setup(windowId, window)
  PartyClass.window = window
  PartyClass.filterPanel = window:recursiveGetChildById('filterPanel')
  PartyClass.toggleFilterButton = window:recursiveGetChildById('toggleFilterButton')

  local scrollbar = window:getChildById('miniwindowScrollBar')
  if scrollbar then
    scrollbar:mergeStyle({ ['$!on'] = {} })
  end

  local sortTypeBox = PartyClass.filterPanel and PartyClass.filterPanel.sortPanel and PartyClass.filterPanel.sortPanel.sortTypeBox or nil
  local sortOrderBox = PartyClass.filterPanel and PartyClass.filterPanel.sortPanel and PartyClass.filterPanel.sortPanel.sortOrderBox or nil

  if sortTypeBox then
    sortTypeBox:setVisible(false)
  end

  if sortOrderBox then
    sortOrderBox:setVisible(false)
  end

  PartyClass.window:setContentMinimumHeight(56)

  PartyClass.window.onMouseRelease = function(widget, mousePos, mouseButton)
    if mouseButton ~= MouseRightButton or g_mouse.isPressed(MouseLeftButton) then
      return
    end

    local child = widget:recursiveGetChildByPos(mousePos)
    if child and child:getClassName() == "UIRealCreatureButton" then
      return
    end

    PartyClass:onFilterPopup()
  end

  PartyClass.window:setup()
end

function PartyClass:getWindow()
  return PartyClass.window
end

function PartyClass:getToggleFilterButton()
  return PartyClass.toggleFilterButton
end

function PartyClass:getFilterPanel()
  return PartyClass.filterPanel
end

function PartyClass:onFilterPopup()
  local menu = g_ui.createWidget('PopupMenu')
  menu:setGameMenu(true)
  menu:addOption(tr('Edit Name'), function() self:displayEditName() end)
  menu:addSeparator()
  menu:addCheckBoxOption(tr('Sort Ascending by Display Time'),
    function() modules.game_party_list.setSortType('byAgeAscending') end, "", self.sortType[1] == 'byAgeAscending')
  menu:addCheckBoxOption(tr('Sort Descending by Display Time'),
    function() modules.game_party_list.setSortType('byAgeDescending') end, "", self.sortType[1] == 'byAgeDescending')
  menu:addCheckBoxOption(tr('Sort Ascending by Distance'),
    function() modules.game_party_list.setSortType('byDistanceAscending') end, "", self.sortType[1] == 'byDistanceAscending')
  menu:addCheckBoxOption(tr('Sort Descending by Distance'),
    function() modules.game_party_list.setSortType('byDistanceDescending') end, "", self.sortType[1] == 'byDistanceDescending')
  menu:addCheckBoxOption(tr('Sort Ascending by Hit Points'),
    function() modules.game_party_list.setSortType('byHitpointsAscending') end, "", self.sortType[1] == 'byHitpointsAscending')
  menu:addCheckBoxOption(tr('Sort Descending by Hit Points'),
    function() modules.game_party_list.setSortType('byHitpointsDescending') end, "", self.sortType[1] == 'byHitpointsDescending')
  menu:addCheckBoxOption(tr('Sort Ascending by Name'),
    function() modules.game_party_list.setSortType('byNameAscending') end, "", self.sortType[1] == 'byNameAscending')
  menu:addCheckBoxOption(tr('Sort Descending by Name'),
    function() modules.game_party_list.setSortType('byNameDescending') end, "", self.sortType[1] == 'byNameDescending')
  menu:display(g_window.getMousePosition())
end

function PartyClass:setName(newName)
  self.name = newName or ""
  local title = self.name ~= '' and self.name or tr('PartyList')
  local titleWidget = self.window and self.window:recursiveGetChildById('miniwindowTitle') or nil

  if titleWidget then
    titleWidget:setText(title)
  else
    self.window:setText(title)
  end
end

function PartyClass:displayEditName()
  if editNameBattleWindow then
    editNameBattleWindow:destroy()
    editNameBattleWindow = nil
  end

  editNameBattleWindow = g_ui.displayUI("newName")

  local function cancel()
    editNameBattleWindow:hide()
    editNameBattleWindow:destroy()
    editNameBattleWindow = nil
  end

  local function okCallback()
    local text = editNameBattleWindow.contentPanel.newName:getText()
    self:setName(text)
    cancel()
  end

  editNameBattleWindow.onEscape = cancel
  editNameBattleWindow.onEnter = okCallback
  editNameBattleWindow.contentPanel.newName:focus()
  editNameBattleWindow.contentPanel.newName:setText(self.name)
  editNameBattleWindow.contentPanel.cancel.onClick = cancel
  editNameBattleWindow.contentPanel.ok.onClick = okCallback
end

function PartyClass:registerInSideBars()
  local configs = {
    battleListFilters = {},
    battleListSortOrder = self.sortType,
    contentHeight = (self.window.minimizeButton:isOn() and 140 or self.window:getHeight()),
    contentMaximized = not self.window.minimizeButton:isOn(),
    isPartyView = true,
    isPrimary = false,
    name = self.name,
    showFilters = self.showFilters
  }

  local buttons = self.filterPanel and self.filterPanel:getChildById('buttons') or nil
  if buttons then
    for _, buttonId in ipairs({ 'showPlayers', 'showKnights', 'showPaladins', 'showDruids', 'showSorcerers', 'showMonks', 'showSummons' }) do
      local button = buttons:getChildById(buttonId)
      if button and not button:isChecked() then
        table.insert(configs.battleListFilters, buttonId:gsub('show', 'hide'))
      end
    end
  end

  modules.game_sidebars.registerPartyWindow(configs)
end

function PartyClass.setFilter(self, filter, value)
  modules.game_party_list.setFilter(filter, value)
end
