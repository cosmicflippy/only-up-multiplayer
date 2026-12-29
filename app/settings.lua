-- ============================================================================
--  Makes the game's own settings menu remember what it forgets.
--
--  Faults in the game itself (seen in the July 4, 2023 build, also in single player):
--   * Mouse sensitivity, Invert Mouse Y and Sound volume are never written to disk,
--     and every new level starts with the standard values again.
--   * Opening the menu in a level shows the sideways and up/down speeds added
--     together, so saving again changes the sensitivity.
--   * Invert Mouse Y sets the up/down speed to -1 whatever the sensitivity is.
--   * Every level sets its own frame limit, ignoring the chosen one.
--  It also turns off the engine's mouse smoothing, which makes the view lag behind the hand.
--  This keeps the chosen values in settings.txt and puts them back when needed.
--  A setting the player never touched is left as the game has it.
-- ============================================================================
local Settings = {}

local TICK_MS   = 50
local SETTLE    = 5             -- ticks after opening before changes count
local MENU      = "OU_SettingsWB_C"
local MENU_PATH = "/Game/Maps/MENU_MAP/UI_MENUS/OU_SettingsWB.OU_SettingsWB_C"
local EVENT     = MENU_PATH .. ":BndEvt__OU_SettingsWB_"
local ON_SAVE   = EVENT .. "AcceptSettings_K2Node_ComponentBoundEvent_15_OnButtonClickedEvent__DelegateSignature"
local ON_CANCEL = EVENT .. "DeclineSettings_K2Node_ComponentBoundEvent_16_OnButtonClickedEvent__DelegateSignature"
local UP_DOWN, SIDEWAYS = "LookUp/DownRate", "LookLeftRightRate"

local net
local now = {}              -- sensitivity, invert, volume, zoom (nil = never chosen)
local before = {}           -- the same, as it was when the menu opened: for Cancel
local open = nil            -- the settings menu on screen: { menu, key, shown = {} }
local hooked = false
local world = nil           -- address of the level the volume was last set in

local function valid(o) return net.valid(o) end
local function copy(t) return { sensitivity = t.sensitivity, invert = t.invert, volume = t.volume, zoom = t.zoom } end
local function same(a, b) return math.abs(a - b) < 0.0005 end

-- -------------------------------------------------------------------- on disk
local function path() return net.root .. "settings.txt" end
local function load()
    local f = io.open(path(), "r")
    if not f then return end
    for line in f:lines() do
        local key, value = line:match("^(%a+)%s*=%s*(%S+)")
        if key == "invert" then now.invert = value == "true"
        elseif key == "sensitivity" or key == "volume" or key == "zoom" then now[key] = tonumber(value) end
    end
    f:close()
end
local written = nil
local function save()
    local lines = {}
    for _, key in ipairs({ "sensitivity", "invert", "volume", "zoom" }) do
        if now[key] ~= nil then lines[#lines + 1] = key .. " = " .. (key == "invert" and tostring(now[key]) or string.format("%.4f", now[key])) end
    end
    local text = table.concat(lines, "\n") .. "\n"
    if text == written or #lines == 0 then return end
    local f, err = io.open(path(), "w")
    if not f then error("settings could not be saved: " .. tostring(err)) end
    f:write(text)
    f:close()
    written = text
    net.log("settings saved: " .. table.concat(lines, ", "))
end

-- ------------------------------------------------------------- into the game
local function applyLook(pc)
    local me = pc.Pawn
    if not valid(me) or (now.sensitivity == nil and now.invert == nil) then return end
    if not me:GetFullName():find("^ALS_AnimMan_CharacterBP1_C") then return end
    local speed = now.sensitivity or math.abs(me[SIDEWAYS])
    local vertical = now.invert and -speed or speed
    if not same(me[SIDEWAYS], speed) then me[SIDEWAYS] = speed end
    if not same(me[UP_DOWN], vertical) then me[UP_DOWN] = vertical end
end

local function turnOffSmoothing()
    local input = StaticFindObject("/Script/Engine.Default__InputSettings")
    if input.bEnableMouseSmoothing then
        input.bEnableMouseSmoothing = false
        net.log("mouse smoothing is off")
    end
end

local function soundAsset(class, name)
    for _, o in ipairs(FindAllOf(class) or {}) do
        if valid(o) and o:GetFName():ToString() == name then return o end
    end
    error("sound setting '" .. name .. "' not found in the game")
end
local function applyVolume(pc)
    if now.volume == nil then return end
    local here = pc:GetWorld()
    if world == here:GetAddress() then return end
    world = here:GetAddress()
    -- The same request the menu's own slider makes.
    StaticFindObject("/Script/Engine.Default__GameplayStatics"):SetSoundMixClassOverride(here,
        soundAsset("SoundMix", "SoundMix_1"), soundAsset("SoundClass", "ALLSOUNDS"), now.volume, 1, 1, true)
end

local function applyFrameLimit(pc)
    local user = FindFirstOf("GameUserSettings")
    if not valid(user) then return end
    local chosen = user:GetFrameRateLimit()
    if not (chosen >= 20) then return end       -- 0 = never chosen
    local lib = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    if math.abs(lib:GetConsoleVariableFloatValue("t.MaxFPS") - chosen) > 0.5 then
        lib:ExecuteConsoleCommand(pc:GetWorld(), string.format("t.MaxFPS %d", math.floor(chosen + 0.5)), pc)
    end
end

-- ------------------------------------------------------------------ the menu
local function findOpenMenu()
    for _, u in ipairs(FindAllOf(MENU) or {}) do
        if valid(u) and u:GetFullName():find("GameEngine_", 1, true) and u:IsVisible() then return u end
    end
end

-- Puts the real values into the menu.
local function fill(pc)
    local u, me = open.menu, pc.Pawn
    local speed = now.sensitivity
    if speed == nil then
        speed = 1
        if valid(me) and me:GetFullName():find("^ALS_AnimMan_CharacterBP1_C") then speed = math.min(math.abs(me[SIDEWAYS]), 1) end
    end
    u.Slider_190:SetValue(speed)
    u.sensetivity = speed
    u.CheckBox_82:SetIsChecked(now.invert == true)
    if now.volume ~= nil then
        u.SliderSOUND:SetValue(now.volume)
        u.Value = now.volume
    end
    open.shown = { sensitivity = u.Slider_190:GetValue(), invert = u.CheckBox_82:IsChecked(), volume = u.SliderSOUND:GetValue() }
end

-- Whatever differs from what was put there has been changed by the player.
local function readChanges()
    local u, shown = open.menu, open.shown
    local s, i, v = u.Slider_190:GetValue(), u.CheckBox_82:IsChecked(), u.SliderSOUND:GetValue()
    if not same(s, shown.sensitivity) and s >= 0 and s <= 1 then now.sensitivity, shown.sensitivity = s, s end
    if i ~= shown.invert then now.invert, shown.invert = i, i end
    if not same(v, shown.volume) and v >= 0 and v <= 1.5 then now.volume, shown.volume = v, v end
end

local function hookButtons()
    if hooked then return end
    hooked = true
    net.try("settings Save button", function()
        RegisterHook(ON_SAVE, function() net.try("saving settings", function()
            if open and valid(open.menu) then readChanges() end
            save()
            before = copy(now)
        end) end)
    end)
    net.try("settings Cancel button", function()
        RegisterHook(ON_CANCEL, function() net.try("cancelling settings", function()
            now = copy(before)
            world = nil                     -- sets the old volume again
            local pc = net.controller()
            if pc and open and valid(open.menu) then fill(pc) end
            save()
        end) end)
    end)
end

local function watchMenu(pc)
    local u = findOpenMenu()
    if not u then
        -- Closed without Save or Cancel: the game keeps changes then, so they are kept here too.
        if open then open = nil save() end
        return
    end
    local key = u:GetAddress()
    if not open or open.key ~= key then
        hookButtons()
        before = copy(now)
        open = { menu = u, key = key, age = 0 }
    end
    open.age = open.age + 1
    if open.age <= SETTLE then
        fill(pc)            -- the game is still filling its menu, which is not a change by the player
    else
        readChanges()
    end
end

-- Used by zoom.lua. The zoom is not in the game's menu, but is kept in the same file.
function Settings.zoom() return now.zoom end
function Settings.keepZoom(level)
    now.zoom, before.zoom = level, level
    save()
end

function Settings.start(api)
    net = api
    net.try("loading settings", load)
    local n = 0
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("settings", function()
        local pc = net.controller()
        if not pc then return end
        n = n + 1
        if open or n % 3 == 0 then net.try("settings menu", function() watchMenu(pc) end) end
        net.try("mouse settings", function() applyLook(pc) end)
        net.try("sound volume", function() applyVolume(pc) end)
        if n % 10 == 0 then net.try("mouse smoothing", turnOffSmoothing) end
        if n % 10 == 0 then net.try("frame limit", function() applyFrameLimit(pc) end) end
    end) end)
end

return Settings
