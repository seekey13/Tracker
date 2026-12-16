--[[
Host checks for Tracker. Ashita does not load this file.
Run: luajit tests\run.lua
     luajit tests\run.lua migrate
]]

local source = (arg and arg[0]) or ''
local root = source:match('^(.*)[\\/]tests[\\/]run%.lua$')
if root == nil and source:match('^tests[\\/]run%.lua$') then
    root = '.'
end
if root == nil or root == '' then
    root = 'R:\\CatsEyeXI\\catseyexi-client\\Vanacore\\addons\\ashita\\Tracker'
end
package.path = root .. '\\?.lua;' .. package.path

local say = print
local fails, checks = 0, 0
local lines = {}

local function fail(msg)
    fails = fails + 1
    io.stderr:write('FAIL ' .. msg .. '\n')
end

local function eq(actual, expected, msg)
    checks = checks + 1
    if actual ~= expected then
        fail(msg .. ' (got ' .. tostring(actual) .. ', expected ' .. tostring(expected) .. ')')
    end
end

local function truthy(value, msg)
    checks = checks + 1
    if not value then
        fail(msg .. ' (got ' .. tostring(value) .. ')')
    end
end

local function finish()
    if fails > 0 then
        say(fails .. ' failed, ' .. checks .. ' checks')
        os.exit(1)
    end
    say('ok ' .. checks .. ' checks')
    os.exit(0)
end

function print(...)
    local parts = {}
    for i = 1, select('#', ...) do
        parts[i] = tostring(select(i, ...))
    end
    lines[#lines + 1] = table.concat(parts, '\t')
end

local function printed(fragment)
    for _, line in ipairs(lines) do
        if line:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

bit = require('bit')
addon = {}
-- Ashita's T{} answers a key the table lacks from the table library, so a
-- missing count reads as table.count.
local T_METHODS = {
    count = function() return 0 end,
    first = function() return nil end,
    find = function() return nil end,
}
T = function(t)
    return setmetatable(t or {}, {
        __index = function(_, k)
            return T_METHODS[k] or table[k]
        end,
    })
end

local world = {
    zone = 245,
    level = 75,
    target = nil,
    zone_name = 'Garlaige Citadel',
}

function GetEntity()
    if world.target then
        return { Name = world.target }
    end
    return nil
end

AshitaCore = {
    GetInstallPath = function()
        return world.install or 'R:\\CatsEyeXI\\catseyexi-client\\Vanacore'
    end,
    GetMemoryManager = function()
        return {
            GetPlayer = function()
                return {
                    GetMainJobLevel = function()
                        return world.level
                    end,
                }
            end,
            GetParty = function()
                return {
                    GetMemberZone = function()
                        return world.zone
                    end,
                    GetMemberTargetIndex = function()
                        return 0
                    end,
                }
            end,
            GetTarget = function()
                return {
                    GetIsSubTargetActive = function()
                        return 0
                    end,
                    GetTargetIndex = function()
                        return 1
                    end,
                }
            end,
            GetInventory = function()
                return nil
            end,
            -- world.npcs names entities by index, for a trade's recipient.
            GetEntity = function()
                if world.npcs == nil then
                    return nil
                end
                return {
                    GetName = function(_, index)
                        return world.npcs[index] or ''
                    end,
                    -- world.in_event holds the player in an npc event.
                    GetStatus = function()
                        return world.in_event and 4 or 0
                    end,
                }
            end,
        }
    end,
    GetResourceManager = function()
        return {
            GetItemByName = function()
                return nil
            end,
            -- world.items names item ids, for a Magian reward.
            GetItemById = function(_, id)
                local item_name = world.items and world.items[id]
                if item_name == nil then
                    return nil
                end
                return { Id = id, Name = { item_name }, LogNameSingular = { item_name:lower() } }
            end,
            GetString = function()
                return world.zone_name
            end,
        }
    end,
    GetChatManager = function()
        return {
            QueueCommand = function() end,
        }
    end,
}

local settings_path = 'R:\\CatsEyeXI\\catseyexi-client\\Vanacore\\config\\addons\\Tracker\\defaults\\'
local listeners = {}
local saves = 0
local loaded = nil
local last_defaults = nil

-- Ashita's settings save stops at a function anywhere in the settings.
local function function_in(value, path, seen)
    if type(value) == 'function' then
        return path
    end
    if type(value) ~= 'table' or seen[value] then
        return nil
    end
    seen[value] = true
    for key, inner in next, value do
        local hit = function_in(inner, path .. '[' .. tostring(key) .. ']', seen)
        if hit then
            return hit
        end
    end
    return nil
end

local settings = {
    settings_path = function()
        return settings_path
    end,
    register = function(_, _, fn)
        listeners[#listeners + 1] = fn
    end,
    -- Like Ashita's merge, a key the file lacks is the defaults' own table.
    load = function(defaults)
        last_defaults = defaults
        local saved = {}
        for key, value in pairs(defaults) do
            saved[key] = value
        end
        for _, fn in ipairs(listeners) do
            fn(saved)
        end
        loaded = saved
        return saved
    end,
    save = function()
        saves = saves + 1
        local seen = {}
        local bound = package.loaded['lib.dailies']
        bound = bound and bound.settings and bound.settings()
        local hit = function_in(loaded, 'settings', seen) or function_in(bound, 'settings', seen)
        if hit then
            fail('save: ' .. hit .. ' is a function')
        end
    end,
}

local chat = {
    header = function(name)
        return '[' .. tostring(name) .. '] '
    end,
    message = function(text)
        return text
    end,
    color1 = function(_, text)
        return text
    end,
}

local buttons, texts, drawn = {}, {}, {}
local style_colors, dummies, rects = {}, {}, {}
local title_alpha = nil
local began = 0
local tips, tooltip_depth = {}, 0
local sequence = {}
local slider_mode = 'idle'
local slider_id = nil
local slider_range = nil
local circles = 0
local click_id = nil

-- Fonts the way ImGui keeps them: one stack, and a font scale per window.
-- Every addon shares the tooltip window.
local font_stack, font_calls, faces = {}, {}, {}
local window_scales, in_window, scale_calls, stray_scale = {}, false, 0, 0

local function window_key()
    return tooltip_depth > 0 and 'tooltip' or 'main'
end

local function face_now()
    local top = font_stack[#font_stack]
    return { top and top.font, window_scales[window_key()] or 1 }
end

local draw_list = {
    AddLine = function() end,
    AddRect = function() end,
    AddRectFilled = function(_, _, _, col)
        rects[#rects + 1] = col
        sequence[#sequence + 1] = { 'rect', col }
    end,
    AddTriangleFilled = function() end,
    AddCircleFilled = function()
        circles = circles + 1
    end,
    ChannelsSplit = function() end,
    ChannelsSetCurrent = function() end,
    ChannelsMerge = function() end,
    AddText = function(_, _, col, str)
        if str == 'Tracker' and type(col) == 'number' then
            title_alpha = math.floor(col / 16777216)
        end
        if str == 'Trade' then
            world.trade_color = col
        end
        if type(str) == 'string' and #str > 1 then
            drawn[#drawn + 1] = str
            faces[str] = face_now()
        end
    end,
}

local imgui = {
    GetIO = function()
        return { DisplaySize = { y = 1440 } }
    end,
    GetFont = function()
        return {}
    end,
    CalcTextSize = function(str)
        return #tostring(str or '') * 7, 13
    end,
    GetCursorScreenPos = function()
        return 40, 50
    end,
    SetCursorScreenPos = function() end,
    Dummy = function(size)
        dummies[#dummies + 1] = size
    end,
    SameLine = function() end,
    BeginGroup = function() end,
    EndGroup = function() end,
    Spacing = function() end,
    TextColored = function(_, text)
        texts[#texts + 1] = text
        sequence[#sequence + 1] = { 'text', text }
        faces[text] = face_now()
    end,
    TextUnformatted = function(text)
        if tooltip_depth > 0 then
            tips[#tips + 1] = text
            faces[text] = face_now()
        end
    end,
    InvisibleButton = function(id)
        buttons[#buttons + 1] = id
        sequence[#sequence + 1] = { 'button', id }
        if id == click_id then
            world.arm_click = true
        end
    end,
    IsItemHovered = function()
        return world.hover_items and true or false
    end,
    IsItemClicked = function()
        if world.arm_click then
            world.arm_click = false
            click_id = nil
            return true
        end
        return false
    end,
    IsWindowHovered = function()
        return world.hover and true or false
    end,
    GetItemRectMin = function()
        return 40, 50
    end,
    GetItemRectMax = function()
        return 180, 70
    end,
    GetWindowDrawList = function()
        return draw_list
    end,
    GetBackgroundDrawList = function()
        return draw_list
    end,
    PushStyleColor = function(_, color)
        style_colors[#style_colors + 1] = color
    end,
    PopStyleColor = function() end,
    PushStyleVar = function() end,
    PopStyleVar = function() end,
    PushFont = function(font, size)
        font_stack[#font_stack + 1] = { font = font, size = size }
        font_calls[#font_calls + 1] = { font, size }
    end,
    PopFont = function()
        table.remove(font_stack)
    end,
    SetWindowFontScale = function(s)
        scale_calls = scale_calls + 1
        if not in_window and tooltip_depth == 0 then
            stray_scale = stray_scale + 1
        end
        window_scales[window_key()] = s
    end,
    -- Stock Ashita's ImGui 1.80 BeginTooltip returns nothing.
    BeginTooltip = function()
        tooltip_depth = tooltip_depth + 1
    end,
    EndTooltip = function()
        tooltip_depth = tooltip_depth - 1
    end,
    SetNextWindowSizeConstraints = function() end,
    SetNextItemWidth = function() end,
    AlignTextToFramePadding = function() end,
    -- slider_mode: 'idle', or a number the drag moves the slider to.
    SliderFloat = function(id, buf, min, max)
        slider_id = id
        slider_range = { min, max }
        if type(slider_mode) == 'number' then
            buf[1] = slider_mode
            return true
        end
        return false
    end,
    IsItemActive = function()
        return world.slider_held and true or false
    end,
    Begin = function()
        began = began + 1
        in_window = true
        return true
    end,
    End = function()
        in_window = false
    end,
    GetWindowPos = function()
        return 99, 99
    end,
    GetWindowSize = function()
        return 220, 180
    end,
    AddFontFromFileTTF = function(path, size)
        return { file = path, size = size }
    end,
}

local handlers = {}
ashita = {
    events = {
        register = function(name, _, fn)
            handlers[name] = fn
        end,
    },
}

package.preload.common = function()
    return {}
end
package.preload.chat = function()
    return chat
end
package.preload.settings = function()
    return settings
end
package.preload.imgui = function()
    return imgui
end

IMGUI_VERSION_NUM = 19223
FLT_MAX = 1e38
ImGuiSliderFlags_AlwaysClamp = 1
ImDrawFlags_RoundCornersLeft = 1
ImDrawCornerFlags_Left = 1
for _, name in ipairs({
    'ImGuiWindowFlags_AlwaysAutoResize', 'ImGuiWindowFlags_NoTitleBar', 'ImGuiWindowFlags_NoResize',
    'ImGuiWindowFlags_NoScrollbar', 'ImGuiWindowFlags_NoScrollWithMouse', 'ImGuiWindowFlags_NoCollapse',
    'ImGuiWindowFlags_NoNavInputs', 'ImGuiWindowFlags_NoMove',
    'ImGuiCol_Text', 'ImGuiCol_TextDisabled', 'ImGuiCol_WindowBg', 'ImGuiCol_ChildBg', 'ImGuiCol_PopupBg',
    'ImGuiCol_Border', 'ImGuiCol_Separator', 'ImGuiCol_ScrollbarBg', 'ImGuiCol_ScrollbarGrab',
    'ImGuiCol_ScrollbarGrabHovered', 'ImGuiCol_ScrollbarGrabActive', 'ImGuiCol_FrameBg',
    'ImGuiCol_FrameBgHovered', 'ImGuiCol_FrameBgActive', 'ImGuiCol_SliderGrab', 'ImGuiCol_SliderGrabActive',
    'ImGuiStyleVar_WindowPadding', 'ImGuiStyleVar_WindowRounding', 'ImGuiStyleVar_WindowBorderSize',
    'ImGuiStyleVar_FrameRounding', 'ImGuiStyleVar_PopupRounding', 'ImGuiStyleVar_PopupBorderSize',
    'ImGuiStyleVar_ItemSpacing', 'ImGuiStyleVar_ScrollbarSize', 'ImGuiStyleVar_ScrollbarRounding',
}) do
    _G[name] = 1
end

local function command(args)
    local event = {
        command = { args = function() return args end },
        blocked = false,
    }
    handlers.command(event)
    return event
end

local function text_in(message, mode, injected)
    handlers.text_in({
        message = message,
        mode = mode or 0,
        injected = injected or false,
    })
end

-- A 64-byte 0x036 that only names the npc index, at bytes 59-60.
local function trade_packet(index)
    return string.rep('\0', 58) .. string.char(index % 256, math.floor(index / 256)) .. string.rep('\0', 4)
end

local function has_text(fragment)
    for _, text in ipairs(texts) do
        if text:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

local function has_drawn(fragment)
    for _, text in ipairs(drawn) do
        if text:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

local function button_at(id)
    for index, name in ipairs(buttons) do
        if name == id then
            return index
        end
    end
    return nil
end

local function jp_deadline(offset)
    local now = os.time()
    return math.floor((now + offset) / 86400) * 86400 + 86400 - offset
end

local function write_file(path, contents)
    local handle = io.open(path, 'wb')
    if handle == nil then
        fail('could not write ' .. path)
        return
    end
    handle:write(contents)
    handle:close()
end

local function mkdir(path)
    os.execute('mkdir "' .. path .. '" >nul 2>&1')
end

if arg and arg[1] == 'migrate' then
    local temp = (os.getenv('TEMP') or '.') .. '\\tracker-migrate-test'
    local function wipe()
        os.execute('rmdir /s /q "' .. temp .. '" >nul 2>&1')
    end
    wipe()
    mkdir(temp)
    mkdir(temp .. '\\config')
    mkdir(temp .. '\\config\\addons')
    mkdir(temp .. '\\config\\addons\\Goldilox-UI')
    mkdir(temp .. '\\config\\addons\\Goldilox-UI\\Seekey_33748')
    mkdir(temp .. '\\config\\addons\\AMANTracker')
    mkdir(temp .. '\\config\\addons\\AMANTracker\\Seekey_33748')

    local offset = 32400
    local deadline = jp_deadline(offset)
    write_file(temp .. '\\config\\addons\\Goldilox-UI\\Seekey_33748\\settings.lua', string.format([[
require('common')
local settings = T{ }
settings.dailies = T{ }
settings.dailies.Fishstix = T{ zone = 'Zeruhn Mines', message = 'Go to Zeruhn Mines, find it!' }
settings.palalumin_flagged = true
settings.palalumin_quests = T{ }
settings.palalumin_quests['Find flux'] = T{ zone = 'The Garden of RuHmet', message = 'The Garden of RuHmet' }
settings.deadline = %d
settings.offset = %d
settings.version = 1
settings.goldilox_time = %d
settings.ui_mode = 'should-drop'
return settings
]], deadline, offset, deadline))
    write_file(temp .. '\\config\\addons\\AMANTracker\\Seekey_33748\\settings.lua', [[
require('common')
local settings = T{ }
settings.is_active = true
settings.enemies = T{ }
settings.enemies[1] = T{ name = 'Donjon Bats', total = 5, killed = 1, match_type = 'exact' }
settings.target_level_range = '48~49'
settings.training_area_zone = 'Garlaige Citadel'
settings.ui_mode = 'targets'
return settings
]])

    world.install = temp
    settings_path = temp .. '\\config\\addons\\Tracker\\Seekey_33748\\'
    local tracker = require('Tracker')
    local dailies = require('lib.dailies')
    local regime = require('lib.regime')
    local ui = require('lib.ui')
    local cfg = dailies.settings()

    eq(addon.name, 'Tracker', 'name')
    eq(cfg.migrated, true, 'import marks migrated')
    eq(cfg.dailies.Fishstix.zone, 'Zeruhn Mines', 'imported fishstix')
    eq(cfg.palalumin_quests['Find flux'].zone, 'The Garden of RuHmet', 'imported flux')
    eq(cfg.goldilox_time, deadline, 'imported goldilox time')
    eq(cfg.opacity, 100, 'opacity default survives import')
    eq(cfg.ui_mode, nil, 'ui_mode is not kept')
    eq(cfg.is_active, true, 'imported regime active')
    eq(cfg.enemies[1].name, 'Donjon Bats', 'imported enemy')
    eq(cfg.training_area_zone, 'Garlaige Citadel', 'imported zone')
    eq(ui.show[1], true, 'restored hunt opens the window')
    truthy(printed('Restored active hunt'), 'restore notice')

    local used = {
        migrated = false,
        is_active = true,
        enemies = { { name = 'Keep Me', total = 1, killed = 0, match_type = 'exact' } },
        dailies = { Fishstix = { zone = 'Stay' } },
        palalumin_quests = {},
        palalumin_flagged = false,
        opacity = 15,
        deadline = deadline,
        offset = offset,
        version = 1,
    }
    listeners[1](used)
    eq(used.migrated, true, 'used profile is marked migrated')
    eq(used.enemies[1].name, 'Keep Me', 'used profile is not overwritten')
    eq(used.dailies.Fishstix.zone, 'Stay', 'used dailies stay')
    eq(used.opacity, 15, 'used opacity stays')
    eq(regime.view().enemies[1].name, 'Keep Me', 'rebind follows the character table')

    local trial_only = {
        migrated = false,
        trials = { { number = 1010, remaining = 5, total = 10 } },
    }
    listeners[1](trial_only)
    eq(trial_only.migrated, true, 'a profile with only trials is marked migrated')
    eq(trial_only.dailies.Fishstix, nil, 'a profile with only trials is not overwritten by the import')
    eq(trial_only.trials[1].number, 1010, 'its trial stays')

    tracker.on_command({ '/tracker', 'help' })
    wipe()
    finish()
end

local parse = require('lib.daily_parse')
local family = require('lib.family')
local parser = require('lib.parser')
local match = require('lib.match')

eq(table.concat(parse.GOBLIN_ORDER, ','), 'Fishstix,Murdox,Mistrix,Saltlix,Beetrix', 'goblin order')
eq(table.concat(parse.PALALUMIN_ORDER, ','), 'Find flux,Item request,Defeat mobs', 'palalumin order')
eq(parse.chest_hint('You sense a secret chest is far in the North direction!'), 'Far North', 'chest hint')
eq(parse.chest_hint('nothing'), nil, 'chest hint miss')

-- One leading color byte, the way chat codes the name. A second 0x1F before the
-- colon is a paired span and the Goldilox strip removes everything inside it.
local npc, data = parse.read_goblin('\31\06Fishstix : Go to Zeruhn Mines, find and open my Secret Treasure Chest!\n', nil)
eq(npc, 'Fishstix', 'fishstix name')
eq(data.zone, 'Zeruhn Mines', 'fishstix zone')

npc, data = parse.read_goblin('Murdox : Go to East Sarutabaruta and kill 20 Crawlers!', { remaining = '16' })
eq(npc, 'Murdox', 'murdox name')
eq(data.count, '20', 'murdox count')
eq(data.target, 'Crawlers', 'murdox target')
eq(data.zone, 'East Sarutabaruta', 'murdox zone')
eq(data.remaining, '16', 'murdox keeps remaining')

npc, data = parse.read_goblin('Mistrix : Craft me up a signed oak cudgel and trade it to me!', nil)
eq(data.item, 'oak cudgel', 'mistrix item')
npc, data = parse.read_goblin('Saltlix : Go to West Sarutabaruta and kill Numbing Norman!', nil)
eq(data.target, 'Numbing Norman', 'saltlix target')
npc, data = parse.read_goblin('Beetrix : Go to Gusgen Mines, get a Gusgen Clay and trade it to me!', nil)
eq(data.item, 'Gusgen Clay', 'beetrix item')
eq(data.zone, 'Gusgen Mines', 'beetrix zone')
eq(parse.read_goblin('Somebody : Hello there!', nil), nil, 'unknown npc')

local system = parse.read_system('You\'ve killed enough, please return to Murdox to claim your reward!')
eq(system.kind, 'return', 'return kind')
eq(system.npc, 'Murdox', 'return npc')
system = parse.read_system('Beetrix quest complete. Nice work.')
eq(system.kind, 'complete', 'complete kind')
eq(system.npc, 'Beetrix', 'complete npc')
system = parse.read_system('Daily Quest: 16 kills remain. (Marid in Wajaom Woodlands)')
eq(system.kind, 'murdox', 'murdox progress')
eq(system.kills, '16', 'murdox kills')
eq(system.mob, 'Marid', 'murdox mob')
eq(system.zone, 'Wajaom Woodlands', 'murdox zone update')
system = parse.read_system('Defeat Mobs 3/10 (Zdei in Grand Palace of HuXzoi)')
eq(system.kind, 'pala_kills', 'pala kills')
eq(system.killed, 3, 'pala killed')
eq(system.total, 10, 'pala total')
eq(system.target, 'Zdei', 'pala target')
eq(system.zone, 'Grand Palace of HuXzoi', 'pala zone')
eq(parse.read_system('\129\158 Quest Completed').kind, 'quest_completed', 'quest completed')
eq(parse.read_system('Dice roll! She rolls a 4 (nice)').kind, 'dice', 'dice')
eq(parse.read_system('hello'), nil, 'system miss')

local menu = '\129\159 Find flux: Completed\n'
    .. '\129\158 Item request: Phuabo Organ x10, Xzomit Organ x5, Yovra Organ x1\n'
    .. '\129\158 Defeat mobs: Zdei (Grand Palace of HuXzoi) 3/10\n'
    .. '\129\158 Find flux: The Garden of RuHmet'
local found = parse.read_palalumin(menu, {})
eq(found['Find flux'].completed, true, 'flux completed wins')
eq(found['Find flux'].zone, 'Completed', 'completed flux keeps the objective text')
eq(found['Item request'].items, 'Phuabo Organ x10, Xzomit Organ x5, Yovra Organ x1', 'item list')
eq(found['Defeat mobs'].target, 'Zdei', 'defeat target')
eq(found['Defeat mobs'].zone, 'Grand Palace of HuXzoi', 'defeat zone')
eq(found['Defeat mobs'].killed, 3, 'defeat killed')
eq(found['Defeat mobs'].total, 10, 'defeat total')

local previous = {
    ['Find flux'] = { completed = true, zone = 'Keep', message = 'Keep' },
    ['Item request'] = { items = 'Old List', message = 'Old List' },
}
found = parse.read_palalumin(
    '\129\158 Find flux: The Garden of RuHmet\n\129\158 Defeat mobs: Zdei (Grand Palace of HuXzoi) 4/10\nItem request: New List',
    previous
)
eq(found['Find flux'], nil, 'open diamond does not reopen a completed flux')
eq(found['Defeat mobs'].killed, 4, 'defeat still updates')
eq(found['Item request'], nil, 'bare name does not replace a stored item list')

found = parse.read_palalumin(
    'Find flux: The Garden of RuHmet\nItem request: Phuabo Organ x10\nDefeat mobs: Zdei (Grand Palace of HuXzoi) 3/10',
    {}
)
eq(found['Find flux'].zone, 'The Garden of RuHmet', 'name fallback flux')
eq(found['Find flux'].completed, nil, 'name fallback flux is open')
eq(found['Item request'].items, 'Phuabo Organ x10', 'name fallback items')
eq(parse.read_palalumin('Just saying hello in Al\'Taieu.', {}), nil, 'unrelated lumoria chat')

local name, count = parse.item_need('Phuabo Organ x10')
eq(name, 'Phuabo Organ', 'item name')
eq(count, 10, 'item count')
name, count = parse.item_need('Gusgen Clay')
eq(name, 'Gusgen Clay', 'bare item')
eq(count, 1, 'bare item counts as one')

local written, single = parse.read_aether(
    'Aether Traveler : Yes... This week I require three dragon bones. Bring them to me and you shall have the fragments.'
)
eq(written, 'Dragon Bones', 'aether item as written')
eq(single, 'Dragon Bone', 'aether item singular')
written, single = parse.read_aether(
    '\31\06Aether Traveler : Yes... This week I require 3 rolanberries. Bring them to me and you shall have the fragments.'
)
eq(written, 'Rolanberries', 'a digit count and a color byte')
eq(single, 'Rolanberry', 'ies plural')
written, single = parse.read_aether('Aether Traveler : This week I require three copper boxes. Bring them to me.')
eq(single, 'Copper Box', 'es plural')
written, single = parse.read_aether('Aether Traveler : This week I require three brass ingots. Bring them to me.')
eq(single, 'Brass Ingot', 'only the last word is plural')
written, single = parse.read_aether(
    'Aether Traveler : Yes... This week I require three squares of damascene cloth. Bring them to me and you shall have the fragments.'
)
eq(written, 'Squares of Damascene Cloth', 'an of inside the name stays lowercase')
eq(single, 'Square of Damascene Cloth', 'the word before of is the plural one')
eq(parse.read_aether('Beetrix : Go to Gusgen Mines, get a Gusgen Clay and trade it to me!'), nil, 'another npc')
eq(parse.read_aether('Aether Traveler : Welcome, traveler.'), nil, 'other aether talk')

local trials = require('lib.trials')
local heard = trials.read('Trial 1010: 155 objectives remain.')
eq(heard and heard.kind, 'progress', 'a trial line is progress')
eq(heard and heard.number, 1010, 'the trial number')
eq(heard and heard.remaining, 155, 'the objectives left')
heard = trials.read('Trial 1010: 1 objective remains.')
eq(heard and heard.remaining, 1, 'one objective left is singular')
heard = trials.read('[11:21:20] Trial 1010: 3 objectives remain.')
eq(heard and heard.number, 1010, 'a timestamp ahead of the trial line')
heard = trials.read('You have completed Trial 1010.\7Report your success to a Magian Moogle.')
eq(heard and heard.kind, 'complete', 'the completion line')
eq(heard and heard.number, 1010, 'the completed trial number')
eq(trials.read('(Seekey) Trial 1010: 155 objectives remain.'), nil, 'a player typing the line is not a trial')
eq(trials.read('Records of Eminence: Vanquish Multiple Enemies (1/200)'), nil, 'other lines are not a trial')
heard = trials.read('Obtained: Sch. Testimony.')
eq(heard and heard.kind, 'obtained', 'a reward line')
eq(heard and heard.item, 'Sch. Testimony', 'the reward keeps a period inside its name')
eq(trials.read('Obtained key item: Magian trial log.'), nil, 'a key item is not a reward')
eq(trials.read('(Seekey) Obtained: Renegade.'), nil, 'a player typing a reward is not one')

local enemies = parser.parse_enemies('5 Donjon Bats. 2 Kabooms. 3 Members of the Gigas Family.')
eq(#enemies, 3, 'three enemies')
eq(enemies[1].name, 'Donjon Bats', 'bats name')
eq(enemies[1].total, 5, 'bats total')
eq(enemies[1].killed, 0, 'bats start at zero')
eq(enemies[1].match_type, 'exact', 'bats are exact')
eq(enemies[3].match_type, 'family', 'gigas is a family')
eq(parser.parse_level_range('Target level range: 48~49.'), '48~49', 'level range')
eq(parser.parse_training_area('Training area: Garlaige Citadel.'), 'Garlaige Citadel', 'training area')
eq(parser.parse_training_area('Training area: Garlaige Citadel'), nil, 'area needs the period')
local hyphenated = parser.parse_enemies('5 Over-grown. 1 Slime.')
eq(#hyphenated, 2, 'hyphenated name does not stall the parser')
eq(hyphenated[2].name, 'Slime', 'second enemy after a hyphen')

truthy(family.is_family_member('Giant Guard', 'Gigas'), 'giant is gigas')
truthy(not family.is_family_member("Gigas's Guard", 'Gigas'), 'possessive gigas is excluded')
truthy(family.is_family_member('Goblin Tinkerer', 'Goblin'), 'goblin member')
truthy(not family.is_family_member("Goblin's Mug", 'Goblin'), 'goblin possessive excluded')
eq(family.extract_family_type('Members of the Gigas Family'), 'Gigas', 'family extract')

eq(match.kind({ name = 'Donjon Bats', match_type = 'exact' }, 'Donjon Bat'), 'added s', 'bat plural')
eq(match.kind({ name = 'Leeches', match_type = 'exact' }, 'Leech'), 'added es', 'leech plural')
eq(match.kind({ name = 'Damselflies', match_type = 'exact' }, 'Damselfly'), 'y to ies', 'fly plural')
eq(match.kind({ name = 'Donjon Bats', match_type = 'exact' }, '123Donjon Bat'), 'added s', 'leading marker stripped')
eq(match.kind({ name = 'Members of the Gigas Family', match_type = 'family' }, 'Giant Guard'), 'family Gigas', 'family kind')
eq(match.kind({ name = 'Members of the Gigas Family', match_type = 'exact' }, 'Giant Guard'), nil, 'exact row skips family')
eq(match.kind({ name = 'Members of the Gigas Family', match_type = 'family' }, 'Donjon Bat'), nil, 'family row skips other mobs')
local row, index = match.find({
    { name = 'Donjon Bats', match_type = 'exact' },
    { name = 'Members of the Gigas Family', match_type = 'family' },
}, 'Giant Guard')
eq(index, 2, 'find returns the family row')
eq(row.name, 'Members of the Gigas Family', 'find returns the enemy')
eq(match.kind({ name = 'Leeches' }, 'Leech'), 'added es', 'legacy plural')
eq(match.kind({ name = 'Members of the Goblin Family' }, "Goblin's Mug"), nil, 'legacy exclusion')

local real_gold = loadfile('R:\\CatsEyeXI\\catseyexi-client\\Vanacore\\config\\addons\\Goldilox-UI\\Seekey_33748\\settings.lua')
local real_aman = loadfile('R:\\CatsEyeXI\\catseyexi-client\\Vanacore\\config\\addons\\AMANTracker\\Seekey_33748\\settings.lua')
if real_gold and real_aman then
    local gold = real_gold()
    local aman = real_aman()
    eq(gold.dailies.Mistrix.item, 'oak cudgel', 'real mistrix item')
    eq(gold.dailies.Saltlix.target, 'Numbing Norman', 'real saltlix')
    eq(gold.palalumin_quests['Item request'].items, 'Phuabo Organ x10, Xzomit Organ x5, Yovra Organ x1', 'real item list')
    eq(gold.version, 1, 'real daily version')
    eq(aman.is_active, true, 'real regime active')
    eq(aman.enemies[1].name, 'Donjon Bats', 'real bats')
    eq(aman.enemies[2].name, 'Kabooms', 'real kabooms')
    eq(aman.target_level_range, '48~49', 'real level')
    eq(aman.training_area_zone, 'Garlaige Citadel', 'real area')
end

local tracker = require('Tracker')
local dailies = require('lib.dailies')
local regime = require('lib.regime')
local ui = require('lib.ui')
require('lib.packets')
handlers.load()

eq(addon.name, 'Tracker', 'addon name')
eq(addon.author, 'Seekey', 'addon author')
eq(addon.version, '1.0', 'addon version')
eq(addon.desc, 'Keeps track of dailies and AMAN targets.  Exclusively for CatsEye XI.', 'addon desc')
eq(addon.link, 'https://github.com/seekey13/Tracker', 'addon link')
eq(dailies.settings().migrated, false, 'defaults profile is not migrated')
eq(ui.show[1], true, 'window starts open')
eq(ui.opacity, nil, 'opacity slider is gone')
eq(ui.opacity_open, nil, 'opacity gear is gone')

local cfg = dailies.settings()

text_in('Fishstix : Go to Zeruhn Mines, find and open my Secret Treasure Chest!', 9 + 256, true)
eq(cfg.dailies.Fishstix, nil, 'injected chat is ignored')

world.zone = 240
text_in('Fishstix : Go to Zeruhn Mines, find and open my Secret Treasure Chest!', 9)
eq(cfg.dailies.Fishstix, nil, 'goblin talk outside Jeuno is ignored')

text_in('You sense a secret chest is far in the North direction!', 0)
eq(cfg.dailies.Fishstix, nil, 'hint before the quest does not create a row')

text_in('Daily Quest: 16 kills remain. (Crawlers in East Sarutabaruta)', 121)
eq(cfg.dailies.Murdox, nil, 'kill progress before the talk is ignored')

text_in('Fishstix : Go to Zeruhn Mines, find and open my Secret Treasure Chest!', 121)
eq(cfg.dailies.Fishstix, nil, 'mode 121 is not npc dialogue')

world.zone = 245
text_in('Fishstix : Go to Zeruhn Mines, find and open my Secret Treasure Chest!', 9)
text_in('Murdox : Go to East Sarutabaruta and kill 20 Crawlers!', 9)
text_in('Mistrix : Craft me up a signed oak cudgel and trade it to me!', 9)
text_in('Saltlix : Go to West Sarutabaruta and kill Numbing Norman!', 9)
text_in('Beetrix : Go to Gusgen Mines, get a Gusgen Clay and trade it to me!', 9)
text_in("Beetrix : Congratulations! You've completed my quest for today, here's your reward!", 9)
eq(cfg.dailies.Beetrix.status, 'complete', 'congratulations marks the daily complete')
eq(cfg.dailies.Beetrix.zone, 'Gusgen Mines', 'congratulations keeps the zone')
eq(cfg.dailies.Beetrix.item, 'Gusgen Clay', 'congratulations keeps the item')
eq(dailies.is_complete({ message = 'Congratulations! Here is your reward!' }), true, 'stored congratulations counts as complete')

-- A reload reads each row back as T{}, where a missing count is table.count.
-- His reward line must not carry that function into the settings.
cfg.dailies.Beetrix = T{
    message = 'Go to Gusgen Mines, get a Gusgen Clay and trade it to me!',
    item = 'Gusgen Clay',
    zone = 'Gusgen Mines',
}
eq(type(cfg.dailies.Beetrix.count), 'function', 'a reloaded row answers count from the table library')
local saves_before_reward = saves
text_in("Beetrix : Congratulations! You've completed my quest for today, here's your reward!", 9)
eq(rawget(cfg.dailies.Beetrix, 'count'), nil, 'the reward line carries no count the row never had')
eq(cfg.dailies.Beetrix.status, 'complete', 'the reward line completes a reloaded row')
eq(cfg.dailies.Beetrix.item, 'Gusgen Clay', "the reward line keeps a reloaded row's item")
eq(saves, saves_before_reward + 1, 'the reward line saves')

-- Talking to him again after the reward keeps the daily finished.
cfg.dailies.Beetrix = T(cfg.dailies.Beetrix)
text_in("Beetrix : You've already completed this quest today! Come back tomorrow for more.", 9)
eq(cfg.dailies.Beetrix.status, 'complete', 'already completed keeps the daily finished')
eq(cfg.dailies.Beetrix.item, 'Gusgen Clay', 'already completed keeps the item')
eq(rawget(cfg.dailies.Beetrix, 'count'), nil, 'already completed carries no table function')
eq(dailies.is_complete(T{ message = "You've already completed this quest today! Come back tomorrow for more." }), true,
    'a stored already completed line counts as complete')
eq(dailies.is_complete(T{ message = 'Go to Gusgen Mines, get a Gusgen Clay and trade it to me!' }), false,
    'a stored task line is not complete')
eq(cfg.dailies.Fishstix.zone, 'Zeruhn Mines', 'talk stores fishstix')
eq(cfg.dailies.Mistrix.item, 'oak cudgel', 'talk stores mistrix')

text_in('Daily Quest: 16 kills remain. (Crawlers in East Sarutabaruta)', 121)
eq(cfg.dailies.Murdox.remaining, '16', 'murdox remaining')
text_in('Murdox : Go to East Sarutabaruta and kill 20 Crawlers!', 9)
eq(cfg.dailies.Murdox.remaining, '16', 'second visit keeps remaining')
text_in('You sense a secret chest is FAR in the North direction!', 1)
eq(cfg.dailies.Fishstix.hint, 'Far North', 'hint lands on fishstix')

text_in('please return to Saltlix to claim your reward', 121)
eq(cfg.dailies.Saltlix.status, 'return', 'saltlix return')
text_in('Beetrix quest complete', 121)
eq(cfg.dailies.Beetrix.status, 'complete', 'beetrix complete')
text_in('Dice roll! Goldilox rolls a 12 (jackpot)', 121)
eq(cfg.goldilox_time, cfg.deadline, 'dice collects the reward')

world.zone = 34
text_in(
    '\129\159 Find flux: Completed\n\129\158 Item request: Phuabo Organ x10, Xzomit Organ x5\n\129\158 Defeat mobs: Zdei (Grand Palace of HuXzoi) 3/10',
    9
)
eq(cfg.palalumin_flagged, true, 'lumoria menu flags the day')
eq(cfg.palalumin_quests['Find flux'].completed, true, 'flux stored complete')
eq(cfg.palalumin_quests['Defeat mobs'].killed, 3, 'defeat stored')
text_in('Defeat Mobs 5/10 (Zdei in Grand Palace of HuXzoi)', 121)
eq(cfg.palalumin_quests['Defeat mobs'].killed, 5, 'system updates the kill count')

world.npcs = { [1794] = 'Palalumin', [600] = 'Junknix' }
-- A trade to anyone else, as XIIM selling to Junknix, is not his turn-in.
handlers.packet_out({ id = 0x0036, data = trade_packet(600) })
world.target = 'Palalumin'
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'a trade to another npc leaves the item request open')
handlers.packet_out({ id = 0x0036, data = trade_packet(1794) })
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, true, 'trade completes the item request')
eq(cfg.palalumin_quests['Defeat mobs'].completed, nil, 'kills short of the total stay open')

-- His line for the kills, with an old trade elsewhere, leaves the items open.
cfg.palalumin_quests['Defeat mobs'].killed = 10
cfg.palalumin_quests['Item request'].completed = nil
handlers.packet_out({ id = 0x0036, data = trade_packet(600) })
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Defeat mobs'].completed, true, 'his line completes satisfied kills')
eq(cfg.palalumin_quests['Item request'].completed, nil, 'his line for the kills leaves the items open')

cfg.palalumin_quests['Defeat mobs'].completed = nil
handlers.packet_out({ id = 0x0036, data = trade_packet(1794) })
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Defeat mobs'].completed, true, 'satisfied kills complete')
eq(cfg.palalumin_quests['Item request'].completed, true, 'same turn-in completes the items')

-- A later trade elsewhere ends his window, and a blocked trade never opens it.
cfg.palalumin_quests['Item request'].completed = nil
handlers.packet_out({ id = 0x0036, data = trade_packet(1794) })
handlers.packet_out({ id = 0x0036, data = trade_packet(600) })
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'a later trade elsewhere ends his window')
handlers.packet_out({ id = 0x0036, data = trade_packet(1794), blocked = true })
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'a blocked trade to him is not a turn-in')
cfg.palalumin_quests['Item request'].completed = true
world.npcs = nil

cfg.palalumin_quests['Find flux'].completed = nil
world.target = 'Lumorian Flux'
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Find flux'].completed, true, 'flux target completes find flux')

world.zone = 33
cfg.palalumin_quests['Find flux'] = { completed = true, zone = 'Keep', message = 'Keep' }
text_in('\129\158 Find flux: The Garden of RuHmet', 9)
eq(cfg.palalumin_quests['Find flux'].zone, 'Keep', 'reopen does not rewrite the row')
eq(cfg.palalumin_flagged, true, 'reopen still counts as the menu')

local aether_line = 'Aether Traveler : Yes... This week I require three dragon bones. '
    .. 'Bring them to me and you shall have the fragments.'
world.zone = 245
text_in(aether_line, 9)
eq(cfg.aether, nil, 'the aether traveler is heard only in Port Jeuno')
world.zone = 246
text_in(aether_line, 121)
eq(cfg.aether, nil, 'his request is npc dialogue')
text_in(aether_line, 9)
eq(cfg.aether.item, 'Dragon Bone', 'an item the client does not know is kept singular')
local week_end = cfg.aether.deadline
local jst = os.date('!*t', week_end + 32400)
eq(jst.wday, 2, 'his week ends on a Monday in Japan')
eq(jst.hour + jst.min + jst.sec, 0, 'his week ends at midnight in Japan')
truthy(week_end > os.time() and week_end <= os.time() + 7 * 86400, 'his week ends within seven days')
cfg.aether.completed = true
text_in(aether_line, 9)
eq(cfg.aether.completed, true, 'hearing the same special again leaves it done')
text_in('Aether Traveler : Yes... This week I require three bat wings. Bring them to me and you shall have the fragments.', 9)
eq(cfg.aether.item, 'Bat Wing', 'a new item replaces the request')
eq(cfg.aether.completed, nil, 'a new item is open')
world.zone = 33

cfg.palalumin_quests['Defeat mobs'].completed = nil
cfg.palalumin_quests['Defeat mobs'].killed = 3
cfg.palalumin_quests['Defeat mobs'].total = 10
lines = {}
dailies.report()
truthy(printed('Secret chest at Zeruhn Mines'), 'report fishstix')
truthy(printed('Kill 16 more Crawlers at East Sarutabaruta (20 total)'), 'report murdox')
truthy(printed('Trade a signed oak cudgel'), 'report mistrix')
truthy(printed('Return to Saltlix.'), 'report saltlix')
truthy(printed('Beetrix: '), 'report beetrix')
truthy(printed('Complete!'), 'report complete')
truthy(printed('Goldilox: '), 'report reward')
truthy(printed('Kill 7 more Zdei at Grand Palace of HuXzoi (10 total)'), 'report pala')
truthy(printed('Aether Traveler: Trade Bat Wing x3'), 'report aether')
cfg.aether.completed = true
lines = {}
dailies.report()
eq(printed('Aether Traveler'), false, 'a finished request is not reported')
cfg.aether = nil

local prompt = "A tome has been placed here by the Adventurers' Mutual Aid Network (A.M.A.N.)"
text_in('Training regime canceled.', 121)
eq(regime.view().is_active, false, 'cancel does nothing before a regime exists')
text_in('The information on this page instructs you to defeat the following:', 121)
eq(regime.view().is_parsing, false, 'the page is ignored until the tome prompt')
text_in(prompt, 121)
eq(regime.view().is_active, true, 'tome prompt arms tracking')
text_in('The information on this page instructs you to defeat the following:', 121)
eq(regime.view().is_parsing, true, 'page starts parsing')
eq(regime.view().is_active, true, 'parsing keeps the regime armed')
eq(cfg.is_active, false, 'the saved regime stays clear until confirm')
text_in('5 Donjon Bats. 2 Kabooms. 3 Members of the Gigas Family.', 121)
text_in('9 Should Not Appear.', 121)
text_in('Target level range: 48~49.', 121)
text_in('Training area: Garlaige Citadel.', 121)
eq(#regime.view().enemies, 3, 'only the first enemy line is kept')
eq(regime.view().enemies[2].name, 'Kabooms', 'second target')
eq(regime.view().is_parsing, false, 'level ends parsing')
eq(regime.view().target_level_range, '48~49', 'level stored')
eq(regime.view().training_area_zone, 'Garlaige Citadel', 'zone stored')
ui.show[1] = false
local confirm_lines = 0
for _, line in ipairs(lines) do
    if line:find('Training regime confirmed!', 1, true) then
        confirm_lines = confirm_lines + 1
    end
end
text_in('New training regime registered!', 121)
local confirm_after = 0
for _, line in ipairs(lines) do
    if line:find('Training regime confirmed!', 1, true) then
        confirm_after = confirm_after + 1
    end
end
eq(cfg.is_active, true, 'confirm saves the regime')
eq(ui.show[1], true, 'confirm opens the window')
eq(confirm_after - confirm_lines, 1, 'confirm is printed once')

regime.on_defeat('Somebody Else')
regime.on_progress(9)
eq(regime.view().enemies[1].killed, 0, 'untracked death takes no progress')
regime.on_defeat('Donjon Bat')
regime.view().pending[1].at = os.time() - 10
regime.on_defeat('Kaboom')
regime.on_progress(2)
eq(regime.view().enemies[1].killed, 0, 'stale death is dropped')
eq(regime.view().enemies[2].killed, 2, 'fresh death takes the absolute count')
regime.on_defeat('Giant Guard')
regime.on_progress(1)
eq(regime.view().enemies[3].killed, 1, 'family death takes the next count')
regime.on_reset()
eq(regime.view().enemies[2].killed, 0, 'reset zeroes every row')
eq(#regime.view().pending, 0, 'reset drops the queue')
regime.on_complete()
eq(regime.view().is_active, true, 'completion leaves the regime on screen')
truthy(regime.in_area(), 'in the training zone')
world.zone_name = 'Batallia Downs'
eq(regime.in_area(), false, 'outside the training zone')
world.zone_name = nil
truthy(regime.in_area(), 'unknown zone still records')
world.zone_name = 'Garlaige Citadel'

lines = {}
command({ '/tracker', 'test', 'Giant', 'Guard' })
truthy(printed('match: family Gigas'), 'test command family')
truthy(printed('no match'), 'test command misses the bats')
local usage = command({ '/at', 'test' })
eq(usage.blocked, true, '/at is blocked')
truthy(printed('Usage: /tracker test'), 'test usage')

command({ '/tracker' })
truthy(printed('Hold Shift to drag'), 'help mentions shift')
truthy(printed('fades until the mouse'), 'help mentions the hover fade')

lines = {}
local echoed = command({ '/echo', 'hi' })
eq(echoed.blocked, false, 'other commands pass through')
local gold = command({ '/goldilox' })
eq(gold.blocked, true, '/goldilox is handled')
truthy(printed('Fishstix:'), 'goldilox prints status')
command({ '/dailies', 'ui' })
eq(ui.show[1], false, '/dailies ui closes')
command({ '/goldilox', 'ui' })
eq(ui.show[1], true, '/goldilox ui opens')

handlers.key({ wparam = 0x11, lparam = 0 })
eq(ui.shift_held, false, 'other keys do not drag')
handlers.key({ wparam = 0x10, lparam = 0 })
eq(ui.shift_held, true, 'shift down drags')
handlers.key({ wparam = 0x10, lparam = bit.lshift(0x8000, 0x10) })
eq(ui.shift_held, false, 'shift up stops dragging')

local layout_root = (os.getenv('TEMP') or '.') .. '\\tracker-layout-test'
os.execute('rmdir /s /q "' .. layout_root .. '" >nul 2>&1')
mkdir(layout_root)
mkdir(layout_root .. '\\config')
write_file(layout_root .. '\\config\\imgui.ini', '[Window][Tracker]\nPos=12,34\n')
local layout_calls = {}
vana = {
    layout = {
        set = function(window, x, y, scale)
            layout_calls[#layout_calls + 1] = { window, x, y, scale }
        end,
    },
    paths = { install = layout_root },
}

local function render(target)
    buttons, texts, drawn = {}, {}, {}
    style_colors, dummies, rects = {}, {}, {}
    title_alpha = nil
    slider_id, slider_range, circles = nil, nil, 0
    world.trade_color = nil
    tips, tooltip_depth = {}, 0
    sequence = {}
    font_calls, faces, scale_calls, stray_scale = {}, {}, 0, 0
    local ok, err = xpcall((target or ui).render, debug.traceback)
    if not ok then
        fail('render\n' .. tostring(err))
    end
end

local function scaled(n)
    local s = math.max(0.75, math.min(1.6, 1440 / 1440)) * 1.1
    return math.floor(n * s + 0.5)
end

local function is_face(font, file)
    return type(font) == 'table' and tostring(font.file):lower():sub(-#file - 1) == '\\' .. file
end

local function sized_pushes()
    local n = 0
    for _, call in ipairs(font_calls) do
        if call[2] ~= nil then
            n = n + 1
        end
    end
    return n
end

local function count_gaps(size)
    local gap = size or scaled(12)
    local n = 0
    for _, size in ipairs(dummies) do
        if size[1] == 0 and size[2] == gap then
            n = n + 1
        end
    end
    return n
end

local function has_solid_fill()
    for _, col in ipairs(rects) do
        if type(col) == 'number' and math.floor(col / 16777216) == 255 then
            return true
        end
    end
    return false
end

local function bg_rect(alpha)
    local r, g, b = 0x16, 0x18, 0x22
    return ((alpha * 256 + b) * 256 + g) * 256 + r
end

local function has_rect(col)
    for _, painted in ipairs(rects) do
        if painted == col then
            return true
        end
    end
    return false
end

local function count_rect(col)
    local n = 0
    for _, painted in ipairs(rects) do
        if painted == col then
            n = n + 1
        end
    end
    return n
end

-- #E8B45C at alpha 0..255, as the draw list takes it.
local function amber_rect(alpha)
    local r, g, b = 0xE8, 0xB4, 0x5C
    return ((alpha * 256 + b) * 256 + g) * 256 + r
end

-- True when col is among the rects painted just before the named text or
-- button, with nothing else drawn between them.
local function laid_under(col, kind, value)
    for i, event in ipairs(sequence) do
        if event[1] == kind and event[2] == value then
            for j = i - 1, 1, -1 do
                if sequence[j][1] ~= 'rect' then
                    return false
                end
                if sequence[j][2] == col then
                    return true
                end
            end
            return false
        end
    end
    return false
end

world.level = 0
ui.show[1] = true
began = 0
render()
eq(began, 0, 'loading skips the window')
eq(#layout_calls, 1, 'layout registers once')
eq(layout_calls[1][1], 'Tracker', 'layout window')
eq(layout_calls[1][2], 12, 'layout x from imgui.ini')
eq(layout_calls[1][3], 34, 'layout y from imgui.ini')
eq(layout_calls[1][4], 1, 'layout scale stays 1')

world.level = 75
cfg.dailies = {}
cfg.palalumin_quests = {}
cfg.palalumin_flagged = false
regime.clear()
began = 0
render()
eq(began, 0, 'an empty day draws nothing')

-- A saved row is a T{}, whose missing count is table.count. A Murdox row
-- filled by "kills remain" alone has no count.
cfg.dailies = {
    Murdox = T{ remaining = '5', target = 'Crawlers', zone = 'East Sarutabaruta', message = 'Kill Crawlers.' },
}
render()
eq(has_drawn('-5/0'), false, 'a reloaded murdox row without a count draws no meter')
eq(dailies.goblin_line('Murdox', cfg.dailies.Murdox), 'Kill Crawlers.', 'its chat line falls back to the message')
cfg.dailies = {}

cfg.dailies = {
    Fishstix = { zone = 'Zeruhn Mines', hint = 'Far North' },
    Murdox = { count = '20', remaining = '16', target = 'Crawlers', zone = 'East Sarutabaruta' },
    Mistrix = { item = 'oak cudgel' },
    Saltlix = { target = 'Numbing Norman', zone = 'West Sarutabaruta', status = 'return' },
    Beetrix = { message = "Congratulations! You've completed my quest for today, here's your reward!" },
}
cfg.goldilox_time = nil
cfg.palalumin_flagged = true
cfg.palalumin_quests = {
    ['Find flux'] = { zone = 'The Garden of RuHmet', message = 'The Garden of RuHmet' },
    ['Item request'] = { items = 'Phuabo Organ x10, Xzomit Organ x5', message = 'Phuabo Organ x10, Xzomit Organ x5' },
    ['Defeat mobs'] = { target = 'Zdei', zone = 'Grand Palace of HuXzoi', killed = 3, total = 10 },
}
regime.bind({
    is_active = true,
    enemies = {
        { name = 'Donjon Bats', total = 5, killed = 1, match_type = 'exact' },
        { name = 'Members of the Gigas Family', total = 3, killed = 0, match_type = 'family' },
    },
    target_level_range = '48~49',
    training_area_zone = 'Garlaige Citadel',
})
render()
local goblin_i = button_at('##fold.Goblin Dailies')
local pala_i = button_at('##fold.Palalumin Quests')
local aman_i = button_at('##fold.AMAN Targets')
local close_i = button_at('##tracker.close')
local cog_i = button_at('##tracker.cog')
truthy(close_i ~= nil, 'close mark is still there')
truthy(cog_i and close_i and cog_i < close_i, 'the cog is left of the close mark')
eq(circles, 2, 'the cog is a body and its hole')
eq(slider_id, nil, 'the scale slider starts closed')
truthy(goblin_i and pala_i and aman_i and goblin_i < pala_i and pala_i < aman_i, 'section order')
eq(has_text('Beetrix: Complete!'), false, 'a finished goblin stays off the panel')
truthy(has_text('Secret chest at '), 'an open goblin stays')
cfg.goldilox_time = cfg.deadline
render()
eq(has_drawn('Goldilox: Complete!'), false, 'a collected reward stays off the panel')
eq(has_text('Goldilox: Reward not collected.'), false, 'a collected reward is not pending')
truthy(has_text('Secret chest at '), 'open goblins stay when the reward is in')
local tints_without = count_rect(amber_rect(31))
local accents_without = count_rect(amber_rect(255))
cfg.goldilox_time = nil
render()
truthy(has_text('Training in'), 'regime line')
truthy(has_text('Lv 48~49'), 'level line')
truthy(has_text('Goldilox: Reward not collected.'), 'reward notice')
eq(faces['Goldilox: Reward not collected.'][2], faces['Secret chest at '][2], 'the reward notice is row-sized')
eq(count_rect(amber_rect(31)), tints_without + 1, 'the reward notice keeps its gold tint')
eq(count_rect(amber_rect(255)), accents_without + 1, 'the reward notice keeps its left accent')
truthy(has_drawn('Tracker'), 'title')
eq(#layout_calls, 1, 'layout is not registered again')
eq(count_gaps(), 2, 'a gap sits between each section')
eq(style_colors[3][4], 0, 'the frame starts clear')
eq(title_alpha, 0, 'the title starts clear')
truthy(has_solid_fill(), 'section wells stay solid while the frame is clear')
truthy(is_face(faces['Secret chest at '][1], 'segoeui.ttf'), 'row text is Segoe UI')
truthy(is_face(faces['Tracker'][1], 'seguisb.ttf'), 'the title is Segoe UI Semibold')
truthy(#font_calls > 0 and sized_pushes() == #font_calls, '1.92 pushes every face with its size')
eq(scale_calls, 0, '1.92 leaves the window font scale alone')
eq(#font_stack, 0, 'every font push is popped')

local clock = os.clock() + 5
os.clock = function()
    return clock
end
ui.shift_held = true
world.hover = true
render()
eq(style_colors[3][4], 0, 'the fade waits one frame')
clock = clock + 1
render()
eq(style_colors[3][4], 1, 'hover brings the frame back')
eq(title_alpha, 255, 'hover brings the title back')
ui.shift_held = false
world.hover = false
clock = clock + 1
render()
eq(style_colors[3][4], 1, 'the fade-out waits one frame')
clock = clock + 1
render()
eq(style_colors[3][4], 0, 'leaving the window fades the frame')
eq(title_alpha, 0, 'leaving the window fades the title')
truthy(has_solid_fill(), 'section wells stay solid after the fade')

click_id = '##fold.Goblin Dailies'
render()
eq(has_text('Secret chest at '), false, 'a collapsed section hides its rows')
truthy(has_rect(bg_rect(0)), 'a collapsed header fades with the frame')
truthy(has_rect(bg_rect(255)), 'an open section stays opaque while another is collapsed')
click_id = '##fold.Goblin Dailies'
render()
truthy(has_text('Secret chest at '), 'expanding the section shows its rows')
eq(has_rect(bg_rect(0)), false, 'an open header stays opaque off the window')

-- The cog opens the scale slider. A drag moves the saved value at once. The
-- window takes it up, and it is saved, once the slider is let go.
local function count_rect(col)
    local n = 0
    for _, painted in ipairs(rects) do
        if painted == col then
            n = n + 1
        end
    end
    return n
end

eq(cfg.scale, 1, 'scale defaults to 1x')
eq(ui.scale(), 1, 'the window starts at 1x')
local opaque_grounds = count_rect(bg_rect(255))
click_id = '##tracker.cog'
render()
eq(ui.scale_open, true, 'the cog opens the scale slider')
eq(count_rect(bg_rect(255)), opaque_grounds + 1, 'the scale row stays opaque while the frame is clear')
eq(slider_id, '##tracker.scale', 'the scale slider shows once the cog opens it')
eq(slider_range and slider_range[1], 0.5, 'the scale slider starts at 0.5x')
eq(slider_range and slider_range[2], 2, 'the scale slider ends at 2x')
-- The mirror's three settings sit under the scale row. A click sets and saves.
local mirror_cfg = cfg.mirror
truthy(has_text('Mirror'), 'the cog shows the mirror row')
truthy(button_at('##mirror.off') and button_at('##mirror.leader') and button_at('##mirror.follower'),
    'the mirror row offers off, leader, and follower')
eq(mirror_cfg.enabled, false, 'the mirror row starts on off')
local mirror_saves = saves
click_id = '##mirror.follower'
render()
eq(mirror_cfg.enabled, true, 'clicking Follower turns the mirror on')
eq(mirror_cfg.role, 'follower', 'and sets the role')
eq(saves, mirror_saves + 1, 'and saves it')
click_id = '##mirror.follower'
render()
eq(saves, mirror_saves + 1, 'clicking the lit setting saves nothing')
click_id = '##mirror.leader'
render()
eq(mirror_cfg.role, 'leader', 'clicking Leader sets the role')
eq(mirror_cfg.enabled, true, 'and leaves the mirror on')
click_id = '##mirror.off'
render()
eq(mirror_cfg.enabled, false, 'clicking Off turns the mirror off')
eq(mirror_cfg.role, 'leader', 'and keeps the role')

local saves_before = saves
world.slider_held = true
slider_mode = 2
render()
eq(cfg.scale, 2, 'a drag sets the scale')
eq(saves, saves_before, 'a drag does not save')
render()
eq(count_gaps(), 2, 'the window keeps its size while the slider is held')
world.slider_held = false
slider_mode = 'idle'
render()
eq(saves, saves_before + 1, 'letting go saves the scale')
render()
eq(count_gaps(math.floor(12 * 1.1 * 2 + 0.5)), 2, 'letting go takes the new scale up')
truthy(ui.set_scale(9), 'set_scale takes a number')
eq(cfg.scale, 2, 'scale stops at 2x')
ui.set_scale(0.1)
eq(cfg.scale, 0.5, 'scale stops at 0.5x')
ui.set_scale(1.234)
eq(cfg.scale, 1.23, 'scale keeps hundredths')
eq(ui.set_scale('big'), false, 'a word is not a scale')
cfg.scale = 7
eq(ui.scale(), 2, 'a saved scale past 2x reads as 2x')
cfg.scale = 'x'
eq(ui.scale(), 1, 'a bad saved scale reads as 1x')
cfg.scale = 1
click_id = '##tracker.cog'
render()
eq(ui.scale_open, false, 'the cog closes the scale slider')
eq(slider_id, nil, 'a closed scale slider is not drawn')
eq(count_gaps(), 2, 'the window is back at 1x')
click_id = '##tracker.cog'
render()
click_id = '##tracker.close'
render()
eq(ui.show[1], false, 'the x closes the window')
eq(ui.scale_open, false, 'the x closes the scale slider too')
ui.show[1] = true

world.hover_items = true
render()
eq(tooltip_depth, 0, 'every tooltip closes before the window ends')
local zone_tip = false
for _, tip in ipairs(tips) do
    if tip == 'Open FFXI Wiki: Garlaige Citadel' then
        zone_tip = true
    end
end
truthy(zone_tip, 'a hovered link shows its tooltip')
world.hover_items = false

-- ImGui before 1.92 draws a face only at its bake size, so the window font
-- scale sizes it. This is how Chains draws Segoe there.
package.loaded['lib.ui'] = nil
IMGUI_VERSION_NUM = 18000
local old_ui = require('lib.ui')
IMGUI_VERSION_NUM = 19223
package.loaded['lib.ui'] = ui
old_ui._layout_set = true
old_ui.bake()
old_ui.show[1] = true
render(old_ui)
render(old_ui)
local body_scale = scaled(16) / 18
truthy(is_face(faces['Secret chest at '][1], 'segoeui.ttf'), 'before 1.92 row text is Segoe UI')
eq(faces['Secret chest at '][2], body_scale, 'before 1.92 the window font scale sizes row text')
truthy(is_face(faces['Tracker'][1], 'seguisb.ttf'), 'before 1.92 the title is Segoe UI Semibold')
eq(faces['Tracker'][2], body_scale, 'before 1.92 the title is sized by the window font scale')
truthy(#font_calls > 0, 'before 1.92 faces are pushed')
eq(sized_pushes(), 0, 'before 1.92 a face goes on without a size')
eq(stray_scale, 0, 'before 1.92 the font scale is only set inside a window')
eq(#font_stack, 0, 'before 1.92 every font push is popped')
eq(window_scales.main, body_scale, 'before 1.92 the panel ends on its body scale')
world.hover_items = true
render(old_ui)
world.hover_items = false
local tip_face = faces['Open FFXI Wiki: Garlaige Citadel']
truthy(tip_face and is_face(tip_face[1], 'segoeui.ttf'), 'before 1.92 a tooltip is Segoe UI')
eq(tip_face and tip_face[2], scaled(14) / 18, 'before 1.92 the tooltip window font scale sizes it')
eq(window_scales.tooltip, 1, 'the shared tooltip window goes back to scale 1')
eq(faces['Secret chest at '][2], body_scale, 'a tooltip leaves the panel on its body scale')

-- Without segoeui.ttf nothing is baked, so the stock face takes the slider.
package.loaded['lib.ui'] = nil
IMGUI_VERSION_NUM = 18000
local bare_ui = require('lib.ui')
IMGUI_VERSION_NUM = 19223
package.loaded['lib.ui'] = ui
bare_ui._layout_set = true
bare_ui.show[1] = true
render(bare_ui)
eq(window_scales.main, 1, 'without Segoe before 1.92 the stock face is at 1x')
cfg.scale = 2
render(bare_ui)
eq(window_scales.main, 2, 'without Segoe before 1.92 the slider scales the stock face')
eq(sized_pushes(), 0, 'without Segoe before 1.92 no face is pushed with a size')
cfg.scale = 1

-- Stock Ashita's ImGui binds no draw-list channels.
local channels_split = draw_list.ChannelsSplit
draw_list.ChannelsSplit = nil
render()
render()
local well = ((255 * 256 + 0x17) * 256 + 0x10) * 256 + 0x0E
truthy(laid_under(bg_rect(255), 'button', '##fold.AMAN Targets'), 'without channels the section ground goes down first')
truthy(laid_under(well, 'text', 'Donjon Bats'), 'without channels a row well goes under its text')
truthy(laid_under(well, 'text', 'Secret chest at '), 'without channels a static row well goes under its text')
world.hover = true
clock = clock + 1
render()
clock = clock + 1
render()
truthy(laid_under(bg_rect(255), 'button', '##fold.AMAN Targets'), 'without channels the section ground stays opaque on hover')
world.hover = false
clock = clock + 1
render()
clock = clock + 1
render()
ui.scale_open = true
render()
render()
truthy(laid_under(bg_rect(255), 'text', 'Scale'), 'without channels the scale row ground stays opaque')
ui.scale_open = false
draw_list.ChannelsSplit = channels_split

cfg.opacity = 40
cfg.deadline = 0
cfg.version = 1
cfg.aether = { item = 'Bat Wing', deadline = os.time() + 3600 }
local enemy_table = regime.view().enemies
truthy(dailies.roll_day(), 'a new day rolls')
eq(cfg.opacity, 40, 'day roll keeps opacity')
eq(regime.view().is_active, true, 'day roll keeps the regime')
eq(regime.view().enemies, enemy_table, 'day roll keeps the enemy table')
eq(cfg.dailies.Fishstix, nil, 'day roll clears goblins')
eq(cfg.palalumin_flagged, false, 'day roll clears palalumin')
eq(cfg.aether and cfg.aether.item, 'Bat Wing', 'day roll keeps the aether request')
cfg.aether.deadline = os.time()
dailies.roll_day()
eq(cfg.aether, nil, 'the end of his week drops the request')
cfg.version = 2
cfg.dailies.Fishstix = { zone = 'X' }
cfg.opacity = 40
truthy(dailies.roll_day(), 'version mismatch rolls dailies')
eq(cfg.version, 1, 'version returns to 1')
eq(cfg.dailies.Fishstix, nil, 'version mismatch clears dailies')
eq(cfg.opacity, 40, 'version mismatch keeps opacity')
eq(regime.view().is_active, true, 'version mismatch keeps the regime')

command({ '/tracker', 'clear' })
eq(regime.view().is_active, false, 'clear drops the regime')
eq(#regime.view().enemies, 0, 'clear drops enemies')
truthy(printed('Training data cleared'), 'clear notice')

ui.show[1] = true
cfg.palalumin_flagged = false
began = 0
render()
eq(began, 0, 'a finished day draws nothing')

-- Magian trials. The line gives what is left. Trial 1010 is in the server's
-- list with 200 objectives. A trial not in the list takes one past the first
-- line heard.
eq(#trials.list(), 0, 'no trial starts tracked')
text_in('Trial 1010: 155 objectives remain.', 0)
eq(#trials.list(), 1, 'a trial line adds its trial')
eq(trials.list()[1].number, 1010, 'the row keeps the trial number')
eq(trials.list()[1].remaining, 155, 'the row keeps what is left')
eq(trials.list()[1].total, 200, 'a listed trial takes its total from the list')

-- Another character whose file has no trials yet starts with none of these.
local first_profile = loaded
settings.load(last_defaults)
eq(#trials.list(), 0, 'another character does not see these trials')
for _, fn in ipairs(listeners) do
    fn(first_profile)
end
loaded = first_profile
eq(#trials.list(), 1, 'the first character keeps its trial')

began = 0
render()
eq(began, 1, 'a trial alone opens the panel')
truthy(button_at('##fold.Trial'), 'trials sit under a Trial header')
truthy(has_text('Trial-1010'), 'the row names the trial')
truthy(has_text('45/200'), 'the row counts objectives done of the total')
text_in('\31\121Trial 1010: 154 objectives remain.', 0)
eq(trials.list()[1].remaining, 154, 'a color byte ahead of the line')
eq(trials.list()[1].total, 200, 'a later line keeps the total')
command({ '/tracker', 'trial', '1010', '500' })
eq(trials.list()[1].total, 500, 'the command sets the total')
render()
truthy(has_text('346/500'), 'the set total counts from what is left')
lines = {}
command({ '/tracker', 'trial', '1010', '100' })
eq(trials.list()[1].total, 500, 'a total below what is left is refused')
truthy(printed('more than 100 objectives left'), 'the refusal says why')
command({ '/tracker', 'trial', 'abc' })
truthy(printed('Usage: /tracker trial <number> <total>'), 'trial usage')
for _, odd in ipairs({ 'inf', '1e3', '0x10', '-5', '0' }) do
    lines = {}
    command({ '/tracker', 'trial', '1010', odd })
    truthy(printed('Usage: /tracker trial <number> <total>'), 'a total of ' .. odd .. ' is refused')
end
eq(trials.list()[1].total, 500, 'a refused total leaves the total')
text_in('[11:21:20] Trial 2020: 1 objective remains.', 0)
text_in('(Seekey) Trial 3030: 5 objectives remain.', 0)
eq(#trials.list(), 2, 'a second trial is its own row, and typed chat is not one')
eq(trials.list()[2].number, 2020, 'trials keep the order first heard')
eq(trials.list()[2].total, 2, 'a trial not in the list takes one past the first line heard')

-- A saved row reads back as T{}. The completion line must not carry a table
-- function into the settings.
cfg.trials[2] = T{ number = 2020, remaining = 1, total = 2 }
text_in('You have completed Trial 2020.\7Report your success to a Magian Moogle.', 0)
eq(cfg.trials[2].completed, true, 'the completion line finishes the trial')
render()
truthy(has_text('2/2'), 'a finished trial counts every objective')
truthy(has_drawn('Report to a Magian Moogle'), 'a finished trial asks for the report')
lines = {}
command({ '/tracker', 'trial' })
truthy(printed('Trial-1010: 346/500'), 'the trial command prints progress')
truthy(printed('Trial-2020: Complete! Report to a Magian Moogle.'), 'the trial command prints a finished trial')

-- Reporting is a trade to a Magian Moogle, then its "Obtained: <reward>.".
-- The reward names the trial. Trials 2 and 3 both give a Renegade.
world.items = { [19333] = 'Renegade' }
text_in('You have completed Trial 2.', 0)
text_in('You have completed Trial 3.', 0)
eq(trials.list()[3].total, 3, 'a listed trial finished unheard takes its total')
render()
truthy(has_text('3/3'), 'a listed trial finished unheard counts every objective')
world.npcs = { [600] = 'Junknix', [700] = 'Magian Moogle' }
handlers.packet_out({ id = 0x0036, data = trade_packet(700) })
eq(#trials.list(), 4, 'the trade alone reports nothing')
handlers.packet_out({ id = 0x0036, data = trade_packet(600) })
text_in('Obtained: Renegade.', 0)
eq(#trials.list(), 4, 'a trade to another npc after the moogle ends the report')
handlers.packet_out({ id = 0x0036, data = trade_packet(700), blocked = true })
text_in('Obtained: Renegade.', 0)
eq(#trials.list(), 4, 'a blocked trade to the moogle reports nothing')
handlers.packet_out({ id = 0x0036, data = trade_packet(700) })
clock = clock + 11
text_in('Obtained: Renegade.', 0)
eq(#trials.list(), 4, 'a reward long after the trade reports nothing')
handlers.packet_out({ id = 0x0036, data = trade_packet(700) })
text_in('Obtained: Renegade.', 0)
eq(#trials.list(), 3, 'the reward reports a finished trial')
eq(trials.list()[3].number, 3, 'one reward reports one trial')
eq(trials.list()[2].number, 2020, 'a finished trial with no known reward stays for a listed one')
eq(trials.list()[1].number, 1010, 'a trial under way stays through the report')
text_in('Obtained: Renegade.', 0)
eq(#trials.list(), 3, 'the report ends the window')
handlers.packet_out({ id = 0x0036, data = trade_packet(700) })
text_in('Obtained: Bronze Sword.', 0)
eq(#trials.list(), 2, 'a reward no listed trial gives reports a trial not in the list')
eq(trials.list()[2].number, 3, 'the listed trial waits for its own reward')
-- The moogle's menus can outlast the window. The event holds it open.
handlers.packet_out({ id = 0x0036, data = trade_packet(700) })
world.in_event = true
for _ = 1, 3 do
    clock = clock + 8
    trials.update()
end
world.in_event = false
trials.update()
clock = clock + 2
text_in('Obtained: Renegade.', 0)
eq(#trials.list(), 1, 'a long moogle event holds the report open')
eq(trials.list()[1].number, 1010, 'only the trial under way is left')
world.npcs = nil

text_in('You have completed Trial 1010.', 0)
text_in('Trial 1010: 9 objectives remain.', 0)
eq(#trials.list(), 1, 'a finished number heard again is one row')
eq(trials.list()[1].completed, nil, 'a finished number heard again is under way')
eq(trials.list()[1].total, 200, 'a finished number heard again starts over at its total')

command({ '/tracker', 'trial', '4040', '50' })
eq(trials.list()[2].total, 50, 'a total can be set before the first line')
text_in('Trial 4040: 49 objectives remain.', 0)
eq(trials.list()[2].total, 50, 'the first line keeps a total already set')

cfg.deadline = 0
dailies.roll_day()
eq(#trials.list(), 2, 'trials do not roll with the day')

lines = {}
command({ '/tracker', 'trial', 'clear', '4040' })
truthy(printed('Trial-4040 cleared.'), 'clear drops one trial')
eq(#trials.list(), 1, 'one trial is left')
command({ '/tracker', 'trial', 'clear', '42' })
truthy(printed('No trial 42 is tracked.'), 'clearing an unknown trial says so')
command({ '/tracker', 'trial', 'clear' })
truthy(printed('Trials cleared.'), 'clear drops every trial')
eq(#trials.list(), 0, 'no trial is left')
began = 0
render()
eq(began, 0, 'no trials draws nothing')

os.execute('rmdir /s /q "' .. layout_root .. '" >nul 2>&1')

local trade = require('lib.trade')

local function hex_to_bin(text)
    return (text:gsub('%s', ''):gsub('%x%x', function(byte)
        return string.char(tonumber(byte, 16))
    end))
end

local function packet_matches(packet, hex, why)
    local want = hex_to_bin(hex)
    eq(#packet, 64, why .. ' length')
    local got = packet:sub(5)
    local body = want:sub(5)
    eq(#got, #body, why .. ' body length')
    for i = 1, #body do
        if got:byte(i) ~= body:byte(i) then
            eq(got:byte(i), body:byte(i), string.format('%s byte 0x%02X', why, i + 3))
            return
        end
    end
    eq(true, true, why)
end

-- The bytes XIIM captured from the client's own 0x036 packets. The first four
-- are the header Ashita writes, so the body comparison starts at byte 5.
packet_matches(trade.build_trade(0x010F581D, 0x071D, {
    { slot = 0x29, count = 10 }, { slot = 0x18, count = 1 },
    { slot = 0x02, count = 9 }, { slot = 0x0A, count = 3 },
    { slot = 0x2A, count = 3 }, { slot = 0x47, count = 9 },
    { slot = 0x1D, count = 12 }, { slot = 0x13, count = 1 },
}), [[
    36 20 1C 17 1D 58 0F 01 0A 00 00 00 01 00 00 00
    09 00 00 00 03 00 00 00 03 00 00 00 09 00 00 00
    0C 00 00 00 01 00 00 00 00 00 00 00 00 00 00 00
    29 18 02 0A 2A 47 1D 13 00 00 1D 07 08 00 00 00
]], '8-entry trade')
local captured_trade = [[
    36 20 92 1A 1D 58 0F 01 01 00 00 00 01 00 00 00
    01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00
    44 3A 0D 00 00 00 00 00 00 00 1D 07 03 00 00 00
]]
packet_matches(trade.build_trade(0x010F581D, 0x071D, {
    { slot = 0x44, count = 1 }, { slot = 0x3A, count = 1 }, { slot = 0x0D, count = 1 },
}), captured_trade, '3-entry trade')
-- The recipient is read where the client's own packet keeps the npc index.
world.npcs = { [0x071D] = 'Palalumin' }
eq(trade.recipient(hex_to_bin(captured_trade)), 'Palalumin', 'recipient from a captured 0x036')
world.npcs = nil

local function read_u32(bytes, index)
    return bytes[index] + bytes[index + 1] * 256 + bytes[index + 2] * 65536 + bytes[index + 3] * 16777216
end

local function read_u16(bytes, index)
    return bytes[index] + bytes[index + 1] * 256
end

local function rgba_u32(hex)
    local r = tonumber(hex:sub(2, 3), 16)
    local g = tonumber(hex:sub(4, 5), 16)
    local b = tonumber(hex:sub(6, 7), 16)
    return ((255 * 256 + b) * 256 + g) * 256 + r
end

local slots = {
    [0] = { Id = 1001, Count = 99, Flags = 0 },
    [1] = { Id = 1001, Count = 12, Flags = 0 },
    [2] = { Id = 1002, Count = 5, Flags = 0 },
    [3] = { Id = 1003, Count = 9, Flags = 0 },
    [4] = { Id = 1001, Count = 12, Flags = 1 },
}
local max_slot = 80
-- Palalumin's spot, as mobdb shows it. The player starts on it.
local SPOT_X, SPOT_Y = -8.61, -357.43
local actors = {
    [10] = { name = 'Player', id = 1, flags = 0, dist = 0, status = 0, x = SPOT_X, y = SPOT_Y },
    [1794] = { name = 'Palalumin', id = 16918530, flags = 0x200, dist = 0.25, status = 0, x = SPOT_X, y = SPOT_Y },
}
local captured = {}
-- Entity names read. A walk of every entity reads 0x900 of them.
local reads = 0
local names = {
    [1001] = 'Phuabo Organ',
    [1002] = 'Xzomit Organ',
    [1003] = 'Yovra Organ',
}
-- Full names the client keeps as log names. GetItemByName never sees these.
local log_names = {}
local old_memory = AshitaCore.GetMemoryManager
local old_resources = AshitaCore.GetResourceManager
local old_packets = AshitaCore.GetPacketManager

AshitaCore.GetMemoryManager = function()
    return {
        GetPlayer = function()
            return { GetMainJobLevel = function() return world.level end }
        end,
        GetParty = function()
            return {
                GetMemberZone = function() return world.zone end,
                GetMemberTargetIndex = function() return 10 end,
            }
        end,
        GetTarget = function()
            return {
                GetIsSubTargetActive = function() return 0 end,
                GetTargetIndex = function() return 1 end,
            }
        end,
        GetInventory = function()
            return {
                GetContainerCountMax = function() return max_slot end,
                GetContainerItem = function(_, _, slot)
                    return slots[slot] or { Id = 0, Count = 0, Flags = 0 }
                end,
            }
        end,
        GetEntity = function()
            return {
                GetName = function(_, index)
                    reads = reads + 1
                    local actor = actors[index]
                    return actor and actor.name or ''
                end,
                GetLocalPositionX = function(_, index)
                    local actor = actors[index]
                    return actor and actor.x or 0
                end,
                GetLocalPositionY = function(_, index)
                    local actor = actors[index]
                    return actor and actor.y or 0
                end,
                GetServerId = function(_, index)
                    local actor = actors[index]
                    return actor and actor.id or 0
                end,
                GetRenderFlags0 = function(_, index)
                    local actor = actors[index]
                    return actor and actor.flags or 0
                end,
                GetDistance = function(_, index)
                    local actor = actors[index]
                    return actor and actor.dist or 10000
                end,
                GetStatus = function(_, index)
                    local actor = actors[index]
                    return actor and actor.status or 0
                end,
            }
        end,
    }
end
AshitaCore.GetResourceManager = function()
    return {
        GetString = function() return world.zone_name end,
        GetItemByName = function(_, item_name)
            if type(item_name) ~= 'string' then
                return nil
            end
            for id, item_name_known in pairs(names) do
                if item_name_known:lower() == item_name:lower() then
                    return { Id = id, Name = { item_name_known } }
                end
            end
            return nil
        end,
        GetItemById = function(_, id)
            local item_name = names[id]
            if not item_name then
                return nil
            end
            return { Id = id, Name = { item_name }, LogNameSingular = { log_names[id] or item_name:lower() } }
        end,
    }
end
AshitaCore.GetPacketManager = function()
    return {
        AddOutgoingPacket = function(_, id, data)
            captured[#captured + 1] = { id = id, data = data }
        end,
    }
end

local needs = {
    { name = 'Phuabo Organ', needed = 10 },
    { name = 'Xzomit Organ', needed = 5 },
}
local npc = actors[1794]

local function offer()
    return dailies.trade_button('Palalumin', needs)
end

clock = 100000
world.zone = 34
eq(offer(), 'ready', 'HuXzoi within 3 yalms can trade')
npc.dist = 9
eq(offer(), 'ready', '3 yalms is in range')
npc.dist = 9.01
eq(offer(), nil, 'past 3 yalms hides the button')
npc.dist = 36
eq(offer(), nil, '6 yalms is not close enough')
npc.dist = 0.25
-- Each case below waits out the one-second search, so it is the case and not
-- the wait that hides the button.
npc.flags = 0
clock = clock + 1
eq(offer(), nil, 'an unrendered Palalumin is ignored')
npc.flags = 0x200
npc.id = 0
clock = clock + 1
eq(offer(), nil, 'a Palalumin with no id is ignored')
npc.id = 16918530
local saved_name = npc.name
npc.name = 'Not Palalumin'
clock = clock + 1
eq(offer(), nil, 'a different npc is ignored')
npc.name = saved_name
clock = clock + 1
world.zone = 33
eq(offer(), nil, 'AlTaieu hides the button')
world.zone = 35
eq(offer(), nil, 'RuHmet hides the button')
world.zone = 245
eq(offer(), nil, 'Jeuno hides the button')
world.zone = 34
eq(offer(), 'ready', 'back in HuXzoi the button returns')

-- Palalumin is only looked for from his spot. Once found, his index is read
-- each frame, and a walk of every entity runs at most once a second.
local player = actors[10]
reads = 0
offer()
offer()
offer()
eq(reads, 3, 'a found Palalumin is read at his index, not searched for')
player.x = SPOT_X + 3.01
reads = 0
clock = clock + 1
eq(offer(), nil, 'past 3 yalms east of his spot hides the button')
eq(reads, 0, 'away from his spot nothing is read')
player.x = SPOT_X
player.y = SPOT_Y - 3.01
eq(offer(), nil, 'past 3 yalms south of his spot hides the button')
eq(reads, 0, 'south of his spot nothing is read')
player.x, player.y = SPOT_X + 2.1, SPOT_Y + 2.1
eq(offer(), 'ready', 'within 3 yalms of his spot can trade')
player.x, player.y = SPOT_X, SPOT_Y
npc.name = 'Not Palalumin'
reads = 0
eq(offer(), nil, 'a lost Palalumin hides the button')
truthy(reads >= 0x900, 'a lost Palalumin is searched for')
reads = 0
offer()
clock = clock + 0.5
offer()
clock = clock + 0.25
offer()
eq(reads, 0, 'the next search waits a second')
clock = clock + 0.25
offer()
truthy(reads >= 0x900, 'a second later it searches again')
npc.name = saved_name
clock = clock + 1
eq(offer(), 'ready', 'a found Palalumin can trade again')

-- Owned items that cannot go gray the button, and it says why.
local held = slots[1]
slots[1] = { Id = 1001, Count = 12, Flags = 1 }
eq(offer(), 'blocked', 'locked stacks gray the button')
eq(select(2, offer()), 'locked', 'locked stacks are the reason')
eq(dailies.trade_start('Palalumin', needs), false, 'a locked stack is not traded')
local spare = slots[4]
slots[4] = nil
slots[1] = { Id = 1001, Count = 5, Flags = 1 }
eq(offer(), nil, 'too few items, locked or not, hide the button')
slots[1] = { Id = 1001, Count = 4, Flags = 0 }
eq(offer(), nil, 'slot 0 is not a trade slot')
slots[4] = spare
slots[1] = held

-- The row counts what is owned: locked stacks, and slots 1 to the last.
slots[80] = { Id = 1003, Count = 2, Flags = 0 }
dailies.begin_frame()
eq(dailies.item_count('Phuabo Organ'), 24, 'the row skips the gil slot and counts locked stacks')
eq(dailies.item_count('Yovra Organ'), 11, 'the row counts the last inventory slot')
slots[80] = nil

local function check_turnin(packet, why)
    eq(packet.id, 0x36, why .. ' id')
    local data = packet.data
    eq(type(data), 'table', why .. ' bytes')
    eq(#data, 64, why .. ' size')
    eq(read_u32(data, 5), 16918530, why .. ' npc id')
    eq(read_u32(data, 9), 10, why .. ' phuabo count')
    eq(read_u32(data, 13), 5, why .. ' xzomit count')
    eq(read_u32(data, 17), 0, why .. ' no third stack')
    eq(data[49], 1, why .. ' first slot')
    eq(data[50], 2, why .. ' second slot')
    eq(data[51], 0, why .. ' no third slot')
    eq(read_u16(data, 59), 1794, why .. ' npc index')
    eq(data[61], 2, why .. ' entry count')
end

cfg.palalumin_flagged = true
cfg.palalumin_quests = {
    ['Item request'] = {
        items = 'Phuabo Organ x10, Xzomit Organ x5',
        message = 'Phuabo Organ x10, Xzomit Organ x5',
    },
}

actors[10].status = 4
truthy(dailies.trade_start('Palalumin', needs), 'queue the turn-in')
dailies.trade_update()
eq(#captured, 0, 'no trade while an event is open')
eq(offer(), 'wait', 'the button waits out the event')
eq(dailies.trade_start('Palalumin', needs), false, 'a second click does not queue another')
actors[10].status = 0
dailies.trade_update()
eq(#captured, 1, 'one trade once the event ends')
check_turnin(captured[1], 'turn-in')
dailies.trade_update()
eq(#captured, 1, 'the next frame does not trade again')

clock = 100002
dailies.trade_update()
eq(#captured, 1, 'two seconds does not finish the wait')
eq(offer(), 'wait', 'the button stays gray during the wait')
eq(dailies.trade_start('Palalumin', needs), false, 'three seconds have not elapsed')

clock = 100010
actors[10].status = 4
dailies.trade_update()
eq(#captured, 1, 'the open event still blocks another trade')
eq(offer(), 'wait', 'the button stays down through the event')
actors[10].status = 0
dailies.trade_update()
eq(offer(), 'ready', 'the button returns after the event and the delay')
truthy(dailies.trade_start('Palalumin', needs), 'a later turn-in is allowed')
dailies.trade_update()
eq(#captured, 2, 'the later turn-in is a single packet')
check_turnin(captured[2], 'second turn-in')
clock = 100012
eq(dailies.trade_start('Palalumin', needs), false, 'the next trade waits three seconds')
dailies.trade_update()
eq(#captured, 2, 'no packet during that delay')

local saved_count = slots[1].Count
clock = 100020
trade.cancel()
truthy(dailies.trade_start('Palalumin', needs), 'queue a stack that then changes')
slots[1].Count = 3
dailies.trade_update()
eq(#captured, 2, 'a short stack is not traded')
eq(offer(), 'blocked', 'a locked stack that covers the shortfall grays the button')
local spare_lock = slots[4]
slots[4] = nil
eq(offer(), nil, 'the button hides once the items are short')
slots[4] = spare_lock
slots[1].Count = saved_count

local original_slots = {
    [0] = slots[0],
    [1] = slots[1],
    [2] = slots[2],
    [3] = slots[3],
    [4] = slots[4],
}
local holder = { slots = original_slots, max_slot = 80 }
AshitaCore.GetMemoryManager = function()
    return {
        GetPlayer = function()
            return { GetMainJobLevel = function() return world.level end }
        end,
        GetParty = function()
            return {
                GetMemberZone = function() return world.zone end,
                GetMemberTargetIndex = function() return 10 end,
            }
        end,
        GetTarget = function()
            return {
                GetIsSubTargetActive = function() return 0 end,
                GetTargetIndex = function() return 1 end,
            }
        end,
        GetInventory = function()
            return {
                GetContainerCountMax = function() return holder.max_slot end,
                GetContainerItem = function(_, _, slot)
                    return holder.slots[slot] or { Id = 0, Count = 0, Flags = 0 }
                end,
            }
        end,
        GetEntity = function()
            return {
                GetName = function(_, index)
                    reads = reads + 1
                    local actor = actors[index]
                    return actor and actor.name or ''
                end,
                GetLocalPositionX = function(_, index)
                    local actor = actors[index]
                    return actor and actor.x or 0
                end,
                GetLocalPositionY = function(_, index)
                    local actor = actors[index]
                    return actor and actor.y or 0
                end,
                GetServerId = function(_, index)
                    local actor = actors[index]
                    return actor and actor.id or 0
                end,
                GetRenderFlags0 = function(_, index)
                    local actor = actors[index]
                    return actor and actor.flags or 0
                end,
                GetDistance = function(_, index)
                    local actor = actors[index]
                    return actor and actor.dist or 10000
                end,
                GetStatus = function(_, index)
                    local actor = actors[index]
                    return actor and actor.status or 0
                end,
            }
        end,
    }
end

holder.max_slot = 9
holder.slots = {}
for slot = 1, 9 do
    holder.slots[slot] = { Id = 1001, Count = 1, Flags = 0 }
end
local nine_state, nine_why = dailies.trade_button('Palalumin', { { name = 'Phuabo Organ', needed = 9 } })
eq(nine_state, 'blocked', 'nine stacks gray the button')
eq(nine_why, 'stacks', 'nine stacks do not fit one trade')
eq(dailies.trade_start('Palalumin', { { name = 'Phuabo Organ', needed = 9 } }), false, 'nine stacks are not sent')
eq(#captured, 2, 'a refused trade sends nothing')
holder.max_slot = 8
holder.slots[9] = nil
clock = clock + 3
truthy(dailies.trade_start('Palalumin', { { name = 'Phuabo Organ', needed = 8 } }), 'eight stacks fit one trade')
dailies.trade_update()
eq(#captured, 3, 'eight stacks are one packet')
eq(captured[3].data[61], 8, 'eight entries')
for i = 1, 8 do
    eq(captured[3].data[48 + i], i, 'eight-stack slot ' .. i)
    eq(read_u32(captured[3].data, 9 + (i - 1) * 4), 1, 'eight-stack count ' .. i)
end

holder.slots = original_slots
holder.max_slot = 80
clock = clock + 3
trade.cancel()
cfg.palalumin_flagged = true
cfg.palalumin_quests = {
    ['Item request'] = {
        items = 'Phuabo Organ x10, Xzomit Organ x5',
        message = 'Phuabo Organ x10, Xzomit Organ x5',
    },
}
cfg.dailies = {}
ui.show[1] = true
world.level = 75
world.zone = 34
npc.dist = 0.25
npc.flags = 0x200
npc.id = 16918530
actors[10].status = 0

render()
truthy(has_drawn('Trade'), 'the row shows Trade')
eq(world.trade_color, rgba_u32('#FFFFFF'), 'the trade button is lit')
local trade_i = button_at('##trade.Palalumin')
local pala_header = button_at('##fold.Palalumin Quests')
truthy(trade_i and pala_header and pala_header < trade_i, 'the trade button is on the palalumin row')

holder.slots[2].Count = 0
render()
eq(button_at('##trade.Palalumin'), nil, 'missing items hide the button')
eq(world.trade_color, nil, 'missing items draw no label')
holder.slots[2].Count = 5

world.zone = 33
render()
eq(button_at('##trade.Palalumin'), nil, 'the button is not drawn outside HuXzoi')
world.zone = 34
npc.dist = 36
render()
eq(button_at('##trade.Palalumin'), nil, 'the button is not drawn out of range')
npc.dist = 0.25
render()
eq(world.trade_color, rgba_u32('#FFFFFF'), 'the button returns in range')

local spare_xzomit = holder.slots[2]
holder.slots[2] = { Id = 1002, Count = 5, Flags = 19 }
world.hover_items = true
render()
world.hover_items = false
eq(world.trade_color, rgba_u32('#7B8095'), 'a locked stack grays the trade button')
local locked_tip = false
for _, tip in ipairs(tips) do
    if tip == 'Some of these are locked, in your bazaar or equipped.' then
        locked_tip = true
    end
end
truthy(locked_tip, 'the gray button says the stack is locked')
holder.slots[2] = spare_xzomit

cfg.palalumin_quests['Item request'].completed = true
eq(dailies.trade_start('Palalumin', needs), false, 'a finished request is not traded')
cfg.palalumin_quests['Item request'].completed = nil

click_id = '##trade.Palalumin'
render()
eq(offer(), 'wait', 'the click leaves the turn-in pending')
render()
eq(world.trade_color, rgba_u32('#7B8095'), 'a pending trade button is gray')
local sent_before = #captured
handlers.d3d_present()
eq(#captured, sent_before + 1, 'present sends the one queued trade')
check_turnin(captured[#captured], 'row trade')
handlers.d3d_present()
eq(#captured, sent_before + 1, 'present does not send a second trade')
click_id = '##trade.Palalumin'
render()
eq(world.trade_color, rgba_u32('#7B8095'), 'the gray button stays gray')
handlers.d3d_present()
eq(#captured, sent_before + 1, 'clicking the gray button does not trade')

clock = clock + 3
actors[10].status = 0
dailies.trade_update()
world.target = 'Palalumin'
text_in('Quest Completed', 121)
cfg.palalumin_quests['Item request'].completed = nil
truthy(dailies.trade_start('Palalumin', needs), 'queue the completion trade')
dailies.trade_update()
eq(cfg.palalumin_quests['Item request'].completed, nil, 'sending does not finish the quest by itself')
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, true, 'the issued trade completes the item request')

-- A click does not target Palalumin, and his line still closes the row.
world.target = nil
clock = clock + 3
dailies.trade_update()
cfg.palalumin_quests['Item request'].completed = nil
truthy(dailies.trade_start('Palalumin', needs), 'queue a turn-in with nothing targeted')
dailies.trade_update()
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, true, 'a button turn-in completes the request with nothing targeted')
cfg.palalumin_quests['Item request'].completed = nil
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'the next line with nothing targeted leaves the request open')

-- Without any chat line: items he hands back leave the request open, and
-- items he keeps complete it, so its row leaves the panel.
clock = clock + 3
dailies.trade_update()
eq(cfg.palalumin_quests['Item request'].completed, nil, 'items he hands back leave the request open')
-- Items he hands back end the window, so his next line, as for the kills,
-- leaves the request open.
truthy(dailies.trade_start('Palalumin', needs), 'queue a turn-in he hands back')
dailies.trade_update()
clock = clock + 3
dailies.trade_update()
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'his line after a hand-back leaves the request open')

-- A hand trade's own event holds the window however long it runs, and the
-- window lasts 10 seconds past it.
local function hand_trade_event()
    handlers.packet_out({ id = 0x0036, data = trade_packet(1794) })
    actors[10].status = 4
    dailies.trade_update()
end
hand_trade_event()
clock = clock + 30
dailies.trade_update()
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, true, 'a long trade event still completes the request')
cfg.palalumin_quests['Item request'].completed = nil
hand_trade_event()
actors[10].status = 0
dailies.trade_update()
clock = clock + 9
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, true, 'his line just after the trade event still counts')
cfg.palalumin_quests['Item request'].completed = nil
-- A later event, as talking to him for the kills, does not hold it open.
hand_trade_event()
actors[10].status = 0
dailies.trade_update()
clock = clock + 5
actors[10].status = 4
dailies.trade_update()
clock = clock + 6
dailies.trade_update()
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'a later event does not hold his window open')
actors[10].status = 0
truthy(dailies.trade_start('Palalumin', needs), 'queue a turn-in he keeps')
dailies.trade_update()
local phuabo, xzomit = holder.slots[1], holder.slots[2]
holder.slots[1] = { Id = 1001, Count = 2, Flags = 0 }
holder.slots[2] = nil
actors[10].status = 4
clock = clock + 3
dailies.trade_update()
eq(cfg.palalumin_quests['Item request'].completed, nil, 'the request stays open through his event')
actors[10].status = 0
local saves_before_kept = saves
dailies.trade_update()
eq(cfg.palalumin_quests['Item request'].completed, true, 'items he kept complete the request')
eq(saves, saves_before_kept + 1, 'the completed request is saved')
render()
eq(has_text('Phuabo Organ'), false, 'a completed request leaves the panel')
eq(button_at('##trade.Palalumin'), nil, 'a completed request has no trade button')
holder.slots[1], holder.slots[2] = phuabo, xzomit

-- The button turn-in above saw no "Quest Completed". This one disarms it.
world.target = 'Palalumin'
text_in('Quest Completed', 121)
cfg.palalumin_quests['Item request'].completed = nil

-- A hand trade counts through the event it starts and ten seconds past it.
handlers.packet_out({ id = 0x0036, data = trade_packet(1794) })
actors[10].status = 4
clock = clock + 30
dailies.trade_update()
actors[10].status = 0
clock = clock + 9
dailies.trade_update()
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, true, 'his line after a long event completes a hand trade')
cfg.palalumin_quests['Item request'].completed = nil
handlers.packet_out({ id = 0x0036, data = trade_packet(1794) })
clock = clock + 11
dailies.trade_update()
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'his line long after a hand trade leaves the request open')
world.target = nil

-- Beetrix takes his one item in Lower Jeuno, from his own spot.
local BEETRIX_X, BEETRIX_Y = -50.75, -56.37
names[1004] = 'Gusgen Clay'
holder.slots[5] = { Id = 1004, Count = 3, Flags = 0 }
actors[1830] = { name = 'Beetrix', id = 17782822, flags = 0x200, dist = 0.25, status = 0, x = BEETRIX_X, y = BEETRIX_Y }
local beetrix = actors[1830]
local clay = { { name = 'Gusgen Clay', needed = 1 } }
local function beetrix_offer()
    return dailies.trade_button('Beetrix', clay)
end
cfg.dailies = {
    Beetrix = {
        message = 'Go to Gusgen Mines, get a Gusgen Clay and trade it to me!',
        item = 'Gusgen Clay',
        zone = 'Gusgen Mines',
    },
}
clock = clock + 3
dailies.trade_update()

eq(beetrix_offer(), nil, 'Beetrix is not looked for in HuXzoi')
eq(offer(), 'ready', 'Palalumin still trades in HuXzoi')
world.zone = 245
player.x, player.y = BEETRIX_X, BEETRIX_Y
eq(beetrix_offer(), 'ready', 'Lower Jeuno at his spot can trade')
eq(offer(), nil, 'Palalumin is not looked for in Lower Jeuno')
player.x = BEETRIX_X + 3.01
eq(beetrix_offer(), nil, 'past 3 yalms of his spot hides the button')
player.x = BEETRIX_X
beetrix.dist = 9.01
eq(beetrix_offer(), nil, 'Beetrix past 3 yalms hides the button')
beetrix.dist = 0.25

render()
local beetrix_i = button_at('##trade.Beetrix')
local goblin_header = button_at('##fold.Goblin Dailies')
truthy(beetrix_i and goblin_header and goblin_header < beetrix_i, 'the trade button is on the goblin row')
eq(button_at('##trade.Palalumin'), nil, 'no Palalumin button in Lower Jeuno')
truthy(has_text('1/1'), 'the row keeps its count beside the button')
eq(world.trade_color, rgba_u32('#FFFFFF'), 'the Beetrix button is lit')

holder.slots[5].Flags = 1
eq(beetrix_offer(), 'blocked', 'a locked item grays the button')
eq(dailies.trade_start('Beetrix', clay), false, 'a locked item is not traded')
holder.slots[5].Flags = 0
cfg.dailies.Beetrix.status = 'complete'
eq(dailies.trade_start('Beetrix', clay), false, 'a finished daily is not traded')
cfg.dailies.Beetrix.status = nil

click_id = '##trade.Beetrix'
render()
eq(beetrix_offer(), 'wait', 'the click leaves the turn-in pending')
eq(offer(), nil, 'the pending turn-in does not gray the Palalumin row')
local beetrix_sent = #captured
handlers.d3d_present()
eq(#captured, beetrix_sent + 1, 'present sends the one queued trade')
local beetrix_packet = captured[#captured]
eq(beetrix_packet.id, 0x36, 'beetrix packet id')
eq(read_u32(beetrix_packet.data, 5), 17782822, 'beetrix npc id')
eq(read_u32(beetrix_packet.data, 9), 1, 'one item from the stack of three')
eq(read_u32(beetrix_packet.data, 13), 0, 'no second stack')
eq(beetrix_packet.data[49], 5, 'beetrix slot')
eq(read_u16(beetrix_packet.data, 59), 1830, 'beetrix npc index')
eq(beetrix_packet.data[61], 1, 'beetrix entry count')
handlers.d3d_present()
eq(#captured, beetrix_sent + 1, 'present does not send a second trade')

-- His turn-in does not arm Palalumin's "Quest Completed".
world.target = nil
text_in('Quest Completed', 121)
eq(cfg.palalumin_quests['Item request'].completed, nil, 'a Beetrix turn-in leaves the Palalumin request open')

clock = clock + 3
dailies.trade_update()
eq(dailies.is_complete(cfg.dailies.Beetrix), false, 'an item he hands back leaves the daily open')
truthy(dailies.trade_start('Beetrix', clay), 'queue a turn-in he keeps')
dailies.trade_update()
holder.slots[5] = { Id = 1004, Count = 2, Flags = 0 }
clock = clock + 3
local saves_before_beetrix = saves
dailies.trade_update()
eq(cfg.dailies.Beetrix.status, 'complete', 'the item he kept completes the daily')
eq(saves, saves_before_beetrix + 1, 'the completed daily is saved')
render()
eq(button_at('##trade.Beetrix'), nil, 'a completed daily has no trade button')
eq(has_text('Gusgen Clay'), false, 'a completed daily leaves the panel')
holder.slots[5] = nil
actors[1830] = nil
world.zone = 34
player.x, player.y = SPOT_X, SPOT_Y

-- The Aether Traveler takes three of his week's item in Port Jeuno, from his own spot.
local AETHER_X, AETHER_Y = -160.34, 90.87
names[1005] = 'Dragon Bone'
names[1006] = 'Wyvern Scales'
actors[1792] = { name = 'Aether Traveler', id = 17786880, flags = 0x200, dist = 0.25, status = 0, x = AETHER_X, y = AETHER_Y }
local traveler = actors[1792]
local bones = { { name = 'Dragon Bone', needed = 3 } }
local function aether_offer()
    return dailies.trade_button('Aether Traveler', bones)
end

world.zone = 246
text_in('Aether Traveler : Yes... This week I require three wyvern scales. Bring them to me and you shall have the fragments.', 9)
eq(cfg.aether.item, 'Wyvern Scales', 'an item the client knows as written keeps that name')
-- He names the cloth by its plural log name. The client calls it "Dama. Cloth".
names[1008] = 'Dama. Cloth'
log_names[1008] = 'square of damascene cloth'
holder.slots[10] = { Id = 1008, Count = 3, Flags = 0 }
text_in('Aether Traveler : Yes... This week I require three squares of damascene cloth. Bring them to me and you shall have the fragments.', 9)
eq(cfg.aether.item, 'Square of Damascene Cloth', 'a plural before of names the item singular')
dailies.begin_frame()
eq(dailies.item_count(cfg.aether.item), 3, 'the cloth carried under its short name counts')
holder.slots[10] = nil
dailies.begin_frame()
text_in('Aether Traveler : Yes... This week I require three dragon bones. Bring them to me and you shall have the fragments.', 9)
eq(cfg.aether.item, 'Dragon Bone', 'otherwise the singular names the item')

holder.slots[6] = { Id = 1005, Count = 2, Flags = 0 }
player.x, player.y = AETHER_X, AETHER_Y
clock = clock + 3
eq(aether_offer(), nil, 'two of three hide the button')
render()
local aether_header = button_at('##fold.Aether Traveler')
local pala_fold = button_at('##fold.Palalumin Quests')
truthy(aether_header and pala_fold and pala_fold < aether_header, 'the aether traveler section follows palalumin')
truthy(has_text('2/3'), 'the row counts what is carried of three')
eq(button_at('##trade.Aether Traveler'), nil, 'two of three draw no button')

holder.slots[7] = { Id = 1005, Count = 5, Flags = 0 }
eq(aether_offer(), 'ready', 'Port Jeuno at his spot with three can trade')
eq(beetrix_offer(), nil, 'Beetrix is not looked for in Port Jeuno')
world.zone = 245
player.x, player.y = BEETRIX_X, BEETRIX_Y
eq(aether_offer(), nil, 'the aether traveler is not looked for in Lower Jeuno')
world.zone = 246
player.x, player.y = AETHER_X + 3.01, AETHER_Y
eq(aether_offer(), nil, 'past 3 yalms of his spot hides the button')
player.x = AETHER_X
traveler.dist = 9.01
eq(aether_offer(), nil, 'the aether traveler past 3 yalms hides the button')
traveler.dist = 0.25

render()
truthy(button_at('##trade.Aether Traveler'), 'the trade button is on his row')
truthy(has_text('3/3'), 'the row keeps its count beside the button')
eq(world.trade_color, rgba_u32('#FFFFFF'), 'the aether traveler button is lit')

-- Two fragments are already carried. His reward stacks three more on them.
-- They are found by id 2999 alone: the client's name for them is never asked.
holder.slots[8] = { Id = 2999, Count = 2, Flags = 0 }
click_id = '##trade.Aether Traveler'
render()
eq(aether_offer(), 'wait', 'the click leaves his turn-in pending')
local aether_sent = #captured
handlers.d3d_present()
eq(#captured, aether_sent + 1, 'present sends his one queued trade')
local aether_packet = captured[#captured]
eq(aether_packet.id, 0x36, 'aether traveler packet id')
eq(read_u32(aether_packet.data, 5), 17786880, 'aether traveler npc id')
eq(read_u32(aether_packet.data, 9), 2, 'the whole first stack')
eq(read_u32(aether_packet.data, 13), 1, 'one from the second stack')
eq(read_u32(aether_packet.data, 17), 0, 'no third stack')
eq(aether_packet.data[49], 6, 'first aether traveler slot')
eq(aether_packet.data[50], 7, 'second aether traveler slot')
eq(read_u16(aether_packet.data, 59), 1792, 'aether traveler npc index')
eq(aether_packet.data[61], 2, 'aether traveler entry count')

holder.slots[6] = nil
holder.slots[7] = { Id = 1005, Count = 4, Flags = 0 }
holder.slots[8].Count = 5
clock = clock + 3
local saves_before_aether = saves
dailies.trade_update()
eq(cfg.aether.completed, true, 'the items he kept complete the request')
eq(cfg.aether.fragments_before, 2, 'the fragments carried before his turn-in are noted')
eq(saves, saves_before_aether + 1, 'the completed request is saved')
dailies.begin_frame()
eq(dailies.aether_fragments(), 3, 'his reward is what is offered for storing')

-- He offers to keep the fragments he just gave.
render()
truthy(button_at('##fold.Aether Traveler'), 'the section stays to store his fragments')
truthy(has_text('Store Aether Fragments?'), 'the row offers to store the fragments')
truthy(has_text('x3'), 'the row counts only the fragments he gave')
eq(has_text('Dragon Bone'), false, 'the finished request leaves the row')
truthy(button_at('##trade.Aether Traveler'), 'the fragments can be traded at his spot')
eq(world.trade_color, rgba_u32('#FFFFFF'), 'the store button is lit')
lines = {}
dailies.report()
truthy(printed('Aether Traveler: Store Aether Fragments? x3'), 'report the fragments to store')

player.x = AETHER_X + 3.01
render()
truthy(has_text('Store Aether Fragments?'), 'away from his spot the offer stays')
eq(button_at('##trade.Aether Traveler'), nil, 'away from his spot the offer has no button')
player.x = AETHER_X
holder.slots[8].Count = 2
render()
eq(button_at('##fold.Aether Traveler'), nil, 'with his fragments gone the section hides')
holder.slots[8].Count = 5

click_id = '##trade.Aether Traveler'
render()
local store_sent = #captured
handlers.d3d_present()
eq(#captured, store_sent + 1, 'present sends the fragments')
local store_packet = captured[#captured]
eq(read_u32(store_packet.data, 5), 17786880, 'the fragments go to him')
eq(read_u32(store_packet.data, 9), 3, 'only the fragments he gave are sent')
eq(store_packet.data[49], 8, 'fragment slot')
eq(store_packet.data[61], 1, 'one fragment entry')
eq(cfg.aether.fragments_before, 2, 'sending the fragments keeps the note')

holder.slots[8].Count = 2
clock = clock + 3
dailies.trade_update()
eq(cfg.aether.fragments_before, nil, 'the fragments he kept close the offer')
eq(cfg.aether.completed, true, 'storing leaves the request done')
holder.slots[8].Count = 5
render()
eq(button_at('##fold.Aether Traveler'), nil, 'stored fragments hide the section')
eq(button_at('##trade.Aether Traveler'), nil, 'stored fragments have no trade button')
holder.slots[7] = nil
holder.slots[8] = nil
actors[1792] = nil
cfg.aether = nil
world.zone = 34
player.x, player.y = SPOT_X, SPOT_Y

-- Beetrix can name his item in full where the client cuts it short. The
-- full name is the item's log name, so it is found on the item carried.
names[1007] = 'Sch. Testimony'
log_names[1007] = "scholar's testimony"
local testimony_name = "Scholar's Testimony"
local testimony = { { name = testimony_name, needed = 1 } }
cfg.palalumin_quests = {}
cfg.dailies = {
    Beetrix = {
        message = "Go to Castle Oztroja, get a Scholar's Testimony and trade it to me!",
        item = testimony_name,
        zone = 'Castle Oztroja',
    },
}
actors[1830] = { name = 'Beetrix', id = 17782822, flags = 0x200, dist = 0.25, status = 0, x = BEETRIX_X, y = BEETRIX_Y }
world.zone = 245
player.x, player.y = BEETRIX_X, BEETRIX_Y
clock = clock + 3

dailies.begin_frame()
eq(dailies.item_count(testimony_name), 0, 'a full name with none carried counts none')
eq(dailies.trade_button('Beetrix', testimony), nil, 'none carried draws no button')
render()
truthy(has_text('0/1'), 'none carried counts 0 of 1, not ?')

holder.slots[9] = { Id = 1007, Count = 1, Flags = 0 }
dailies.begin_frame()
eq(dailies.item_count(testimony_name), 1, 'the full name counts the item carried under its short name')
eq(dailies.item_count('sch. testimony'), 1, 'the short name counts it too')
eq(dailies.trade_button('Beetrix', testimony), 'ready', 'the full name can be traded')
render()
truthy(has_text('1/1'), 'the carried testimony counts 1 of 1')
truthy(button_at('##trade.Beetrix'), 'the carried testimony draws the button')

click_id = '##trade.Beetrix'
render()
local testimony_sent = #captured
handlers.d3d_present()
eq(#captured, testimony_sent + 1, 'present sends the testimony')
eq(read_u32(captured[#captured].data, 9), 1, 'one testimony is sent')
eq(captured[#captured].data[49], 9, 'from the slot it is carried in')

holder.slots[9] = nil
clock = clock + 3
dailies.trade_update()
eq(cfg.dailies.Beetrix.status, 'complete', 'the testimony he kept completes the daily')
dailies.begin_frame()
eq(dailies.item_count(testimony_name), 0, 'the handed-over testimony counts none')
actors[1830] = nil
world.zone = 34
player.x, player.y = SPOT_X, SPOT_Y

-- The mirror. Two copies of the module stand in for two clients: one leads,
-- one follows, and they share a channel file. `who` is the client acting.
local function mirror_checks()
    local temp = (os.getenv('TEMP') or '.') .. '\\tracker-mirror-test'
    os.execute('rmdir /s /q "' .. temp .. '" >nul 2>&1')
    mkdir(temp)
    mkdir(temp .. '\\config')
    mkdir(temp .. '\\config\\addons')
    mkdir(temp .. '\\config\\addons\\Tracker')
    local old_install = world.install
    world.install = temp
    world.zone = 245

    local lead = { id = 1001, index = 10, name = 'Leader', level = 75 }
    local alt = { id = 2002, index = 20, name = 'Alt', level = 75 }
    local who = lead
    -- The leader stands at one Field Manual and the alt at another.
    local ents = {
        [10] = { name = 'Leader', id = 1001, flags = 0x200, dist = 0, status = 0 },
        [20] = { name = 'Alt', id = 2002, flags = 0x200, dist = 0, status = 0 },
        [500] = { name = 'Field Manual', id = 17000500, flags = 0x200, dist = 400 },
        [600] = { name = 'Field Manual', id = 17000600, flags = 0x200, dist = 4 },
        [700] = { name = 'Shopkeep', id = 17000700, flags = 0x200, dist = 1 },
    }
    AshitaCore.GetMemoryManager = function()
        return {
            GetPlayer = function()
                return { GetMainJobLevel = function() return who.level end }
            end,
            GetParty = function()
                return {
                    GetMemberZone = function() return world.zone end,
                    GetMemberTargetIndex = function() return who.index end,
                    GetMemberServerId = function() return who.id end,
                    GetMemberName = function() return who.name end,
                }
            end,
            GetEntity = function()
                return {
                    GetName = function(_, i) return ents[i] and ents[i].name or '' end,
                    GetServerId = function(_, i) return ents[i] and ents[i].id or 0 end,
                    GetRenderFlags0 = function(_, i) return ents[i] and ents[i].flags or 0 end,
                    GetDistance = function(_, i) return ents[i] and ents[i].dist or 10000 end,
                    GetStatus = function(_, i) return ents[i] and ents[i].status or 0 end,
                }
            end,
        }
    end
    local sent = {}
    AshitaCore.GetPacketManager = function()
        return {
            AddOutgoingPacket = function(_, id, data)
                sent[#sent + 1] = { id = id, data = data }
            end,
        }
    end

    local function le16(n)
        return string.char(n % 256, math.floor(n / 256) % 256)
    end
    local function le32(n)
        return le16(n % 65536) .. le16(math.floor(n / 65536))
    end
    local function talk(index, category)
        return '\26\14\1\2' .. le32(ents[index].id) .. le16(index) .. le16(category or 0) .. string.rep('\7', 16)
    end
    local function choice(option, update, menu_id)
        return '\91\10\1\2' .. le32(17000500) .. le32(option) .. le16(500)
            .. string.char(update and 1 or 0) .. '\0' .. le16(245) .. le16(menu_id or 61)
    end
    -- The book opens with 0, a page mask, the cipher, a key item, then the
    -- character's own tabs and regime. A hunt opens 0, 0, 3 instead.
    local LEADER_PARAMS = { 0, 0x600, 0, 1, 0, 0, 900, 12 }
    local ALT_PARAMS = { 0, 0x600, 0, 0, 0, 0, 40, 0 }
    local HUNT_PARAMS = { 0, 0, 3, 1, 0, 0, 40, 5 }
    local function menu_packet(index, menu_id, params)
        local blob = ''
        for i = 1, 8 do
            blob = blob .. le32((params or ALT_PARAMS)[i])
        end
        return '\52\26\0\0' .. le32(ents[index].id) .. blob .. le16(index) .. le16(245)
            .. le16(menu_id) .. string.rep('\0', 6)
    end
    -- One incoming menu packet. The event comes back so blocking can be read.
    local function menu_in(instance, index, menu_id, params)
        local e = { id = 0x034, data = menu_packet(index, menu_id, params), blocked = false }
        instance.on_packet_in(e)
        return e
    end
    local function update_in(instance)
        local e = { id = 0x05C, data = string.rep('\0', 0x24), blocked = false }
        instance.on_packet_in(e)
        return e
    end
    local regime = require('lib.regime')
    local function fresh(role)
        package.loaded['lib.mirror'] = nil
        package.loaded['lib.mirror_transport'] = nil
        local instance = require('lib.mirror')
        local saved = {}
        instance.bind(saved)
        saved.mirror.enabled = true
        saved.mirror.role = role
        return instance, saved.mirror
    end
    local function tick(instance, seconds)
        clock = clock + (seconds or 0.1)
        instance.tick()
    end
    local function out(instance, id, data, injected)
        instance.on_packet_out({ id = id, data = data, size = #data, injected = injected or false })
    end

    local probe, probe_cfg = fresh('leader')
    probe_cfg.enabled = nil
    local blank = {}
    probe.bind(blank)
    eq(blank.mirror.enabled, false, 'the mirror is off until turned on')
    eq(blank.mirror.role, 'leader', 'the default role never follows')
    eq(blank.mirror.strict, true, 'strict is on by default')

    local follower, follower_cfg = fresh('follower')
    local leader, leader_cfg = fresh('leader')
    local channel = temp .. '\\config\\addons\\Tracker\\mirror_channel.txt'

    -- The leader looks at page 1, reads it, then picks it with the repeat box
    -- ticked. opts.option buys from the book instead.
    local leader_menu = nil
    local function lead_pick(opts)
        opts = opts or {}
        who = lead
        out(leader, 0x01A, talk(opts.npc or 500, opts.category))
        leader_menu = menu_in(leader, opts.npc or 500, 61, LEADER_PARAMS)
        if opts.text ~= false then
            leader.on_tome_text()
            regime.on_text("This Field Manual has been placed here by the Adventurers' Mutual Aid Network (A.M.A.N.).")
        end
        ents[10].status = 4
        tick(leader)
        if opts.back_out then
            out(leader, 0x05B, choice(0x40000000, false))
        elseif opts.option then
            out(leader, 0x05B, choice(opts.option, true))
            out(leader, 0x05B, choice(opts.option, false))
        else
            out(leader, 0x05B, choice(0x12, true))
            if opts.page_text ~= false then
                regime.on_text('The information on this page instructs you to defeat the following:')
                regime.on_text('5 Donjon Bats. 3 Fallen Mages.')
                regime.on_text('Target level range: 48~49.')
                regime.on_text('Training area: Garlaige Citadel.')
            end
            out(leader, 0x05B, choice(0x80000012, false))
        end
        ents[10].status = 0
        tick(leader)
    end
    local function channel_text()
        local handle = io.open(channel, 'rb')
        if handle == nil then
            return nil
        end
        local body = handle:read('*a')
        handle:close()
        return body
    end

    lead_pick({ npc = 700 })
    eq(channel_text(), nil, 'a talk to another npc is not sent')
    lead_pick({ category = 2 })
    eq(channel_text(), nil, 'an action that is not a talk is not sent')
    lead_pick({ back_out = true })
    eq(channel_text(), nil, 'backing out of the book is not sent')
    lead_pick({ text = false })
    eq(channel_text(), nil, 'strict: a book that never printed its line is not sent')
    truthy(printed('never printed its A.M.A.N. line'), 'strict says why nothing was sent')
    who = lead
    out(leader, 0x01A, talk(500), true)
    ents[10].status = 4
    tick(leader)
    out(leader, 0x05B, choice(0x12, false), true)
    ents[10].status = 0
    tick(leader)
    eq(channel_text(), nil, 'injected packets are not recorded')

    lead_pick()
    truthy(printed('sent 2 answers from the Field Manual with its targets'), 'the pick is sent once the menu closes')
    eq(leader_menu.blocked, false, 'the leader\'s own menu is never blocked')
    local body = channel_text() or ''
    truthy(body:find('TRACKER-MIRROR-2|', 1, true) == 1, 'the record names its protocol')
    truthy(body:find('#END', 1, true), 'the record ends with its sentinel')
    eq(#sent, 0, 'the leader injects nothing')
    tick(leader)
    eq(#sent, 0, 'the leader never follows its own record')

    -- The alt talks to its own manual. Its client never sees that menu.
    regime.clear()
    who = alt
    tick(follower)
    truthy(printed('following Leader: 2 answers'), 'the follower takes the record')
    tick(follower, 1)
    eq(#sent, 1, 'the follower talks to a book')
    eq(sent[1].id, 0x01A, 'the talk is a 0x01A')
    eq(#sent[1].data, 28, 'the talk keeps its size')
    eq(read_u32(sent[1].data, 1), 0, 'the header is left for Ashita')
    eq(read_u32(sent[1].data, 5), 17000600, 'the talk goes to the manual the alt stands at')
    eq(read_u16(sent[1].data, 9), 600, 'the talk carries that manual\'s index')
    eq(sent[1].data[13], 7, 'the rest of the talk is the leader\'s')
    tick(follower)
    eq(#sent, 1, 'nothing is answered before the menu opens')
    eq(menu_in(follower, 700, 61).blocked, false, 'another npc\'s menu reaches the client')
    tick(follower, 1)
    eq(#sent, 1, 'another npc\'s menu is not the book\'s')
    ents[20].status = 4
    eq(menu_in(follower, 600, 61).blocked, true, 'the book\'s menu never reaches the alt\'s client')
    tick(follower)
    eq(#sent, 1, 'the first answer waits a moment after the menu')
    tick(follower, 0.2)
    eq(#sent, 2, 'the first answer goes out')
    eq(sent[2].id, 0x05B, 'an answer is a 0x05B')
    eq(#sent[2].data, 20, 'the answer keeps its size')
    eq(read_u32(sent[2].data, 5), 17000600, 'the answer goes to the alt\'s manual')
    eq(read_u32(sent[2].data, 9), 0x12, 'page 1 is option 0x12')
    eq(read_u16(sent[2].data, 13), 600, 'the answer carries the alt\'s manual index')
    eq(sent[2].data[15], 1, 'looking at a page stays an update')
    eq(read_u16(sent[2].data, 19), 61, 'the answer names the alt\'s menu')
    eq(update_in(follower).blocked, true, 'the page the server sends back never reaches the alt\'s client')
    tick(follower, 0.1)
    eq(#sent, 2, 'the next answer waits its turn')
    -- No menu packet comes between answers; the second goes out on time alone.
    tick(follower, 0.3)
    eq(#sent, 3, 'the pick goes out with no new menu packet')
    eq(read_u32(sent[3].data, 9), 0x80000012, 'the repeat box carries over')
    eq(sent[3].data[15], 0, 'the pick ends the event')
    tick(follower)
    eq(#sent, 3, 'nothing follows the pick')
    ents[20].status = 0
    tick(follower)
    eq(printed('followed Leader.'), false, 'idle right after the pick is not yet followed')
    eq(update_in(follower).blocked, true, 'the server\'s late replies are still blocked')
    tick(follower, 1.5)
    truthy(printed('followed Leader.'), 'the follower reports the finished pick')
    tick(follower, 1)
    eq(#sent, 3, 'one record is followed once')

    -- The alt never saw the page, so the leader's targets come with it.
    local adopted = regime.view()
    eq(adopted.is_active, true, 'the follower\'s regime is active')
    eq(#adopted.enemies, 2, 'the follower takes both targets')
    eq(adopted.enemies[1].name, 'Donjon Bats', 'the first target')
    eq(adopted.enemies[1].total, 5, 'its count')
    eq(adopted.enemies[1].killed, 0, 'none killed yet')
    eq(adopted.enemies[2].name, 'Fallen Mages', 'the second target')
    eq(adopted.target_level_range, '48~49', 'the level range')
    eq(adopted.training_area_zone, 'Garlaige Citadel', 'the training area')
    truthy(printed('Active Training: 5 Donjon Bats, 3 Fallen Mages in Garlaige Citadel'), 'the follower prints the regime')
    local function confirmations()
        local n = 0
        for _, line in ipairs(lines) do
            if line:find('Training regime confirmed!', 1, true) then
                n = n + 1
            end
        end
        return n
    end
    local confirmed_before = confirmations()
    regime.on_text('New training regime registered!')
    eq(confirmations(), confirmed_before, 'the server\'s line just after a follow prints nothing more')
    clock = clock + 6
    regime.on_text('New training regime registered!')
    eq(confirmations(), confirmed_before + 1, 'the server\'s line is taken again 5 seconds after')
    eq(update_in(follower).blocked, false, 'with nothing being followed, page updates pass')
    eq(menu_in(follower, 600, 61).blocked, false, 'the player\'s own visit to the book is left alone')

    -- A different menu id is not answered, and the alt is backed out of it.
    -- The alt's client never entered the event, so its status reads idle.
    lead_pick()
    who = alt
    tick(follower)
    tick(follower, 1)
    eq(#sent, 4, 'the next pick opens the book again')
    menu_in(follower, 600, 99)
    tick(follower)
    eq(#sent, 5, 'a different menu sends one packet')
    eq(read_u32(sent[5].data, 9), 0x40000000, 'and that packet backs out')
    eq(read_u16(sent[5].data, 19), 99, 'of the menu the alt is in')
    eq(sent[5].data[15], 0, 'backing out ends the event')
    truthy(printed('this menu is 99 and Leader answered menu 61'), 'the follower says the menus differ')
    tick(follower, 1)
    eq(#sent, 5, 'a stopped replay sends nothing more')

    -- An active hunt opens a cancel prompt under the same menu id: 0, 0, 3
    -- where the book sends 0, its page mask, its cipher. It is backed out of.
    lead_pick()
    who = alt
    tick(follower)
    tick(follower, 1)
    menu_in(follower, 600, 61, HUNT_PARAMS)
    tick(follower)
    eq(#sent, 7, 'a hunt\'s prompt gets the talk and one more packet')
    eq(read_u32(sent[7].data, 9), 0x40000000, 'which backs out')
    truthy(printed('A hunt in progress opens one'), 'the follower says why')

    -- Strict off answers whatever opens.
    follower_cfg.strict = false
    lead_pick()
    who = alt
    tick(follower)
    tick(follower, 1)
    menu_in(follower, 600, 61, HUNT_PARAMS)
    tick(follower)
    tick(follower, 0.2)
    tick(follower, 0.3)
    eq(#sent, 10, 'strict off: the talk and both answers go out')
    eq(read_u32(sent[10].data, 9), 0x80000012, 'and the last is the pick')
    tick(follower, 1.5)
    follower_cfg.strict = true

    -- Food from the book carries no targets, and the follower's page stays.
    lead_pick({ option = 196 })
    truthy(printed('sent 2 answers from the Field Manual.'), 'a purchase is sent without targets')
    who = alt
    tick(follower)
    tick(follower, 1)
    menu_in(follower, 600, 61)
    tick(follower)
    tick(follower, 0.2)
    tick(follower, 0.3)
    eq(read_u32(sent[#sent].data, 9), 196, 'the follower buys the same food')
    tick(follower, 1.5)
    eq(regime.view().enemies[1].name, 'Donjon Bats', 'a purchase leaves the follower\'s page alone')

    -- A pick whose page text the leader never read carries no targets.
    lead_pick({ page_text = false })
    truthy((channel_text() or ''):find('||1A0E0102', 1, true), 'the record\'s targets field is empty')

    local before = #sent
    lead_pick()
    who = alt
    ents[600].dist = 37
    tick(follower)
    tick(follower, 1)
    eq(#sent, before, 'no book within 6 yalms sends nothing')
    truthy(printed('no Field Manual within 6 yalms'), 'the follower says the book is out of reach')
    ents[600].dist = 4

    lead_pick()
    who = alt
    ents[20].status = 4
    tick(follower)
    tick(follower, 1)
    eq(#sent, before, 'a follower already in a menu sends nothing')
    truthy(printed('busy (status 4)'), 'the follower says it is busy')
    ents[20].status = 0

    lead_pick()
    who = alt
    world.zone = 100
    tick(follower)
    tick(follower, 1)
    eq(#sent, before, 'a pick in another zone sends nothing')
    world.zone = 245

    follower_cfg.only = 'Somebody'
    lead_pick()
    who = alt
    tick(follower)
    tick(follower, 1)
    eq(#sent, before, 'a pick from a leader not followed sends nothing')
    follower_cfg.only = 'leader'
    lead_pick()
    who = alt
    tick(follower)
    tick(follower, 1)
    eq(#sent, before + 1, 'a pick from the leader named is followed')
    command({ '/tracker', 'mirror' })
    follower.command({ '/tracker', 'mirror', 'stop' })
    truthy(printed('stopped by command'), 'stop ends the replay')
    tick(follower, 6)
    eq(#sent, before + 1, 'a stopped replay never answers')
    follower_cfg.only = ''

    -- A different level still follows: the page is the same one.
    alt.level = 40
    lead_pick()
    who = alt
    tick(follower)
    truthy(printed('Leader is level 75 and this character is level 40'), 'a level gap is pointed out')
    tick(follower, 1)
    eq(#sent, before + 2, 'and the pick is still followed')
    follower.on_packet_in({ id = 0x00B, data = '' })
    truthy(printed('zoned while following Leader'), 'zoning stops the replay')
    alt.level = 75

    -- An old record is left alone.
    local real_time = os.time
    lead_pick()
    who = alt
    os.time = function() return real_time() + 60 end
    tick(follower)
    tick(follower, 1)
    os.time = real_time
    eq(#sent, before + 2, 'a record older than 20 seconds is ignored')

    -- A second leader reads nothing off the channel.
    lead_pick()
    local other = fresh('leader')
    who = alt
    tick(other)
    tick(other, 1)
    eq(#sent, before + 2, 'a leader never follows')

    -- A follower that starts after a pick does not act on it.
    local late = fresh('follower')
    tick(late)
    tick(late, 1)
    eq(#sent, before + 2, 'a record written before the follower started is ignored')

    -- A half-written file is skipped until it is whole.
    -- The channel is read 4 times a second.
    write_file(channel, 'TRACKER-MIRROR-2|1|2|Leader|245')
    tick(late, 0.3)
    eq(#sent, before + 2, 'a record with no sentinel is not read')
    write_file(channel, 'TRACKER-MIRROR-2|junk\n#END\n')
    tick(late, 0.3)
    truthy(printed('ignored a record it could not read'), 'a record that does not parse is reported')

    -- A record is read strictly: only the client's own packet shapes go out.
    lead_pick()
    local good = (channel_text() or ''):match('^TRACKER%-MIRROR%-2|(.-)\n')
    local function fields()
        local out = {}
        for part in (good .. '|'):gmatch('(.-)|') do
            out[#out + 1] = part
        end
        return out
    end
    local function offer_record(parts, why)
        write_file(channel, 'TRACKER-MIRROR-2|' .. table.concat(parts, '|') .. '\n#END\n')
        who = alt
        local n = #sent
        tick(late, 0.3)
        tick(late, 1)
        eq(#sent, n, why .. ': nothing is sent')
    end
    local bad = fields()
    bad[1] = bad[1] .. '0'
    bad[2] = 'nan'
    offer_record(bad, 'a time of nan')
    truthy(printed('(a number is missing)'), 'a time of nan is refused')
    bad = fields()
    bad[1] = bad[1] .. '1'
    bad[9] = 'ZZ'
    offer_record(bad, 'menu parameters that are not hex')
    truthy(printed('(bad menu parameters)'), 'menu parameters that are not hex are refused')
    bad = fields()
    bad[1] = bad[1] .. '2'
    bad[11] = bad[11]:sub(1, 20) .. '0200' .. bad[11]:sub(25)
    offer_record(bad, 'a talk that is not a talk')
    truthy(printed('(bad talk packet)'), 'a 0x01A that is not a talk is refused')
    bad = fields()
    bad[1] = bad[1] .. '3'
    bad[12] = bad[12] .. '0000'
    offer_record(bad, 'an answer of 22 bytes')
    truthy(printed('(bad answer packet)'), 'an answer longer than the client sends is refused')
    bad = fields()
    bad[1] = bad[1] .. '4'
    bad[#bad] = bad[#bad]:sub(1, 28) .. '01' .. bad[#bad]:sub(31)
    offer_record(bad, 'a last answer that is a page view')
    truthy(printed('(the last answer leaves the menu open)'), 'a record ending on a page view is refused')
    bad = fields()
    bad[1] = bad[1] .. '5'
    bad[2] = tostring(os.time() + 60)
    offer_record(bad, 'a time ahead of the clock')
    truthy(printed('dated ahead of the clock'), 'a record dated ahead of the clock is refused')

    -- The leader sends nothing when its visit closed on a page view.
    local kept = channel_text()
    who = lead
    out(leader, 0x01A, talk(500))
    menu_in(leader, 500, 61, LEADER_PARAMS)
    leader.on_tome_text()
    ents[10].status = 4
    tick(leader)
    out(leader, 0x05B, choice(0x12, true))
    ents[10].status = 0
    tick(leader)
    eq(channel_text(), kept, 'a visit that closed on a page view is not sent')
    truthy(printed('closed on a page view, not a pick'), 'the leader says why')

    -- An answer to another npc while the book's recording is open drops it.
    out(leader, 0x01A, talk(500))
    menu_in(leader, 500, 61, LEADER_PARAMS)
    leader.on_tome_text()
    ents[10].status = 4
    tick(leader)
    out(leader, 0x05B, '\91\10\1\2' .. le32(17000700) .. le32(0x12) .. le16(700) .. '\0\0' .. le16(245) .. le16(61))
    out(leader, 0x05B, choice(0x80000012, false))
    ents[10].status = 0
    tick(leader)
    eq(channel_text(), kept, 'an answer to another npc is never sent as the book\'s')

    -- A follow stopped any other way still backs out of the book.
    local function follow_to_first_answer()
        lead_pick()
        who = alt
        tick(follower, 1)
        tick(follower, 1)
        menu_in(follower, 600, 61)
        tick(follower)
        tick(follower, 0.2)
    end
    local mid = #sent
    follow_to_first_answer()
    eq(#sent, mid + 2, 'the talk and the page view went out')
    follower.set_mode('off')
    eq(#sent, mid + 3, 'turning the mirror off partway sends one more packet')
    eq(read_u32(sent[#sent].data, 9), 0x40000000, 'which backs out')
    truthy(printed('the mirror setting changed'), 'the follower says why it stopped')
    follower.set_mode('follower')

    mid = #sent
    follow_to_first_answer()
    follower.command({ '/tracker', 'mirror', 'leader' })
    eq(read_u32(sent[#sent].data, 9), 0x40000000, 'changing the role partway backs out')
    eq(#sent, mid + 3, 'with one packet')
    follower.command({ '/tracker', 'mirror', 'follower' })

    mid = #sent
    follow_to_first_answer()
    follower.unload()
    eq(#sent, mid + 3, 'unloading partway sends one more packet')
    eq(read_u32(sent[#sent].data, 9), 0x40000000, 'which backs out')

    -- In the final wait, a stop or a timeout backs out too.
    mid = #sent
    follow_to_first_answer()
    ents[20].status = 4
    tick(follower, 0.3)
    eq(read_u32(sent[#sent].data, 9), 0x80000012, 'the pick went out')
    follower.command({ '/tracker', 'mirror', 'stop' })
    eq(#sent, mid + 4, 'a stop in the final wait sends one more packet')
    eq(read_u32(sent[#sent].data, 9), 0x40000000, 'which backs out')
    ents[20].status = 0
    mid = #sent
    follow_to_first_answer()
    ents[20].status = 4
    tick(follower, 0.3)
    tick(follower, 9)
    truthy(printed('the menu never closed'), 'the final wait times out')
    eq(#sent, mid + 4, 'and the timeout sends one more packet')
    eq(read_u32(sent[#sent].data, 9), 0x40000000, 'which backs out')
    ents[20].status = 0

    -- A page pick that came without targets clears the old ones.
    eq(regime.view().is_active, true, 'the follower still has its old regime')
    lead_pick({ page_text = false })
    who = alt
    tick(follower, 1)
    tick(follower, 1)
    menu_in(follower, 600, 61)
    tick(follower)
    tick(follower, 0.2)
    tick(follower, 0.3)
    tick(follower, 1.5)
    eq(regime.view().is_active, false, 'a page pick without targets clears the old regime')
    truthy(printed('targets did not come with the pick'), 'the follower says so')

    -- With nothing being followed, stop backs out of the last book it blocked.
    local reset_at = #sent
    follower.command({ '/tracker', 'mirror', 'stop' })
    eq(#sent, reset_at + 1, 'stop with nothing being followed sends one packet')
    eq(read_u32(sent[#sent].data, 5), 17000600, 'to the book the follower last followed at')
    eq(read_u32(sent[#sent].data, 9), 0x40000000, 'which backs out')
    eq(read_u16(sent[#sent].data, 19), 61, 'of its menu')
    truthy(printed('backed out of the last book menu (61)'), 'stop says what it did')
    follower.on_packet_in({ id = 0x00B, data = '' })
    follower.command({ '/tracker', 'mirror', 'stop' })
    eq(#sent, reset_at + 1, 'after zoning there is no book to back out of')
    truthy(printed('nothing to stop'), 'and stop says so')

    -- Tracker hands its own events to the mirror.
    local mirror_cfg = dailies.settings().mirror
    eq(type(mirror_cfg), 'table', 'the settings carry a mirror table')
    eq(mirror_cfg.enabled, false, 'Tracker ships with the mirror off')
    eq(command({ '/tracker', 'mirror', 'follower' }).blocked, true, '/tracker mirror is handled')
    eq(mirror_cfg.role, 'follower', '/tracker mirror follower sets the role')
    command({ '/at', 'mirror', 'leader' })
    eq(mirror_cfg.role, 'leader', '/at mirror works too')
    command({ '/tracker', 'mirror', 'strict', 'off' })
    eq(mirror_cfg.strict, false, 'strict can be turned off')
    command({ '/tracker', 'mirror', 'strict', 'on' })
    eq(mirror_cfg.strict, true, 'and back on')
    command({ '/tracker', 'mirror', 'only', 'Seekey' })
    eq(mirror_cfg.only, 'Seekey', 'only names the leader to follow')
    command({ '/tracker', 'mirror', 'only', 'any' })
    eq(mirror_cfg.only, '', 'any clears the name')

    package.loaded['lib.mirror'] = nil
    package.loaded['lib.mirror_transport'] = nil
    os.execute('rmdir /s /q "' .. temp .. '" >nul 2>&1')
    world.install = old_install
    world.zone = 34
    local _ = leader_cfg
end
mirror_checks()

AshitaCore.GetMemoryManager = old_memory
AshitaCore.GetResourceManager = old_resources
AshitaCore.GetPacketManager = old_packets
finish()
