-- ============================================================================
--  What players know about each other: the height panel, milestones, and each
--  player's game speed (slow motion).
--
--  The host works out everyone's milestone and shares it, with their speed, in a
--  number the engine already sends to all players: the unused "score".
--      score = 100000 * stop + 1000 * milestone number + detail
--      stop: 0 = playing (detail = speed in percent), 1 = in the pause menu,
--            2 = stopped, waiting for others (detail = seconds left, 0 = not known yet)
--  Joined players tell the host their speed and pausing through an engine request that the
--  game does not use (ServerCamera). Problems go to the log only.
-- ============================================================================
local Players = {}
local Ui = require("ui")
local Trophies = require("trophies")

local TICK_MS      = 50
local START_Z      = -2838      -- height of a character standing at the start
local MIN_RADIUS   = 1000       -- a milestone counts within 10 m sideways, or its own radius if larger...
local MIN_HEIGHT, MAX_HEIGHT = 500, 1000   -- ...and within 5 to 10 m of its height
local MAX_NAME     = 16
local MAX_ROWS     = 4
local SPEED_PREFIX = "OUMP_"
local STOP_UNIT    = 100000
local PLAYING, IN_MENU, WAITING = 0, 1, 2
local STOPPED_SPEED = 0.0005    -- practically standing still, also in mid-air
local IGNORE_BELOW = 0.5        -- seconds; not worth making anybody wait for
local PAUSE_MENUS  = { "PAuseMenuWB_ou", "PauseMenuOptionMenuWB_OU", "PauseMenuToMainMenuWB" }
local NOT_CLICKABLE, COLLAPSED = Ui.NOT_CLICKABLE, Ui.COLLAPSED

local net                   -- functions supplied by main.lua
local milestones = {}
local original = nil         -- the milestones of the original climb
local startZ = START_Z      -- where this map counts as 0 m
local ownMap = false        -- true on a map built by course.lua
local best = {}             -- host: player state address -> furthest milestone number
local speeds = {}           -- host: joined player's controller address -> speed
local pausing = {}          -- host: joined player's controller address -> true while paused
local lastSeen = {}         -- player state address -> milestone already shown
local firstSeen = {}        -- player state address -> when that player appeared
local NEWS_AFTER = 12       -- seconds; until then a player may still be put back at an old milestone
local mine = 0              -- this player's own furthest milestone
local followers = {}        -- parts that look at the player list too: { what, tick, reset }
local tickedAt = nil
local joined = {}           -- host: player state address -> true once stopped in the current pause
local owed = {}             -- host: player state address -> seconds played while somebody was paused
local pauseOn = false       -- host: somebody is in the pause menu
local lastClock = nil
local frozen = false        -- true while this PC's own game is stopped
local ownSpeed = 1          -- this PC's speed from before it was stopped
local inputOff = false
local promptSince = nil
local sent = nil            -- joined player: last speed and pausing told to the host
local sendInterval = nil    -- the game's own value, before any change
local panel = nil

local function valid(o) return net.valid(o) end
local function addr(o) return o:GetAddress() end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end

-- ---------------------------------------------------------------- milestones
local function loadMilestones()
    local f = io.open(net.files .. "checkpoints.txt", "r")
    if not f then net.log("milestones: checkpoints.txt is missing, run the installer again") return end
    for line in f:lines() do
        if not line:match("^%s*#") and line:match("%S") then
            local name, x, y, z, r = line:match("^%s*(.-)%s*|%s*(%-?[%d%.]+)%s*|%s*(%-?[%d%.]+)%s*|%s*(%-?[%d%.]+)%s*|%s*([%d%.]+)%s*$")
            if name then
                r = tonumber(r)
                milestones[#milestones + 1] = {
                    name = name, x = tonumber(x), y = tonumber(y), z = tonumber(z),
                    side = math.max(r, MIN_RADIUS), up = math.min(math.max(r, MIN_HEIGHT), MAX_HEIGHT),
                }
            else
                net.log("milestones: can't read this line: " .. line)
            end
        end
    end
    f:close()
    table.sort(milestones, function(a, b) return a.z < b.z end)
    net.log("milestones: " .. #milestones)
end

-- The last milestone is the zone at the spaceship that starts the ending.
local ending = nil
local function atEnding(pawn)
    if not valid(ending) then ending = FindFirstOf("exitGame_C") end
    return valid(ending) and valid(ending.Box) and ending.Box:IsOverlappingActor(pawn)
end

-- Highest milestone at this place, or 0.
local BELOW, ABOVE = 60, 250    -- on such a map: standing on the object, or jumping there
local function milestoneAt(p, pawn)
    if ownMap then
        for i = #milestones, 1, -1 do
            local m = milestones[i]
            if p.Z > m.z - BELOW and p.Z < m.z + ABOVE and (p.X - m.x) ^ 2 + (p.Y - m.y) ^ 2 <= m.near ^ 2 then return i end
        end
        return 0
    end
    if p.Z > milestones[#milestones].z - 1000 then return atEnding(pawn) and #milestones or 0 end
    for i = #milestones, 1, -1 do
        local m = milestones[i]
        if math.abs(p.Z - m.z) <= m.up and (p.X - m.x) ^ 2 + (p.Y - m.y) ^ 2 <= m.side ^ 2 then return i end
    end
    return 0
end

-- ------------------------------------------------------------------- players
local function encode(p)
    local detail = p.stop == PLAYING and math.floor(math.min(math.max(p.speed, 0.01), 9.99) * 100 + 0.5) or math.min(math.ceil(p.left), 999)
    return p.stop * STOP_UNIT + p.milestone * 1000 + detail
end
local function decode(score, p)
    local n = math.floor(score + 0.5)
    local detail = n % 1000
    p.stop, p.milestone = n // STOP_UNIT, n % STOP_UNIT // 1000
    p.speed = p.stop == PLAYING and detail > 0 and detail / 100 or 1
    p.left = p.stop == PLAYING and 0 or detail
end
function Players.shorten(name)
    local n = utf8.len(name)
    if not n or n <= MAX_NAME then return name end
    return name:sub(1, utf8.offset(name, MAX_NAME) - 1) .. "..."
end

-- Every player with a character: { pawn, state, mine, name, z, milestone, speed }
local function collect(role, pc, mySpeed, iPause)
    local list, me = {}, pc.Pawn
    if not valid(me) then return list end
    for _, pawn in ipairs(FindAllOf("Character") or {}) do
        if valid(pawn) and addr(pawn:GetClass()) == addr(me:GetClass()) and valid(pawn.PlayerState) then
            local state = pawn.PlayerState
            local l = pawn:K2_GetActorLocation()
            local p = { pawn = pawn, state = state, mine = addr(pawn) == addr(me), name = Players.shorten(state:GetPlayerName():ToString()), z = l.Z, id = state.PlayerId }
            if role == "host" then
                local key = addr(state)
                local now, before = milestoneAt(l, pawn), best[key] or 0
                if now > before then
                    best[key] = now
                    net.log("milestone " .. now .. " (" .. milestones[now].name .. ") reached by " .. (p.mine and "you" or "another player"))
                end
                p.milestone = best[key] or 0
                p.speed = p.mine and mySpeed or (valid(pawn.Controller) and speeds[addr(pawn.Controller)] or 1)
                p.menu = p.mine and iPause or (not p.mine and valid(pawn.Controller) and pausing[addr(pawn.Controller)]) or false
            else
                decode(state.Score, p)
                if p.mine then p.speed = mySpeed end
            end
            list[#list + 1] = p
        end
    end
    return list
end

-- ---------------------------------------------------------------- fair pauses
-- Whoever opens the pause menu stops at once. The others keep playing and choose
-- themselves when to stop, so that nobody is stopped in the middle of a jump. The
-- seconds they played on are counted. When every pause menu is closed again, each
-- of them stands still for that long, so nobody gains time.
local function shareStops(list)
    local clock = os.clock()
    local dt = math.min(clock - (lastClock or clock), 5)
    lastClock = clock
    local on = false
    for _, p in ipairs(list) do on = on or p.menu end
    if on and not pauseOn then
        for key, seconds in pairs(owed) do if seconds > 0 then joined[key] = true end end   -- still standing from last time
    end
    -- Only the difference between players matters. This also clears it for a player left alone.
    local least, kept = math.huge, {}
    for _, p in ipairs(list) do
        local key = addr(p.state)
        if p.menu then joined[key] = true end
        kept[key] = (owed[key] or 0) + (on and not joined[key] and dt or 0)
        least = math.min(least, kept[key])
    end
    for key, seconds in pairs(kept) do
        seconds = seconds - least
        if pauseOn and not on and seconds < IGNORE_BELOW then seconds = 0 end
        kept[key] = seconds
    end
    if pauseOn and not on then
        joined = {}
        for _, p in ipairs(list) do
            if kept[addr(p.state)] > 0 then net.log(string.format("pause over: %s for %.1f s", p.mine and "you stand still" or "another player stands still", kept[addr(p.state)])) end
        end
    end
    owed, pauseOn = kept, on
    for _, p in ipairs(list) do
        local key = addr(p.state)
        p.stop, p.left = PLAYING, 0
        if p.menu then p.stop = IN_MENU
        elseif on then if joined[key] then p.stop = WAITING end
        elseif owed[key] > 0 then
            p.stop, p.left = WAITING, owed[key]
            owed[key] = math.max(owed[key] - dt, 0)
        end
        local score = encode(p)
        if p.state.Score ~= score then
            p.state.Score = score
            p.state:ForceNetUpdate()
        end
    end
end

-- Stops or releases only this PC's own game. The engine's real pause is not used,
-- because on the host it would also hold up everybody else.
local function holdOwnGame(role, pc, stop)
    local world = pc:GetWorld()
    if role == "host" and statics():IsGamePaused(world) then statics():SetGamePaused(world, false) end
    local speed = statics():GetGlobalTimeDilation(world)
    local still = speed < STOPPED_SPEED * 1.5
    if stop and not still then
        ownSpeed = speed
        statics():SetGlobalTimeDilation(world, STOPPED_SPEED)
    elseif not stop and still then
        statics():SetGlobalTimeDilation(world, ownSpeed)
    end
    if stop ~= frozen then
        frozen = stop
        net.log(stop and "your game is stopped" or "your game continues")
    end
end

-- Without an open menu, a stopped player's key presses would pile up and all happen at the end.
local function holdInput(pc, off)
    if off == inputOff then return end
    inputOff = off
    if off then pc.Pawn:DisableInput(pc) else pc.Pawn:EnableInput(pc) end
end

local function names(list, test)
    local n = {}
    for _, p in ipairs(list) do if not p.mine and test(p) then n[#n + 1] = p.name end end
    return #n > 0 and table.concat(n, ", ") or nil
end
local function clockText(seconds) return string.format("%d:%02d", seconds // 60, math.floor(seconds % 60)) end

-- What the notice on screen should say, or nil for none.
local function notice(list, me, iPause)
    local inMenu = names(list, function(p) return p.stop == IN_MENU end)
    if iPause or me.stop ~= PLAYING or not inMenu then promptSince = nil end
    if iPause then return nil end
    if me.stop == PLAYING then
        if inMenu then
            promptSince = promptSince or os.clock()
            return { title = inMenu .. " paused", big = clockText(os.clock() - promptSince), small = "Press Esc to pause too" }
        end
        local longest = 0
        for _, p in ipairs(list) do if p.stop == WAITING then longest = math.max(longest, p.left) end end
        local waiting = names(list, function(p) return p.stop == WAITING and p.left > 0 end)
        return waiting and { title = waiting .. " can move in", big = clockText(math.ceil(longest)), small = "Making up for the pause" }
    end
    if me.left > 0 then return { stopped = true, title = "You can move in", big = clockText(math.ceil(me.left)), small = "Making up for the time you kept playing" } end
    return { stopped = true, title = "Paused", big = "", small = inMenu and "Waiting for " .. inMenu or "" }
end

-- --------------------------------------------------------------- slow motion
-- Each PC runs at its own speed, so a character controlled from another PC has to
-- run at that player's speed here. Otherwise this PC guesses its movement too far
-- ahead (or too short) and keeps correcting it, which looks like shaking.
local function matchSpeeds(role, pc, list, mySpeed, iPause)
    local here = frozen and STOPPED_SPEED or mySpeed
    for _, p in ipairs(list) do
        if not p.mine then
            local factor = (p.stop ~= PLAYING and STOPPED_SPEED or p.speed) / here
            if math.abs(p.pawn.CustomTimeDilation - factor) > 0.001 then p.pawn.CustomTimeDilation = factor end
        end
        -- The host's own slow motion would also slow down how often it sends updates.
        if role == "host" then
            local rate = 100 / math.min(here, 1)
            if math.abs(p.pawn.NetUpdateFrequency - rate) > 0.5 then p.pawn.NetUpdateFrequency = rate end
            -- With the host stopped, the engine's own schedule stands still as well.
            if frozen then p.pawn:ForceNetUpdate() p.state:ForceNetUpdate() end
        end
    end
    -- Without the game state, the game never starts for somebody who joins, and they can't move.
    if role == "host" and frozen then
        local state = FindFirstOf("GameStateBase")
        if valid(state) then state:ForceNetUpdate() end
    end
    if role ~= "join" then return end
    -- A slowed player sends its position far less often (the engine applies the slow
    -- motion twice), so the interval is shortened to keep the normal rate.
    local limits = StaticFindObject("/Script/Engine.Default__GameNetworkManager")
    sendInterval = sendInterval or limits.ClientNetSendMoveDeltaTime
    local wanted = sendInterval * math.min(mySpeed, 1) ^ 2
    if math.abs(limits.ClientNetSendMoveDeltaTime - wanted) > 0.00001 then limits.ClientNetSendMoveDeltaTime = wanted end
    local percent = math.floor(mySpeed * 100 + 0.5)
    local news = SPEED_PREFIX .. (iPause and "P" or "") .. percent
    if news ~= sent then
        sent = news
        pc:ServerCamera(FName(news))
    end
end

local function listenForSpeeds()
    RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
        net.try("player speed", function()
            local pause, percent = mode:get():ToString():match("^" .. SPEED_PREFIX .. "(P?)(%d+)$")
            if percent then
                local key = addr(self:get())
                speeds[key] = math.min(math.max(tonumber(percent), 1), 999) / 100
                pausing[key] = pause == "P" or nil
            end
        end)
    end)
end

-- ------------------------------------------------------------------- pausing
-- Includes the pages reached from the pause menu, such as the settings.
local function pauseMenuOpen()
    local game = FindFirstOf("OU_GAME_INSTANCE_C")
    if not valid(game) then return false end
    for _, name in ipairs(PAUSE_MENUS) do
        local w = game[name]
        if valid(w) and w:IsInViewport() then return true end
    end
    return false
end
-- A stopped player's keys are off, but they must still be able to open their own menu, for example to leave.
-- Checked every frame, so that a quick tap is not missed. An open menu swallows the
-- key's release, so "down" can be out of date and a new press is looked for as well.
local escapeWasDown = false
local function everyFrame()
    local role, connected = net.state()
    if not connected then return end
    local mine = (role == "host" or frozen) and net.controller()
    -- Also when the game changes the speed by itself while stopped: other characters are sped up here then.
    if mine and valid(mine.Pawn) and (frozen or statics():IsGamePaused(mine:GetWorld())) then holdOwnGame(role, mine, true) end
    if not frozen then escapeWasDown = true return end
    local pc = net.controller()
    if not pc then return end
    local key = { KeyName = FName("Escape") }
    local down = pc:IsInputKeyDown(key)
    if (pc:WasInputKeyJustPressed(key) or down and not escapeWasDown) and not pauseMenuOpen() then
        local game = FindFirstOf("OU_GAME_INSTANCE_C")
        if valid(game) then game["Show Pause Menu"](game) end
    end
    escapeWasDown = down
end

-- --------------------------------------------------------------- milestones shown
local function announceMilestones(list)
    for _, p in ipairs(list) do
        local key = addr(p.state)
        local before = lastSeen[key]
        firstSeen[key] = firstSeen[key] or os.clock()
        -- At first this only takes note, so nobody sees old news about late joiners and continued climbs.
        if not Ui.quiet and before and p.milestone > before and milestones[p.milestone] and os.clock() - firstSeen[key] > NEWS_AFTER then
            Ui.announce(milestones[p.milestone].name .. " reached", p.name)
        end
        lastSeen[key] = p.milestone
    end
end

-- --------------------------------------------------------------------- panel
local function buildPanel(pc)
    local construct = Ui.construct
    local widget, tree = Ui.newWidget(pc)
    local function label(size, alpha) return Ui.label(tree, { size = size, alpha = alpha }) end
    local canvas = construct("CanvasPanel", tree)
    tree.RootWidget = canvas
    local column = construct("VerticalBox", tree)
    -- A faint dark backing keeps the text readable in front of bright scenery.
    local backing = construct("Border", tree)
    backing:SetBrushColor({ R = 0, G = 0, B = 0, A = 0.35 })
    backing:SetPadding({ Left = 14, Top = 6, Right = 18, Bottom = 6 })
    backing:SetContent(column)
    local slot = canvas:AddChildToCanvas(backing)
    slot:SetAnchors({ Minimum = { X = 0, Y = 0.5 }, Maximum = { X = 0, Y = 0.5 } })
    slot:SetAlignment({ X = 0, Y = 0.5 })
    slot:SetPosition({ X = 28, Y = -60 })
    slot:SetAutoSize(true)
    local rows = {}
    for i = 1, MAX_ROWS do
        local row = construct("HorizontalBox", tree)
        local height = construct("SizeBox", tree)
        height:SetWidthOverride(104)
        local r = { row = row, height = label(18, 1), name = label(14, 1), prize = Ui.label(tree, { size = 11, color = { 1, 0.8, 0.35 } }), place = label(11, 0.8), shown = {} }
        height:AddChild(r.height)
        row:AddChildToHorizontalBox(height):SetVerticalAlignment(2)
        local words = construct("VerticalBox", tree)
        local title = construct("HorizontalBox", tree)
        title:AddChildToHorizontalBox(r.name):SetVerticalAlignment(2)
        local beside = title:AddChildToHorizontalBox(r.prize)
        beside:SetVerticalAlignment(2)
        beside:SetPadding({ Left = 10, Top = 0, Right = 0, Bottom = 0 })
        r.prize:SetVisibility(COLLAPSED)
        words:AddChildToVerticalBox(title)
        words:AddChildToVerticalBox(r.place)
        row:AddChildToHorizontalBox(words):SetVerticalAlignment(2)
        column:AddChildToVerticalBox(row):SetPadding({ Left = 0, Top = 5, Right = 0, Bottom = 5 })
        row:SetVisibility(COLLAPSED)
        rows[i] = r
    end
    widget:SetVisibility(NOT_CLICKABLE)
    widget:AddToViewport(0)
    net.log("height panel shown")
    return { widget = widget, rows = rows, world = addr(pc:GetWorld()) }
end

-- Only touches the screen when something changed.
local function show(r, key, value, fn)
    if r.shown[key] ~= value then
        r.shown[key] = value
        fn(value)
    end
end

local function drawPanel(pc, list)
    if panel and (panel.world ~= addr(pc:GetWorld()) or not valid(panel.widget)) then panel = nil end
    if not panel then panel = buildPanel(pc) end
    for _, p in ipairs(list) do p.metres = math.max(0, math.floor((p.z - startZ) / 100 + 0.5)) end
    table.sort(list, function(a, b)
        if a.metres ~= b.metres then return a.metres > b.metres end
        if a.name ~= b.name then return a.name < b.name end
        return a.mine and not b.mine
    end)
    for i, r in ipairs(panel.rows) do
        local p = list[i]
        show(r, "visible", p and NOT_CLICKABLE or COLLAPSED, function(v) r.row:SetVisibility(v) end)
        if p then
            show(r, "height", p.metres .. " m", function(v) r.height:SetText(FText(v)) end)
            show(r, "name", p.name, function(v) r.name:SetText(FText(v)) end)
            show(r, "prize", Trophies.of(p.id) or "", function(v) r.prize:SetText(FText(v)) r.prize:SetVisibility(v == "" and COLLAPSED or NOT_CLICKABLE) end)
            show(r, "place", p.stop == IN_MENU and "Paused" or p.stop == WAITING and "Waiting" or milestones[p.milestone] and milestones[p.milestone].name or "Start", function(v) r.place:SetText(FText(v)) end)
            show(r, "opacity", p.mine and 1 or 0.8, function(v) r.row:SetRenderOpacity(v) end)
        end
    end
end

-- ---------------------------------------------------------------------- loop
function Players.reset()
    best, speeds, pausing, lastSeen, sent, panel, frozen = {}, {}, {}, {}, nil, nil, false
    firstSeen, mine, tickedAt = {}, 0, nil
    for _, f in ipairs(followers) do net.try(f.what, f.reset) end
    joined, owed, pauseOn, lastClock, ownSpeed, inputOff, promptSince = {}, {}, false, nil, 1, false, nil
    Ui.reset()
end

-- true while this player's game stands still
function Players.stopped() return frozen end

-- tick(role, controller, list, own entry, seconds passed), for every new player list
function Players.follow(what, tick, reset) followers[#followers + 1] = { what = what, tick = tick, reset = reset } end
function Players.startZ() return startZ end
-- { milestones, startZ } of another map, or nil for the original climb
function Players.useMap(map)
    original = original or milestones
    milestones, startZ, ownMap, best = map and map.milestones or original, map and map.startZ or START_Z, map ~= nil, {}
end
function Players.clearMilestones() best = {} end

-- For climb.lua.
function Players.milestones() return milestones end
function Players.ownMilestone() return mine end
-- host: a player continues a climb in which they had already reached this milestone
function Players.giveMilestone(state, number)
    if milestones[number] then best[addr(state)] = math.max(best[addr(state)] or 0, number) end
end

local function tick()
    local role, connected = net.state()
    if not connected then return end
    local pc = net.controller()
    if not pc or not valid(pc.Pawn) then return end
    local global = statics():GetGlobalTimeDilation(pc:GetWorld())
    local mySpeed = (global < STOPPED_SPEED * 1.5 and ownSpeed or global) * pc.Pawn.CustomTimeDilation
    if not (mySpeed > 0.001) then return end
    local iPause = pauseMenuOpen()
    local list = net.try("player list", function() return collect(role, pc, mySpeed, iPause) end)
    if not list then return end
    local me
    for _, p in ipairs(list) do if p.mine then me = p end end
    if not me then return end
    mine = me.milestone
    if role == "host" and not net.try("fair pause", function() shareStops(list) return true end) then return end
    local stop = iPause or me.stop ~= PLAYING
    net.try("stopping", function() holdOwnGame(role, pc, stop) holdInput(pc, stop and not iPause) end)
    net.try("pause notice", function() Ui.notice(pc, notice(list, me, iPause) or net.warning()) end)
    net.try("matching speeds", function() matchSpeeds(role, pc, list, mySpeed, iPause) end)
    net.try("milestone banner", function() announceMilestones(list) end)
    net.try("name tags", function() Ui.nameTags(pc, list) end)
    net.try("height panel", function() drawPanel(pc, list) end)
    local clock = os.clock()
    local passed = math.min(clock - (tickedAt or clock), 1)
    tickedAt = clock
    for _, f in ipairs(followers) do net.try(f.what, function() f.tick(role, pc, list, me, passed) end) end
end

function Players.start(api)
    net = api
    Ui.start(api)
    net.try("milestones", loadMilestones)
    net.try("speed sharing", listenForSpeeds)
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("players", tick) end)
    LoopInGameThreadWithDelay(1, function() net.try("every frame", everyFrame) end)
end

return Players
