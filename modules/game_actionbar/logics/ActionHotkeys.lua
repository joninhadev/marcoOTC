local function getUsedHotkeyButton(key)
    for _, actionbar in pairs(activeActionBars) do
        for _, button in pairs(actionbar.tabBar:getChildren()) do
            local hotkey = button.cache.hotkey
            if hotkey and hotkey:lower() == key:lower() then
                return button
            end
        end
    end
    return nil
end

local function isHotkeyUsedInternal(key, chatType, checkSecondary, ignoredAction)
    if not key or not ApiJson.hasCurrentHotkeySet() then
        return false
    end

    for _, data in ipairs(ApiJson.getHotkeyEntries(chatType)) do
        if data["actionsetting"] and data["keysequence"] then
            local actionName = data["actionsetting"]["action"]
            if ignoredAction and actionName == ignoredAction then
                goto continue
            end

            local keyMatch = data["keysequence"]:lower() == key:lower()
            if checkSecondary then
                if data["secondary"] and keyMatch then
                    return true
                end
            elseif not data["secondary"] and keyMatch then
                return true
            end
        end
        ::continue::
    end
    return false
end

local function isHotkeyUsed(key, secondary, ignoredAction)
    if not secondary then
        secondary = false
    end

    local chatMode = modules.game_console.isChatEnabled() and 'chatOn' or 'chatOff'
    return isHotkeyUsedInternal(key, chatMode, secondary, ignoredAction)
end

local isHotkeyUsedByGameHotkeys
local isHotkeyUsedByKeybinds
local actionBarHotkeyWindow = nil

local function manageKeyPress(window, keyCode, keyboardModifiers, keyText, captureSource)
    if not window or not window.display or not window.warning or not window.buttonOk then
        return false
    end

    if captureSource == 'poll' then
        return false
    end

    local keyCombo = determineKeyComboDesc(keyCode, keyboardModifiers, keyText)

    if not keyCombo or keyCombo == '' then
        return false
    end

    window.lastDirectCaptureAt = g_clock.millis()
    window.lastDirectCombo = keyCombo

    local resetCombo = {"Shift", "Ctrl", "Alt"}
    if table.contains(resetCombo, keyCombo) then
        window.display:setText('')
        window.display.combo = ''
        if window.display.updateLayout then
            window.display:updateLayout()
        end
        if window.updateLayout then
            window:updateLayout()
        end
        window.warning:setVisible(false)
        window.buttonOk:setEnabled(true)
        return true
    end

    local shortCut = (keyCombo == "HalfQuote" and "'" or keyCombo)
    window.display:setText(shortCut)
    window.display.combo = keyCombo
    if window.display.updateLayout then
        window.display:updateLayout()
    end
    if window.updateLayout then
        window:updateLayout()
    end
    window.warning:setVisible(false)
    window.buttonOk:setEnabled(true)
    if isHotkeyUsed(keyCombo, false, window.ignoredAction) then
        window.warning:setVisible(true)
        window.warning:setText("This hotkey is already in use and will be overwritten.")
    end

    if isHotkeyUsedByGameHotkeys(keyCombo) then
        window.warning:setVisible(true)
        window.warning:setText("This hotkey is already in use in Hotkeys Manager and will be overwritten.")
    end

    if isHotkeyUsedByKeybinds(keyCombo) then
        window.warning:setVisible(true)
        window.warning:setText("This hotkey is already in use in Keybinds and will be overwritten.")
        window.buttonOk:disable()
        return true
    end

    if table.contains(blockedKeys, keyCombo) then
        window.warning:setVisible(true)
        window.warning:setText("This hotkey is already in use and cannot be overwritten.")
        window.buttonOk:setEnabled(false)
    end
    return true
end

-- check game_hotkeys
isHotkeyUsedByGameHotkeys = function(keyCombo)
    if not keyCombo or keyCombo == "" then
        return false
    end

    if modules.game_hotkeys and modules.game_hotkeys.isHotkeyUsedByManager then
        return modules.game_hotkeys.isHotkeyUsedByManager(keyCombo)
    end

    return false
end

local function removeHotkeyFromGameHotkeys(keyCombo)
    if not keyCombo or keyCombo == "" then
        return false
    end

    if modules.game_hotkeys and modules.game_hotkeys.removeHotkeyByCombo then
        return modules.game_hotkeys.removeHotkeyByCombo(keyCombo)
    end

    return false
end

-- check keybind
isHotkeyUsedByKeybinds = function(keyCombo)
    if not keyCombo or keyCombo == "" then
        return false
    end

    if Keybind and Keybind.isKeyComboUsed then
        if Keybind.isKeyComboUsed(keyCombo, nil, nil, CHAT_MODE.ON) then
            return true
        end
        if Keybind.isKeyComboUsed(keyCombo, nil, nil, CHAT_MODE.OFF) then
            return true
        end
    end

    return false
end

function removeHotkeyFromActionBar(keyCombo)
    if not keyCombo or keyCombo == "" then
        return false
    end
    local button = getUsedHotkeyButton(keyCombo)
    if button then
        ApiJson.removeHotkey(button:getId())
        unbindHotkey(keyCombo)
        updateButton(button)
        return true
    end
    return false
end
-- /*=============================================
-- =            Windows hotkeys html             =
-- =============================================*/
function assignHotkey(button)
    if ActionBarController.ui then
        ActionBarController:unloadHtml()
    end

    if actionBarHotkeyWindow and not actionBarHotkeyWindow:isDestroyed() then
        actionBarHotkeyWindow:destroy()
        actionBarHotkeyWindow = nil
    end
    local actionbar = button:getParent():getParent()
    if actionbar.locked then
        alert('Action bar is locked')
        return
    end

    local ui = g_ui.createWidget('ActionBarHotkeyAssignWindow', rootWidget)
    ui:show()
    ui:raise()
    ui:focus()
    ui:grabKeyboard()
    actionBarHotkeyWindow = ui

    local assignWindow = ui
    assignWindow.hotkeyBlock = modules.game_hotkeys.createHotkeyBlock("actionbar_assign_hotkey")
    assignWindow.onDestroy = function()
        if assignWindow.hotkeyBlock then
            assignWindow.hotkeyBlock:release()
            assignWindow.hotkeyBlock = nil
        end
        assignWindow:ungrabKeyboard()
        if actionBarHotkeyWindow == assignWindow then
            actionBarHotkeyWindow = nil
        end
    end

    local barN = button:getParent():getParent().n
    local barDesc
    if barN < 4 then
        barDesc = "Bottom"
    elseif barN < 7 then
        barDesc = "Left"
    else
        barDesc = "Right"
    end

    barDesc = barDesc .. " Action Bar: Action Button " .. button:getId()
    ui:setTitle('Edit Hotkey for "' .. barDesc .. '"')

    local chatMode = ui:getChildById('chatMode')
    local display = ui:getChildById('display')
    local desc = ui:getChildById('desc')
    local warning = ui:getChildById('warning')
    local buttonOk = ui:getChildById('buttonOk')
    local buttonClear = ui:getChildById('buttonClear')
    local buttonClose = ui:getChildById('buttonCancel')
    ui.display = display
    ui.warning = warning
    ui.buttonOk = buttonOk
    ui.ignoredAction = "TriggerActionButton_" .. button:getId()

    desc:setText('Click "Ok" to assign the hotkey. Click "Clear" to remove the hotkey from "' .. barDesc .. '".')
    warning:setVisible(false)

    local currentHotkey = button.cache.hotkey or ""
    if currentHotkey ~= "" then
        display:setText(currentHotkey)
    else
        display:setText("")
    end
    display.combo = currentHotkey

    local chatOn = modules.game_console.isChatEnabled()
    if chatOn then
        chatMode:setText('Mode: "Chat On"')
    else
        chatMode:setText('Mode: "Chat Off"')
    end

    ui:grabKeyboard()
    ui.onKeyDown = function(window, keyCode, keyboardModifiers, keyText)
        return manageKeyPress(window, keyCode, keyboardModifiers, keyText, 'direct')
    end
    ui.onKeyPress = function(window, keyCode, keyboardModifiers, autoRepeatTicks)
        return manageKeyPress(window, keyCode, keyboardModifiers, nil, 'direct')
    end
    ui.onKeyText = function(window, keyText)
        return manageKeyPress(window, KeyUnknown, g_keyboard.getModifiers(), keyText, 'direct')
    end

    local okFunc = function()
        local lastHotkey = button.cache.hotkey or ""
        local hotkey = display.combo or ""

        if hotkey == "" then
            if lastHotkey ~= "" then
                ApiJson.removeHotkey(button:getId())
                unbindHotkey(lastHotkey)
                updateButton(button)
            end

            assignWindow:destroy()
            return true
        end

        ApiJson.clearHotkey(hotkey)
       if isHotkeyUsedByGameHotkeys(hotkey) then
            removeHotkeyFromGameHotkeys(hotkey)
        end
        local usedButton = getUsedHotkeyButton(hotkey)
        if usedButton then
            ApiJson.removeHotkey(usedButton:getId())
            unbindHotkey(hotkey)
            updateButton(usedButton)
        else
            unbindHotkey(hotkey)
        end

        if lastHotkey ~= "" and lastHotkey ~= hotkey then
            ApiJson.removeHotkey(button:getId())
            unbindHotkey(lastHotkey)
        end

        ApiJson.updateActionBarHotkey("TriggerActionButton_" .. button:getId(), hotkey)
        updateButton(button)

        assignWindow:destroy()
    end

    local clearFunc = function()
        local assignedHotkey = button.cache.hotkey or ""
        ApiJson.removeHotkey(button:getId())
        if assignedHotkey ~= '' then
            unbindHotkey(assignedHotkey)
        end

        updateButton(button)
        display:setText('')
        display.combo = ''
        assignWindow:destroy()
    end

    local closeFunc = function()
        assignWindow:destroy()
    end

    buttonOk.onClick = okFunc
    buttonClear.onClick = clearFunc
    buttonClose.onClick = closeFunc

    ui.onEnter = okFunc
    ui.onEscape = closeFunc
end

function unbindHotkey(hotkey)
    if not gameRootPanel or not hotkey or hotkey == '' then
        return
    end

    g_keyboard.unbindKeyPress(hotkey, nil, gameRootPanel)
    g_keyboard.unbindKeyDown(hotkey, nil, gameRootPanel)
    g_keyboard.unbindKeyUp(hotkey, nil, gameRootPanel)
end
