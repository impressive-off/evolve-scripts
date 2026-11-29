script_author("Impressive")
script_name('Evolve Pay Helper')
require("moonloader")
local SE = require("samp.events")
local inicfg = require("inicfg")
local imgui = require("imgui")
local mimgui = require("mimgui")
local encoding = require("encoding")
local bit = require("bit")

encoding.default = "CP1251"
local u8 = encoding.UTF8

local function sampAddChatMessage(text, color)
    local hex = text:match("^{(%x%x%x%x%x%x)}")
    if hex then color = 0xFF000000 + tonumber(hex, 16) end
    _G.sampAddChatMessage(text, color or -1)
end

local directIni = "Evolve-PayHelper.ini"

local colorDefaults = {
    skyblue = {135, 207, 250},
    gold    = {255, 214, 0},
    green   = {50, 205, 50},
    silver  = {191, 191, 191},
    bronze  = {204, 128, 51}
}
local colorKeys = {"skyblue", "gold", "green", "silver", "bronze"}
local colorOrder = {
    {key = "skyblue", label = u8"Sky Blue — от 10.000.000$"},
    {key = "gold",    label = u8"Золотой — от 1.000.000$"},
    {key = "green",   label = u8"Зелёный — от 100.000$"},
    {key = "silver",  label = u8"Серебряный — от 50.000$"},
    {key = "bronze",  label = u8"Бронзовый — до 49.999$"}
}
local moneyColors = {}

local iniData = {
    main = {
        enabled = true,
        recolor_chat = true,
        recolor_dialog = true,
        enable_counter = true
    },
    vip_status = {},
    colors = {},
    commands = {}
}
for _, k in ipairs(colorKeys) do
    local d = colorDefaults[k]
    iniData.colors[k .. "_r"] = d[1]
    iniData.colors[k .. "_g"] = d[2]
    iniData.colors[k .. "_b"] = d[3]
end

local function toBool(val, default)
    if val == nil then return default end
    if type(val) == "boolean" then return val end
    if type(val) == "string" then 
        local s = val:lower()
        if s == "true" or s == "1" then return true end
        if s == "false" or s == "0" then return false end
    end
    if type(val) == "number" then return val ~= 0 end
    return default
end

local ini = inicfg.load(iniData, directIni)
if not ini then 
    inicfg.save(iniData, directIni) 
    ini = iniData 
else
    if not ini.main then ini.main = {} end
    ini.main.enabled = toBool(ini.main.enabled, iniData.main.enabled)
    ini.main.recolor_chat = toBool(ini.main.recolor_chat, iniData.main.recolor_chat)
    ini.main.recolor_dialog = toBool(ini.main.recolor_dialog, iniData.main.recolor_dialog)
    ini.main.enable_counter = toBool(ini.main.enable_counter, iniData.main.enable_counter)

    if not ini.vip_status then ini.vip_status = {} end
    inicfg.save(ini, directIni)
end

if not ini.colors then ini.colors = {} end
if not ini.commands then ini.commands = {} end

local function clamp255(v, def)
    v = tonumber(v)
    if not v then return def end
    return math.max(0, math.min(255, math.floor(v)))
end

for _, k in ipairs(colorKeys) do
    local d = colorDefaults[k]
    local r = clamp255(ini.colors[k .. "_r"], d[1])
    local g = clamp255(ini.colors[k .. "_g"], d[2])
    local b = clamp255(ini.colors[k .. "_b"], d[3])
    ini.colors[k .. "_r"], ini.colors[k .. "_g"], ini.colors[k .. "_b"] = r, g, b
    moneyColors[k] = {r / 255, g / 255, b / 255}
end
inicfg.save(ini, directIni)

local main_window_state = imgui.ImBool(false)
local imgui_enabled = imgui.ImBool(ini.main.enabled)
local imgui_recolor_chat = imgui.ImBool(ini.main.recolor_chat)
local imgui_recolor_dialog = imgui.ImBool(ini.main.recolor_dialog)
local imgui_enable_counter = imgui.ImBool(ini.main.enable_counter)
local vip_checked = imgui.ImBool(false)
local last_nick = "None"

local CURSOR = { on = false, fg = true, refresh = false, t = 0 }

local color_edit = {}
local colors_dirty = false

for _, k in ipairs(colorKeys) do
    local c = moneyColors[k]
    color_edit[k] = imgui.ImFloat3(c[1], c[2], c[3])
end

local function saveColors()
    for _, k in ipairs(colorKeys) do
        local c = moneyColors[k]
        ini.colors[k .. "_r"] = math.floor(c[1] * 255 + 0.5)
        ini.colors[k .. "_g"] = math.floor(c[2] * 255 + 0.5)
        ini.colors[k .. "_b"] = math.floor(c[3] * 255 + 0.5)
    end
    inicfg.save(ini, directIni)
end

local function resetColors()
    for _, k in ipairs(colorKeys) do
        local d = colorDefaults[k]
        local r, g, b = d[1] / 255, d[2] / 255, d[3] / 255
        moneyColors[k] = {r, g, b}
        color_edit[k] = imgui.ImFloat3(r, g, b)
    end
    saveColors()
end

local withdraw = { summ = 0, process = false }
local deposit = { summ = 0, process = false }
local transfer = { summ = 0, nick = '', process = false, isBank = false }

local fpay_state = { running = false, id = -1, total = 0, sent = 0, fails = 0, token = 0 }
local fpay_confirm = { id = -1, amount = 0, timestamp = 0 }
local FPAY_DELAY_MIN = 850
local FPAY_DELAY_MAX = 1500
local FPAY_DELAY_STEP = 100
local FPAY_ACK_TIMEOUT = 1200
local FPAY_MAX_FAILS = 6
local fpay_delay = FPAY_DELAY_MIN
local player_limits = {}

local show_overlay = false
local is_auto_paying = false 
local current_dialog_type = 0
local last_clicked_type = 0    
local max_amount = 0          
local step_limit = 5000
local OFFSET_Y = 135

local stats = {
    received_pay = {},
    sent_pay     = {},
    received_bank = {}
}

local allowedChatPatterns = {
    "%[Выписка%]: Новый баланс: ",
    "%[Выписка%]: Зачислено: ",
    "Ваш домашний счет: ",
    "Снято со счёта: ",
    "Новый баланс: ",
    "Положили на счёт: ",
    "Переведено на счёт .-: ",
    "Остаток на руках: ",
    "Вы получили %$",
    "Вы передали .- %$",
    "%S+ перевёл Вам %$",
    "Положили на домашний счёт: ",
    "Новый баланс на домашнем счёте: ",
    "Новый баланс на счёте: ",
    "Новый баланс на руках: "
}

local function getLocalPlayerName()
    if not isSampAvailable() then return "None" end
    local result, id = sampGetPlayerIdByCharHandle(PLAYER_PED)
    if result and id and id ~= -1 then
        local name = sampGetPlayerNickname(id)
        if name and name ~= "" then return name end
    end
    return "None"
end

local function parseMoney(str)
    if not str or str == "" then return 0 end
    local cleaned = str:gsub("[%D]", "")
    return tonumber(cleaned) or 0
end

local function formatMoney(amount)
    if not amount then return "0" end
    local formatted = tostring(math.floor(amount))
    while true do  
        local newFormatted, k = string.gsub(formatted, "(%d+)(%d%d%d)", "%1.%2")
        if k == 0 then break end
        formatted = newFormatted
    end
    return formatted
end

local function getAmountColor(amount)
    local c
    amount = tonumber(amount) or 0
    if amount >= 10000000 then c = moneyColors.skyblue
    elseif amount >= 1000000 then c = moneyColors.gold
    elseif amount >= 100000 then c = moneyColors.green
    elseif amount >= 50000 then c = moneyColors.silver
    else c = moneyColors.bronze
    end
    
    local r = tonumber(c[1] or c['1']) or 1.0
    local g = tonumber(c[2] or c['2']) or 1.0
    local b = tonumber(c[3] or c['3']) or 1.0
    
    return string.format("{%02X%02X%02X}", math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
end

local function getTargetId(input)
    if not input or input == "" then return nil end
    local id = tonumber(input)
    if id and id >= 0 and id <= 1000 and sampIsPlayerConnected(id) then return id end
    local name = input:lower()
    for i = 0, 1000 do
        if sampIsPlayerConnected(i) then
            local pName = sampGetPlayerNickname(i):lower()
            if pName:find(name, 1, true) then return i end
        end
    end
    return nil
end

local commandDefs = {
    {id = "payhelper", default = "payhelper",     desc = u8"Открыть меню скрипта"},
    {id = "pay",       default = "pay",           desc = u8"Передать деньги по ID или нику"},
    {id = "bwd",       default = "bwd",           desc = u8"Снятие наличных в Банкомате"},
    {id = "bwd_ru",    default = "снять",         desc = u8"Снятие наличных (рус.)"},
    {id = "bpt",       default = "bpt",           desc = u8"Положить деньги на счёт"},
    {id = "bpt_ru",    default = "положить",      desc = u8"Положить деньги на счёт (рус.)"},
    {id = "per",       default = "per",           desc = u8"Быстрый перевод из рук"},
    {id = "per_ru",    default = "перевести",     desc = u8"Быстрый перевод из рук (рус.)"},
    {id = "bper",      default = "bper",          desc = u8"Безналичный перевод в Банкомате"},
    {id = "bper_ru",   default = "перевестибанк", desc = u8"Безналичный перевод (рус.)"},
    {id = "fpay",      default = "fpay",          desc = u8"Быстрая передача больших сумм"},
    {id = "mcclear",   default = "mcclear",       desc = u8"Очистить счётчик за 25 сек."}
}

local cmdNames = {}
local cmdBuf = {}
local cmdErr = {}
local registeredNames = {}
local commandHandlers = {}

local function cleanCmdName(s)
    s = tostring(s or "")
    s = s:gsub("[%s/]", "")
    return s
end

commandHandlers.payhelper = function()
    main_window_state.v = not main_window_state.v
end

commandHandlers.pay = function(param)
    param = param or ""
    if not ini.main.enabled then
        sampSendChat("/pay " .. param)
        return
    end
    local target, summRaw = param:match("^(%S+)%s+(.+)$")
    local id = getTargetId(target)
    if id and summRaw then
        local cleanSumm = parseMoney(summRaw)
        sampSendChat(string.format("/pay %d %d", id, cleanSumm))
    else
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Используйте: /pay [ID/Ник] [Сумма]", -1)
    end
end

commandHandlers.bwd      = function(a) withdraw_process(a or "") end
commandHandlers.bwd_ru   = commandHandlers.bwd
commandHandlers.bpt      = function(a) deposit_process(a or "") end
commandHandlers.bpt_ru   = commandHandlers.bpt
commandHandlers.per      = function(a) transfer_logic(a or "", false) end
commandHandlers.per_ru   = commandHandlers.per
commandHandlers.bper     = function(a) transfer_logic(a or "", true) end
commandHandlers.bper_ru  = commandHandlers.bper
commandHandlers.fpay     = function(a) fastPayFunc(a or "") end

commandHandlers.mcclear = function()
    for k, _ in pairs(stats) do stats[k] = {} end
    player_limits = {}
    sampAddChatMessage("{1ca9c9}[MoneyCounter] {ffffff}Счетчики сброшены.", -1)
end

for _, c in ipairs(commandDefs) do
    local name = cleanCmdName(ini.commands[c.id])
    if name == "" then name = c.default end
    cmdNames[c.id] = name
    ini.commands[c.id] = name
    cmdBuf[c.id] = imgui.ImBuffer(u8(name), 32)
    cmdErr[c.id] = false
end
inicfg.save(ini, directIni)

local function registerCommand(id)
    local old = registeredNames[id]
    if old then sampUnregisterChatCommand(old) end
    local name = cmdNames[id]
    sampRegisterChatCommand(name, commandHandlers[id])
    registeredNames[id] = name
end

local function applyCommandName(id, raw)
    local name = cleanCmdName(raw)
    if name == "" then return end
    for _, c in ipairs(commandDefs) do
        if c.id ~= id and cmdNames[c.id]:lower() == name:lower() then
            cmdErr[id] = true
            return
        end
    end
    cmdErr[id] = false
    cmdNames[id] = name
    ini.commands[id] = name
    registerCommand(id)
    inicfg.save(ini, directIni)
end

local function resetCommands()
    for _, c in ipairs(commandDefs) do
        cmdNames[c.id] = c.default
        ini.commands[c.id] = c.default
        cmdBuf[c.id] = imgui.ImBuffer(u8(c.default), 32)
        cmdErr[c.id] = false
    end
    for _, c in ipairs(commandDefs) do
        registerCommand(c.id)
    end
    inicfg.save(ini, directIni)
end

addEventHandler('onWindowMessage', function(msg, wparam, lparam)
    if msg == 0x0007 or msg == 0x0005 or msg == 0x0006 or msg == 0x001C then
        CURSOR.refresh = true
    end
    if main_window_state.v and (msg == 0x100 or msg == 0x101) and wparam == 0x1B then
        consumeWindowMessage(true, false)
        if msg == 0x101 then
            main_window_state.v = false
        end
    end
end)

local function ApplyCustomStyle()
    local style = imgui.GetStyle()
    style.WindowRounding = 6.0
    style.FrameRounding = 4.0
    style.ItemSpacing = imgui.ImVec2(8, 7)
    style.WindowPadding = imgui.ImVec2(12, 12)
    style.ChildWindowRounding = 5.0
    style.ScrollbarSize = 10.0
    
    style.Colors[imgui.Col.WindowBg] = imgui.ImVec4(0.07, 0.08, 0.08, 0.96)
    style.Colors[imgui.Col.TitleBg] = imgui.ImVec4(0.10, 0.12, 0.12, 1.00)
    style.Colors[imgui.Col.TitleBgActive] = imgui.ImVec4(0.12, 0.38, 0.19, 1.00)
    style.Colors[imgui.Col.CheckMark] = imgui.ImVec4(0.22, 0.82, 0.38, 1.00)
    style.Colors[imgui.Col.FrameBg] = imgui.ImVec4(0.12, 0.15, 0.14, 1.00)
    style.Colors[imgui.Col.FrameBgHovered] = imgui.ImVec4(0.16, 0.22, 0.19, 1.00)
    style.Colors[imgui.Col.FrameBgActive] = imgui.ImVec4(0.20, 0.29, 0.24, 1.00)
    style.Colors[imgui.Col.Button] = imgui.ImVec4(0.11, 0.14, 0.13, 1.00)
    style.Colors[imgui.Col.ButtonHovered] = imgui.ImVec4(0.16, 0.35, 0.22, 1.00)
    style.Colors[imgui.Col.ButtonActive] = imgui.ImVec4(0.14, 0.49, 0.25, 1.00)
    style.Colors[imgui.Col.ChildWindowBg] = imgui.ImVec4(0.09, 0.11, 0.10, 0.60)
    style.Colors[imgui.Col.Border] = imgui.ImVec4(0.16, 0.22, 0.19, 0.50)
end

mimgui.OnFrame(
    function()
        if not ini.main.enabled or not sampIsDialogActive() then 
            show_overlay = false
            return false 
        end
        return show_overlay
    end,
    function()
        local sw, sh = getScreenResolution()
        
        mimgui.SetNextWindowPos(mimgui.ImVec2(sw / 2, sh / 2 + OFFSET_Y), mimgui.Cond.Always, mimgui.ImVec2(0.5, 0.0))
        mimgui.SetNextWindowSize(mimgui.ImVec2(250, 0), mimgui.Cond.Always)
        
        mimgui.PushStyleColor(mimgui.Col.WindowBg, mimgui.ImVec4(0.11, 0.12, 0.15, 0.95))
        mimgui.PushStyleVarFloat(mimgui.StyleVar.WindowRounding, 6.0)
        mimgui.PushStyleVarFloat(mimgui.StyleVar.FrameRounding, 4.0)
        
        if mimgui.Begin("##AutoPayHelperHouse", nil, mimgui.WindowFlags.NoTitleBar + mimgui.WindowFlags.NoResize + mimgui.WindowFlags.AlwaysAutoResize + mimgui.WindowFlags.NoMove) then
            
            if is_auto_paying then
                mimgui.PushStyleColor(mimgui.Col.Button, mimgui.ImVec4(0.75, 0.15, 0.15, 1.00))
                mimgui.PushStyleColor(mimgui.Col.ButtonHovered, mimgui.ImVec4(0.85, 0.25, 0.25, 1.00))
                mimgui.PushStyleColor(mimgui.Col.ButtonActive, mimgui.ImVec4(0.60, 0.10, 0.10, 1.00))
                
                if mimgui.Button(u8"Остановить авто-оплату", mimgui.ImVec2(-1, 35)) then
                    is_auto_paying = false
                    sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Авто-оплата принудительно остановлена.", -1)
                end
                mimgui.PopStyleColor(3)
            else
                mimgui.PushStyleColor(mimgui.Col.Button, mimgui.ImVec4(0.20, 0.65, 0.20, 1.00)) 
                mimgui.PushStyleColor(mimgui.Col.ButtonHovered, mimgui.ImVec4(0.25, 0.75, 0.25, 1.00))
                mimgui.PushStyleColor(mimgui.Col.ButtonActive, mimgui.ImVec4(0.15, 0.55, 0.15, 1.00))
                
                if mimgui.Button(u8"Оплатить Дом", mimgui.ImVec2(-1, 35)) then
                    if max_amount > 0 then
                        is_auto_paying = true
                        last_clicked_type = current_dialog_type
                        
                        local pay_sum = math.min(step_limit, max_amount)
                        sampSetCurrentDialogEditboxText(tostring(pay_sum))
                        sampCloseCurrentDialogWithButton(1)
                        show_overlay = false
                    else
                        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Дом уже оплачен до максимума!", -1)
                    end
                end
                mimgui.PopStyleColor(3)
            end
            
            mimgui.End()
        end
        
        mimgui.PopStyleVar(2)
        mimgui.PopStyleColor()
    end
)

local function wantsTextInput()
    local ok, res = pcall(function() return imgui.GetIO().WantTextInput end)
    return ok and res == true
end

local function updateCursor()
    local freeLook = main_window_state.v and isKeyDown(0x20) and not wantsTextInput()

    local okFg, fg = pcall(isGameWindowForeground)
    if okFg then
        if fg and not CURSOR.fg then CURSOR.refresh = true end
        CURSOR.fg = fg
    end

    if not main_window_state.v then
        if CURSOR.on then
            CURSOR.on = false
            pcall(sampToggleCursor, false)
        end
        CURSOR.refresh = false
        return
    end

    if CURSOR.refresh then
        CURSOR.refresh = false
        if CURSOR.on then
            pcall(sampToggleCursor, false)
            CURSOR.on = false
        end
    end

    if CURSOR.on and os.clock() - CURSOR.t > 1 then
        CURSOR.t = os.clock()
        pcall(sampToggleCursor, true)
    end

    local wantCursor = not freeLook
    if wantCursor ~= CURSOR.on then
        CURSOR.on = wantCursor
        pcall(sampToggleCursor, wantCursor)
    end
end

function main()
    while not isSampAvailable() or not isSampLoaded() or not isSampfuncsLoaded() do wait(100) end

    for _, c in ipairs(commandDefs) do
        registerCommand(c.id)
    end

    local lastTimerCheck = 0
    while true do
        wait(0)
        updateCursor()
        imgui.Process = main_window_state.v
        
        local currentTime = os.time()
        if currentTime >= lastTimerCheck + 1 then
            lastTimerCheck = currentTime
            if ini.main.enabled then
                for category, players in pairs(stats) do
                    for pNick, data in pairs(players) do
                        if data.timer > 0 and currentTime >= data.timer then
                            players[pNick] = nil
                        end
                    end
                end
            end
        end
    end
end

function onScriptTerminate(scr, quitGame)
    if scr ~= thisScript() then return end
    if CURSOR.on then pcall(sampToggleCursor, false) end
end

function imgui.OnTotalDraw() end

function imgui.OnDrawFrame()
    if not main_window_state.v then return end
    ApplyCustomStyle()
    
    local current_nick = getLocalPlayerName()
    if current_nick ~= "None" and current_nick ~= last_nick then
        last_nick = current_nick
        if ini.vip_status[current_nick] == nil then
            ini.vip_status[current_nick] = false
            inicfg.save(ini, directIni)
        end
        vip_checked.v = ini.vip_status[current_nick]
    end

    local sw, sh = getScreenResolution()
    imgui.SetNextWindowPos(imgui.ImVec2(sw / 2, sh / 2), imgui.Cond.FirstUseEver, imgui.ImVec2(0.5, 0.5))

    local showColors = imgui_recolor_chat.v or imgui_recolor_dialog.v
    local panelH = showColors and 440 or 215

    if colors_dirty and not imgui.IsMouseDown(0) then
        saveColors()
        colors_dirty = false
    end

    imgui.SetNextWindowSize(imgui.ImVec2(980, panelH + 50), imgui.Cond.Always)
    imgui.Begin(u8"Evolve Pay Helper — Панель управления", main_window_state, imgui.WindowFlags.NoCollapse + imgui.WindowFlags.NoResize + imgui.WindowFlags.NoSavedSettings)
    
    imgui.BeginChild("LeftSettingsPanel", imgui.ImVec2(520, panelH), true)
        imgui.TextColored(imgui.ImVec4(0.22, 0.82, 0.38, 1.00), u8"ГЛОБАЛЬНЫЕ ПАРАМЕТРЫ:")
        imgui.Spacing()
        
        if imgui.Checkbox(u8" Включить работу скрипта", imgui_enabled) then
            ini.main.enabled = imgui_enabled.v
            inicfg.save(ini, directIni)
        end
        
        imgui.SameLine(300)
        if imgui.Checkbox(u8"VIP PLATINUM", vip_checked) then
            if current_nick ~= "None" then
                ini.vip_status[current_nick] = vip_checked.v
                inicfg.save(ini, directIni)
                if vip_checked.v then
                    sampAddChatMessage(string.format("{FFC800}[PayHelper] {ffffff}Режим {22D14C}VIP PLATINUM {ffffff}активирован для игрока {0099FF}%s{ffffff}.", current_nick), -1)
                else
                    sampAddChatMessage(string.format("{FFC800}[PayHelper] {ffffff}Режим {E64646}VIP PLATINUM {ffffff}деактивирован для игрока {0099FF}%s{ffffff}.", current_nick), -1)
                end
            end
        end
        if imgui.IsItemHovered() then
            imgui.BeginTooltip()
            imgui.TextColored(imgui.ImVec4(1.00, 0.84, 0.00, 1.00), u8"Скрипт автоматически бьет крупные суммы для игроков с VIP PLATINUM")
            imgui.Text(u8"Лимит на передачу до 100.000")
            imgui.Text(u8"Банкомат до 250.000 (Оплата дома до 15.000 за раз)")
            imgui.EndTooltip()
        end
        
        imgui.Spacing()
        imgui.Separator()
        imgui.Spacing()
        
        imgui.TextColored(imgui.ImVec4(0.22, 0.82, 0.38, 1.00), u8"КАСТОМИЗАЦИЯ И МОНИТОРИНГ:")
        imgui.Spacing()
        
        if imgui.Checkbox(u8" Перекрашивать суммы денег", imgui_recolor_chat) then
            ini.main.recolor_chat = imgui_recolor_chat.v
            inicfg.save(ini, directIni)
        end
        
        if imgui.Checkbox(u8" Перекрашивать суммы в диалогах", imgui_recolor_dialog) then
            ini.main.recolor_dialog = imgui_recolor_dialog.v
            inicfg.save(ini, directIni)
        end
        
        if imgui.Checkbox(u8" Счетчик, сколько всего было передано/получено за последние 25 секунд", imgui_enable_counter) then
            ini.main.enable_counter = imgui_enable_counter.v
            inicfg.save(ini, directIni)
        end

        if showColors then
            imgui.Spacing()
            imgui.Separator()
            imgui.Spacing()
            imgui.TextColored(imgui.ImVec4(0.22, 0.82, 0.38, 1.00), u8"ЦВЕТА СУММ:")
            imgui.Spacing()

            for _, item in ipairs(colorOrder) do
                imgui.PushItemWidth(220)
                if imgui.ColorEdit3(item.label .. "##clr_" .. item.key, color_edit[item.key]) then
                    local e = color_edit[item.key]
                    moneyColors[item.key] = {e.v[1], e.v[2], e.v[3]}
                    colors_dirty = true
                end
                imgui.PopItemWidth()
            end

            imgui.Spacing()
            if imgui.Button(u8"Сбросить цвета по умолчанию", imgui.ImVec2(240, 26)) then
                resetColors()
            end
        end
    imgui.EndChild()
    
    imgui.SameLine(0, 10)
    
    imgui.BeginChild("RightCommandsPanel", imgui.ImVec2(430, panelH), true)
        imgui.TextColored(imgui.ImVec4(0.22, 0.82, 0.38, 1.00), u8"КОМАНДЫ:")
        imgui.TextColored(imgui.ImVec4(0.55, 0.60, 0.58, 1.00), u8"Нажмите на поле, чтобы изменить команду")
        imgui.Spacing()

        for _, c in ipairs(commandDefs) do
            imgui.TextColored(imgui.ImVec4(0.65, 0.70, 0.68, 1.00), "/")
            imgui.SameLine(0, 4)
            imgui.PushItemWidth(130)
            if imgui.InputText("##cmd_" .. c.id, cmdBuf[c.id]) then
                applyCommandName(c.id, u8:decode(cmdBuf[c.id].v))
            end
            imgui.PopItemWidth()
            imgui.SameLine(0, 10)
            if cmdErr[c.id] then
                imgui.TextColored(imgui.ImVec4(0.90, 0.28, 0.28, 1.00), u8"Эта команда уже занята")
            else
                imgui.Text(c.desc)
            end
        end

        imgui.Spacing()
        if imgui.Button(u8"Сбросить команды по умолчанию", imgui.ImVec2(260, 26)) then
            resetCommands()
        end
    imgui.EndChild()
    
    imgui.End()
end

function fastPayFunc(param)
    if not ini.main.enabled then return end

    if fpay_state.running then
        fpay_state.running = false
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Передача средств остановлена.", -1)
        return
    end

    local target, rawAmount = param:match("^(%S+)%s+(.+)$")
    local id = getTargetId(target)
    local amount = parseMoney(rawAmount)
    
    if not id or amount <= 0 then
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Используйте: /fpay [ID] [Сумма]", -1)
        return
    end

    local targetLevel = 4
    if sampIsPlayerConnected(id) then targetLevel = sampGetPlayerScore(id) end

    local maxPortion = 5000

    if targetLevel > 0 and targetLevel < 4 then
        maxPortion = 5000
    else
        local current_nick = getLocalPlayerName()
        if current_nick ~= "None" and ini.vip_status[current_nick] then
            maxPortion = 100000
        else
            maxPortion = 50000
        end
    end

    if player_limits[id] then maxPortion = player_limits[id] end
    
    local currentTime = os.clock()
    if fpay_confirm.id ~= id or fpay_confirm.amount ~= amount or (currentTime - fpay_confirm.timestamp) > 15 then
        fpay_confirm.id = id
        fpay_confirm.amount = amount
        fpay_confirm.timestamp = currentTime
        
        local targetNick = sampGetPlayerNickname(id)
        local pColor = sampGetPlayerColor(id)
        local hexColor = string.format("%06X", bit.band(pColor, 0xFFFFFF))
        
        sampAddChatMessage(string.format("{FFC800}[PayHelper] {ffffff}Вы хотите передать %s$%s {ffffff}игроку {%s}%s[%d]{ffffff} по %s$", getAmountColor(amount), formatMoney(amount), hexColor, targetNick, id, formatMoney(maxPortion)), -1)
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Для подтверждения {22D14C}введите команду {ffffff}повторно", -1)
        return
    else
        fpay_confirm.id = -1
        fpay_confirm.amount = 0
        fpay_confirm.timestamp = 0
    end

    fpay_state.running = true
    fpay_state.id = id
    fpay_state.total = amount
    fpay_state.sent = 0
    fpay_state.fails = 0
    fpay_state.token = fpay_state.token + 1
    local myToken = fpay_state.token

    local targetNick = sampGetPlayerNickname(id)
    local pColor = sampGetPlayerColor(id)
    local hexColor = string.format("%06X", bit.band(pColor, 0xFFFFFF))

    sampAddChatMessage(string.format("{FFC800}[PayHelper] {ffffff}Запущена отправка %s$%s{ffffff} игроку {%s}%s[%d]{ffffff} по %s$", getAmountColor(amount), formatMoney(amount), hexColor, targetNick, id, formatMoney(maxPortion)), -1)

    lua_thread.create(function()
        local function alive()
            return fpay_state.running and fpay_state.token == myToken and ini.main.enabled
        end

        while alive() do
            if fpay_state.sent >= fpay_state.total then break end

            local portion = math.min(fpay_state.total - fpay_state.sent, maxPortion)
            local targetSent = fpay_state.sent + portion
            local t0 = os.clock()
            sampSendChat(string.format("/pay %d %d", fpay_state.id, portion))

            local acked = false
            while alive() do
                if fpay_state.sent >= targetSent then
                    acked = true
                    break
                end
                if (os.clock() - t0) * 1000 >= FPAY_ACK_TIMEOUT then
                    break
                end
                wait(10)
            end

            if not alive() then break end

            if acked then
                fpay_state.fails = 0
                local rest = fpay_delay - (os.clock() - t0) * 1000
                if rest > 0 then wait(math.floor(rest)) end
            else
                fpay_state.fails = fpay_state.fails + 1
                if fpay_state.fails >= FPAY_MAX_FAILS then break end
                fpay_delay = math.min(fpay_delay + FPAY_DELAY_STEP, FPAY_DELAY_MAX)
            end
        end

        if fpay_state.token ~= myToken then return end

        if fpay_state.running and fpay_state.sent >= fpay_state.total then
            sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Все средства успешно переданы!", -1)
        else
            if fpay_state.fails >= FPAY_MAX_FAILS then
                sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Нет подтверждения от сервера, передача остановлена.", -1)
            end
            if fpay_state.sent > 0 then
                sampAddChatMessage(string.format("{FFC800}[PayHelper] {ffffff}Передача прервана. Успешно переведено: %s$%s {ffffff}из %s$%s",
                    getAmountColor(fpay_state.sent), formatMoney(fpay_state.sent),
                    getAmountColor(fpay_state.total), formatMoney(fpay_state.total)), -1)
            else
                sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Передача прервана. Вирты не были отправлены.", -1)
            end
        end
        fpay_state.running = false
    end)
end

function transfer_logic(arg, isBank)
    if not ini.main.enabled then return end
    local targetInput, amountInput = arg:match("^(%S+)%s+(.+)$")
    local cmd = isBank and "/bper" or "/per"
    
    if not targetInput or not amountInput then
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Используйте: " .. cmd .. " [ID/Ник] [Сумма]", -1)
        return
    end

    local id = getTargetId(targetInput)
    if not id then
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Игрок с ID {0099FF}" .. targetInput .. " {ffffff}не найден.", -1)
        return
    end

    local summ = parseMoney(amountInput)
    if summ <= 0 then
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Укажите корректную сумму.", -1)
        return
    end

    local targetNick = sampGetPlayerNickname(id)
    transfer.summ, transfer.nick, transfer.process, transfer.isBank = summ, targetNick, true, isBank
    local typeStr = isBank and "{32CD32}со счета" or "{FFD700}с наличных"
    
    sampAddChatMessage("Будет переведено " .. typeStr .. ": " .. getAmountColor(summ) .. "$" .. formatMoney(summ) .. " {ffffff}На ник: {0099FF}" .. targetNick, -1)
    sampAddChatMessage("{ffffff}Теперь подойдите к банкомату и нажмите {32CD32}Enter", -1)
end

function withdraw_process(arg)
    if not ini.main.enabled then return end
    local val = parseMoney(arg)
    if not arg or arg == "" or val <= 0 then
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Введите сумму. Пример: /снять 500.000", -1)
        return 
    end
    withdraw.summ, withdraw.process = val, true
    sampAddChatMessage("Будет снято: "..getAmountColor(val).."$"..formatMoney(val), -1)
    sampAddChatMessage("{ffffff}Теперь подойдите к банкомату и нажмите {32CD32}Enter", -1)
end

function deposit_process(arg)
    if not ini.main.enabled then return end
    local val = parseMoney(arg)
    if not arg or arg == "" or val <= 0 then
        sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Введите сумму. Пример: /положить 500.000", -1)
        return 
    end
    deposit.summ, deposit.process = val, true
    sampAddChatMessage("Положим на счет: "..getAmountColor(val).."$"..formatMoney(val), -1)
    sampAddChatMessage("{ffffff}Теперь подойдите к банкомату и нажмите {32CD32}Enter", -1)
end

local function parseFinanceLine(body)
    local nick, amount = body:match("^Вы передали (%S+)%[%d+%] %$([%d%.,]+)")
    if nick then return "sent_pay", nick, parseMoney(amount) end

    amount, nick = body:match("^Вы получили %$([%d%.,]+) от (%S+)%[%d+%]")
    if amount then return "received_pay", nick, parseMoney(amount) end

    nick, amount = body:match("^(%S+)%[%d+%] перевёл Вам %$([%d%.,]+)")
    if not nick then nick, amount = body:match("^(%S+) перевёл Вам %$([%d%.,]+)") end
    if nick then return "received_bank", nick, parseMoney(amount) end
end

function SE.onServerMessage(color, text)
    if not ini.main.enabled then return {color, text} end

    local cleanText = text:gsub("{%x%x%x%x%x%x}", "")
    local body = cleanText:gsub("^%s*%[Финансы%]", "")
    body = body:gsub("^%s+", "")

    if body:find("^[Уу] вас нет столько денег") then
        if fpay_state.running then
            fpay_state.running = false
            sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Передача остановлена! Недостаточно денег.", -1)
        end
    end

    if body:find("^Вы слишком далеко") then
        if fpay_state.running then
            fpay_state.running = false
            sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Передача остановлена! Вы слишком далеко от игрока.", -1)
        end
    end

    if body:find("^Недостаточно средств на руках") or body:find("^Недостаточно средств на банковском счету") then
        if is_auto_paying then
            is_auto_paying = false
            last_clicked_type = 0
            show_overlay = false
            sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Авто-оплата остановлена! Недостаточно средств.", -1)
        end
    end

    if body:find("^Нельзя передать меньше %$1 и больше %$5%.000") then
        if fpay_state.running then
            fpay_state.running = false
            if fpay_state.id ~= -1 then player_limits[fpay_state.id] = 5000 end
            sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Обнаружен лимит 1-3 LVL. Процесс скорректирован, запустите команду еще раз.", -1)
        end
    end

    if body:find("^Нельзя передать меньше %$1 и больше %$50%.000") then
        if fpay_state.running then
            fpay_state.running = false
            sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Передача остановлена! Обнаружен лимит сервера ($50.000).", -1)
        end
    end

    if ini.main.recolor_chat and text:find("%$") then
        local isAllowedLine = false
        for _, pattern in ipairs(allowedChatPatterns) do
            if body:find("^" .. pattern) then
                isAllowedLine = true
                break
            end
        end

        if isAllowedLine then
            text = text:gsub("%$(%d+[%d%.,]*)", function(raw)
                local val = parseMoney(raw)
                if val > 0 then
                    return getAmountColor(val) .. "$" .. formatMoney(val) .. "{ffffff}"
                end
                return nil
            end)
        end
    end

    local key, foundNick, amount = parseFinanceLine(body)

    if key == "sent_pay" and fpay_state.running then
        fpay_state.sent = fpay_state.sent + amount
    end

    if key and ini.main.enable_counter then
        if not stats[key][foundNick] then
            stats[key][foundNick] = { money = 0, timer = 0 }
        end

        stats[key][foundNick].money = stats[key][foundNick].money + amount
        stats[key][foundNick].timer = os.time() + 25

        if key == "received_bank" then
            local formattedTotal = string.format(" {ffffff}Всего переведено на ваш счёт %s$%s", getAmountColor(stats[key][foundNick].money), formatMoney(stats[key][foundNick].money))
            lua_thread.create(function()
                wait(50)
                sampAddChatMessage(formattedTotal, -1)
            end)
        else
            text = text .. string.format(" {ffffff}| Всего %s$%s", getAmountColor(stats[key][foundNick].money), formatMoney(stats[key][foundNick].money))
        end
    end

    return {color, text}
end

function SE.onSendDialogResponse(id, button, list, input)
    if not ini.main.enabled then return end
    if button == 1 and input and #input > 0 then
        if input:match("^[%d%.,%s]+$") then
            local clean = input:gsub("[%s%.,]", "")
            return {id, button, list, clean}
        end
        local sum, nick = input:match("^([%d%.,%s]+)%s+(.+)$")
        if sum and nick then
            local cleanSum = sum:gsub("[%s%.,]", "")
            return {id, button, list, cleanSum .. " " .. nick}
        end
    end
end

function SE.onShowDialog(id, style, caption, b1, b2, text)
    if not ini.main.enabled then return end

    local clean_title = caption:gsub("{%x+}", "")
    local clean_text = text:gsub("{%x+}", "")
    
    local is_atm = clean_title:find("| Банкомат", 1, true) ~= nil
    local is_bank = clean_title:find("| Банк", 1, true) ~= nil
    
    if is_atm then
        local current_nick = getLocalPlayerName()
        if current_nick ~= "None" and ini.vip_status[current_nick] then
            step_limit = 15000
        else
            step_limit = 5000
        end
    elseif is_bank then
        step_limit = 50000
    end
    
    if clean_title:find("Меню | Банкомат", 1, true) or clean_title:find("Меню | Банк", 1, true) then
        if is_auto_paying and last_clicked_type > 0 then
            local menu_slot = (last_clicked_type == 1) and 3 or 4
            lua_thread.create(function()
                wait(100) 
                sampSendDialogResponse(id, 1, menu_slot, "")
            end)
        end
    end
    
    local is_cash = clean_title:find("Оплатить квартплату наличными", 1, true) ~= nil and (is_atm or is_bank)
    local is_account = (clean_title:find("Оплатить квартплату со счёта", 1, true) ~= nil or clean_title:find("Оплатить квартплату со счета", 1, true) ~= nil) and (is_atm or is_bank)
    
    if is_cash or is_account then
        current_dialog_type = is_cash and 1 or 2
        
        local match = clean_text:match("Можно пополнить на сумму: %$([%d%.%,]+)")
        if match then
            local clean_match = match:gsub("[%.%,]", "")
            max_amount = tonumber(clean_match) or 0
        else
            max_amount = 0
        end
        
        if is_auto_paying then
            if max_amount <= 0 then
                is_auto_paying = false
                last_clicked_type = 0
                show_overlay = false
                sampAddChatMessage("{FFC800}[PayHelper] {ffffff}Авто-оплата завершена! Дом полностью оплачен.", -1)
            else
                local pay_sum = math.min(step_limit, max_amount)
                lua_thread.create(function()
                    wait(100) 
                    sampSetCurrentDialogEditboxText(tostring(pay_sum))
                    sampCloseCurrentDialogWithButton(1)
                end)
            end
        else
            show_overlay = true
        end
    else
        if is_auto_paying and not (clean_title:find("Меню | Банкомат", 1, true) or clean_title:find("Меню | Банк", 1, true)) then
            is_auto_paying = false
            last_clicked_type = 0
        end
        show_overlay = false
    end

    if caption:find("Статистика") and caption:find("Персонаж") then
        local lines = {}
        for line in text:gmatch("[^\r\n]+") do
            if ini.main.recolor_dialog and (line:find("Наличные") or line:find("Банковский счет")) then
                local p, vR = line:match("^(.-)\t(.-)$")
                if p and vR then
                    local v = parseMoney(vR)
                    line = string.format("%s\t%s$%s", p, getAmountColor(v), formatMoney(v))
                end
            end
            table.insert(lines, line)
        end
        text = table.concat(lines, "\n")
    end

    if ini.main.recolor_dialog and text:find("Баланс:") then
        text = text:gsub("Баланс: %$(%d+[%d%.,]*)", function(bal)
            local v = parseMoney(bal)
            return "Баланс: " .. getAmountColor(v) .. "$" .. formatMoney(v) .. "{ffffff}"
        end)
    end

    local active = (withdraw.process or deposit.process or transfer.process)
    if active and (caption:find('Банкомат') or caption:find('Банк')) then
        local action = withdraw.process and "Снять со счета" or (deposit.process and "Положить на счет" or (transfer.isBank and "Перевести игроку со счета" or "Перевести игроку с наличных"))
        if text:find(action) then
            lua_thread.create(function() 
                wait(75)
                local n = 0
                for line in text:gmatch("[^\r\n]+") do
                    if line:find(action) then sampSendDialogResponse(id, 1, n, "") break end
                    n = n + 1
                end
            end)
        elseif caption:find('Снять') or caption:find('Положить') or caption:find('Перевести') then
            lua_thread.create(function() 
                wait(75)
                local obj = withdraw.process and withdraw or (deposit.process and deposit or transfer)
                
                local current_nick = getLocalPlayerName()
                local max_atm_limit = 100000
                if current_nick ~= "None" and ini.vip_status[current_nick] then
                    max_atm_limit = 250000
                end
                
                local send_val = obj.summ > max_atm_limit and max_atm_limit or obj.summ
                local data = tostring(math.floor(send_val))
                if transfer.process then data = data .. " " .. transfer.nick end
                sampSendDialogResponse(id, 1, -1, data)
                obj.summ = obj.summ - send_val
                if obj.summ <= 0 then 
                    obj.process = false 
                    sampAddChatMessage('{FFC800}[PayHelper] {ffffff}Операция успешно завершена!', -1) 
                end
            end)
        end
    end
    return {id, style, caption, b1, b2, text}
end
