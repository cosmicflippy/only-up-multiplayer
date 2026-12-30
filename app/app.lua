-- ============================================================================
--  Only Up! Multiplayer  (UE4SS v4 Lua mod)
--
--  Uses Unreal Engine's own multiplayer. This file hosts, joins and leaves, and keeps
--  characters, controls and camera working. The other files add the rest. What happens
--  is written to log_idle.txt, log_host.txt and log_join.txt.
--  Started by Scripts\main.lua, which also fetches updates.
-- ============================================================================

local ROOT, FILES, VERSION = ...     -- mod folder, this version's folder, its number

local LEVEL      = "/Game/Maps/Only_UP"
local MENU       = "/Game/Maps/MENU_MAP/OU_MAIN_MENU"
local TICK_MS    = 1000
local GIVE_UP    = 120     -- seconds before a host/join attempt counts as failed
local HOST_TICKS = 10      -- seconds of running game before a host attempt has failed
local FIX_AFTER  = 6       -- seconds a joined player may lack a character
local FIX_TRIES  = 3
local MAX_PLAYERS = 4
local players = require("players")       -- height panel, milestones, slow motion
local climb = require("climb")           -- saved climbs, practice

-- ---------------------------------------------------------------------- log
local role    = "idle"      -- idle | host | join
local history = {}

local function log(msg)
    local line = os.date("%H:%M:%S") .. "  " .. tostring(msg)
    print("[OnlyUpMultiplayer] " .. line .. "\n")
    history[#history + 1] = line
    if #history > 14 then table.remove(history, 1) end
    local f = io.open(ROOT .. "log_" .. role .. ".txt", "a")
    if f then f:write(line .. "\n") f:close() end
end

-- Failures are always reported, once per distinct error.
local reported = {}
-- What holds up the picture for a quarter of a second or longer is written down too.
local function try(what, fn)
    local began = os.clock()
    local ok, res = pcall(fn)
    local took = os.clock() - began
    if took > 0.25 then log(string.format("SLOW: %s took %.2f s", what, took)) end
    if ok then return res end
    local text = "ERROR in " .. what .. ": " .. tostring(res):gsub("\r?\n.*", "")
    if not reported[text] then
        reported[text] = true
        log(text)
    end
    return nil
end

-- ------------------------------------------------------------- engine helpers
local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end
local function addr(o) return o:GetAddress() end
local function className(o) return (o:GetClass():GetFullName():gsub("^%S+%s+", "")) end
local function gameplayStatics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end
local function systemLibrary()   return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end

-- Returns the local player's controller, plus every remote player's controller.
local function controllers()
    local mine, others = nil, {}
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if valid(pc) then
            if pc:IsLocalPlayerController() then mine = mine or pc
            elseif valid(pc.Player) then others[#others + 1] = pc end   -- skip players who left
        end
    end
    return mine, others
end

-- This player's own controller. All parts ask for it many times a second, and searching
-- takes a while, so the last answer is kept for a moment.
local KEEP_CONTROLLER = 0.5     -- seconds
local ownController, foundAt = nil, 0
local function controller()
    local clock = os.clock()
    if ownController and clock - foundAt < KEEP_CONTROLLER and valid(ownController) then return ownController end
    ownController, foundAt = (controllers()), clock
    return ownController
end

local function position(actor)
    local l = actor:K2_GetActorLocation()
    return { X = l.X, Y = l.Y, Z = l.Z }
end
local function metres(a, b)
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) / 100
end

-- With Steam support built in, the plain IP driver can't open a port: the engine
-- hands it Steam sockets. Steam's driver has a direct-IP mode ("bIsLanMatch")
-- that avoids this, so it is tried first.
local IP_DRIVER    = "/Script/OnlineSubsystemUtils.IpNetDriver"
local STEAM_DRIVER = "/Script/OnlineSubsystemSteam.SteamNetDriver"
local HOST_DRIVERS = { STEAM_DRIVER, IP_DRIVER }

local function useDriver(driver)
    try("network driver setup", function()
        local engine = FindFirstOf("Engine")
        if not valid(engine) then error("engine object not found") end
        local defs = engine.NetDriverDefinitions
        local found = false
        for i = 1, #defs do
            local def = defs[i]
            if def.DefName:ToString() == "GameNetDriver" then
                found = true
                def.DriverClassName = FName(driver)
                def.DriverClassNameFallback = FName(IP_DRIVER)
                log("network driver set to " .. def.DriverClassName:ToString())
            end
        end
        if not found then error("game has no GameNetDriver definition") end
    end)
    if driver ~= STEAM_DRIVER then return end
    try("Steam driver setup", function()
        local cdo = StaticFindObject("/Script/OnlineSubsystemSteam.Default__SteamNetDriver")
        if not valid(cdo) then log("Steam driver not present in this game") return end
        local conn = cdo.NetConnectionClassName:ToString()
        if conn == "" then
            cdo.NetConnectionClassName = "/Script/OnlineSubsystemSteam.SteamNetConnection"
            conn = cdo.NetConnectionClassName:ToString() .. " (was empty)"
        end
        log("connection type: " .. conn)
        log(string.format("time limits: first contact %.0f s, connected %.0f s", cdo.InitialConnectTimeout, cdo.ConnectionTimeout))
    end)
end

-- Unreal 5.1 can wrongly reject players who join through Steam, because its
-- connection check compares ID numbers that do not match there. This uses the
-- older connection check and turns the ID comparison off. Both sides need it.
local HANDSHAKE = {
    { "net.MinHandshakeVersion", 2 },
    { "net.CurrentHandshakeVersion", 2 },
    { "net.VerifyNetSessionID", 0 },
    { "net.VerifyNetClientID", 0 },
}
local function useSafeHandshake(pc)
    try("connection check setup", function()
        local lib, now = systemLibrary(), {}
        for _, s in ipairs(HANDSHAKE) do
            lib:ExecuteConsoleCommand(pc:GetWorld(), s[1] .. " " .. s[2], pc)
            now[#now + 1] = s[1] .. "=" .. tostring(lib:GetConsoleVariableIntValue(s[1]))
        end
        log("connection check: " .. table.concat(now, ", "))
    end)
end

-- The game silently ignores everyone who connects through Steam unless it has an
-- open online session, so the host needs one. It is a "LAN" session: it is not
-- listed publicly on Steam, and friends still connect by Steam number.
local sessionOpen = false
local function sessionCall(what, className, fn)
    return try(what, function()
        local cdo = StaticFindObject("/Script/OnlineSubsystemUtils.Default__" .. className)
        if not valid(cdo) then error(className .. " not found in this game") end
        local proxy = fn(cdo)
        if not valid(proxy) then error("the game did not start the request") end
        proxy:Activate()
        return true
    end)
end
local function openSession(pc)
    if sessionOpen then return end
    sessionOpen = sessionCall("opening the session", "CreateSessionCallbackProxy", function(cdo)
        return cdo:CreateSession(pc, pc, MAX_PLAYERS, true)      -- players, LAN
    end) == true
    log("session " .. (sessionOpen and "requested" or "NOT opened, nobody will be able to join"))
end
local function closeSession(pc)
    if not sessionOpen then return end
    sessionOpen = false
    if sessionCall("closing the session", "DestroySessionCallbackProxy", function(cdo)
        return cdo:DestroySession(pc, pc)
    end) then log("session closed") end
end

local function openLevel(pc, name, options)
    gameplayStatics():OpenLevel(pc:GetWorld(), FName(name), true, options)
end

-- ------------------------------------------------- local player: input + camera
-- Single-player set-up that multiplayer skips: the menu leaves the game in
-- "menu input" mode, and the camera is only attached to a character on the host.
local setup = { pawn = 0, others = -1, age = 0 }

local function fixInput(pc, pawn)
    try("input mode", function()
        local lib = StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        -- the second parameter only exists in some engine versions
        if not pcall(function() lib:SetInputMode_GameOnly(pc, false) end) then
            lib:SetInputMode_GameOnly(pc)
        end
    end)
    try("mouse cursor", function() pc.bShowMouseCursor = false end)
    try("ignored input", function() pc:ResetIgnoreInputFlags() end)
    try("enable input", function() pawn:EnableInput(pc) end)
end

local function cameraDistance(pc, pawn)
    local l = pc.PlayerCameraManager:GetCameraLocation()
    return metres(position(pawn), { X = l.X, Y = l.Y, Z = l.Z })
end
local function attachCameraDirect(pc, pawn)
    local ok, err = pcall(function() pc.PlayerCameraManager:OnPossess(pawn) end)
    log(ok and "camera attached to your character"
           or "direct camera attach not available: " .. tostring(err):gsub("\r?\n.*", ""))
    return ok
end
local function attachCameraFull(pc, pawn)
    try("camera attach (full)", function()
        pc:ReceivePossess(pawn)
        log("re-ran the game's own character set-up")
    end)
end
local function fixCamera(pc, pawn)
    if not attachCameraDirect(pc, pawn) then attachCameraFull(pc, pawn) end
end

local function describeCamera(pc)
    try("camera details", function()
        local mgr = pc.PlayerCameraManager
        local names = {}
        mgr:GetClass():ForEachFunction(function(f) names[#names + 1] = f:GetFName():ToString() end)
        log("camera type: " .. className(mgr) .. " functions: " .. table.concat(names, ", "))
    end)
end

-- Runs every second. Redone when you get a new character or a player joins,
-- because the joining player's set-up on the host can grab the host's camera.
local function localSetup(pc, pawn, otherCount)
    if setup.pawn ~= addr(pawn) or otherCount > setup.others then
        setup.pawn, setup.age = addr(pawn), 0
    end
    setup.others = otherCount
    setup.age = setup.age + 1
    if setup.age == 2 then
        fixInput(pc, pawn)
        fixCamera(pc, pawn)
    end
    local d = try("camera check", function() return cameraDistance(pc, pawn) end)
    -- "not (d < 30)" also catches an invalid (NaN) camera position
    local bad = d ~= nil and not (d < 30)
    if setup.age == 5 and bad then
        log(string.format("camera is still %.0f m away, trying the full set-up", d))
        attachCameraFull(pc, pawn)
    elseif setup.age == 8 then
        log(bad and string.format("PROBLEM: camera is %.0f m from your character", d) or "camera OK")
        if bad then describeCamera(pc) end
        try("player names", function()
            for _, ps in ipairs(FindAllOf("PlayerState") or {}) do
                if valid(ps) then log("player name: " .. ps:GetPlayerName():ToString()) end
            end
        end)
        try("movement check", function()
            log("movement mode " .. tostring(pawn.CharacterMovement.MovementMode)
                .. ", move input ignored: " .. tostring(pc:IsMoveInputIgnored())
                .. ", paused: " .. tostring(gameplayStatics():IsGamePaused(pc:GetWorld())))
        end)
    end
end

-- ------------------------------------------------- keeping players independent
-- Players pass through each other: every part of a character is normally solid,
-- so others could climb it, stand on it or get stuck. Each PC does this for the
-- other players it sees. Their capsule stays solid to the world, or they would
-- fall through the floor on this PC.
local SOLID_TO = { [0] = true, [1] = true, [5] = true, [6] = true, [7] = true }   -- static, dynamic, physics, vehicle, destructible
local ghosted = {}      -- other player's pawn address -> true

-- The climb feels for movable objects, which includes other players' capsules.
-- Those must stay solid to moving platforms, so they are only hidden from the
-- climb for the instant it checks.
local CLIMB_TRACE, MOVABLE = 2, 1
local climbCapsules, climbPawn, hidden = {}, 0, false
local function setClimbable(response)
    for _, c in ipairs(climbCapsules) do
        if valid(c) then c:SetCollisionResponseToChannel(MOVABLE, response) end
    end
end
local function hookClimb(name, channelAt)
    try("climb check hook", function()
        RegisterHook("/Script/Engine.KismetSystemLibrary:" .. name, function(_, context, ...)
            if #climbCapsules == 0 then return end
            local channel = (select(channelAt, ...)):get()
            if channel ~= CLIMB_TRACE then return end
            try("climb check", function()
                local who = context:get()
                if valid(who) and addr(who) == climbPawn then
                    hidden = true
                    setClimbable(0)
                end
            end)
        end, function()
            if hidden then
                hidden = false
                try("climb check end", function() setClimbable(2) end)
            end
        end)
    end)
end
hookClimb("CapsuleTraceSingle", 5)      -- start, end, radius, half height, channel
hookClimb("SphereTraceSingle", 4)       -- start, end, radius, channel
local function passThrough(myPawn)
    local others = {}
    for _, pawn in ipairs(FindAllOf("Character") or {}) do
        if valid(pawn) and addr(pawn) ~= addr(myPawn) and addr(pawn:GetClass()) == addr(myPawn:GetClass()) then
            others[addr(pawn)] = pawn
        end
    end
    local pawns, capsules = { myPawn }, {}
    for key, pawn in pairs(others) do
        pawns[#pawns + 1] = pawn
        capsules[#capsules + 1] = pawn.CapsuleComponent
        if not ghosted[key] then
            local capsule = pawn.CapsuleComponent
            for ch = 0, 31 do
                if not SOLID_TO[ch] then capsule:SetCollisionResponseToChannel(ch, 0) end
            end
            for _, part in ipairs(FindAllOf("PrimitiveComponent") or {}) do
                if valid(part) and addr(part) ~= addr(capsule) then
                    local owner = part:GetOwner()
                    if valid(owner) and addr(owner) == key then part:SetCollisionEnabled(0) end
                end
            end
            ghosted[key] = true
            log("players now pass through each other")
        end
    end
    climbCapsules, climbPawn = capsules, addr(myPawn)
    -- Also covers moving into each other, whichever of the two is moving.
    for _, a in ipairs(pawns) do
        for _, b in ipairs(pawns) do
            if addr(a) ~= addr(b) then a.CapsuleComponent:IgnoreActorWhenMoving(b, true) end
        end
    end
end

-- The engine sends the host's game speed to everyone, so the host's slow motion
-- slowed all players. Putting the level settings to sleep stops that; each PC then
-- keeps its own speed. A new player still gets the speed once, so reset it.
local DORMANT = 2
local function ownGameSpeed(pc)
    local ws = FindFirstOf("WorldSettings")
    if not valid(ws) then return end
    if role == "host" then
        if ws.NetDormancy ~= DORMANT then
            ws:SetNetDormancy(DORMANT)
            log("slow motion is now separate for each player")
        end
    elseif setup.age == 1 and ws.TimeDilation ~= 1 then
        gameplayStatics():SetGlobalTimeDilation(pc:GetWorld(), 1)
        log("reset the game speed received from the host")
    end
end

-- ------------------------------------------------------------------- commands
local started, connected, failed = 0, false, false
local attempt, ticks = 0, 0
local levelName = ""
local links = 0         -- network connections the host has, even before a player appears
local joinPc = nil       -- the menu controller a join started from
local wentIn = false    -- true once this session has reached the level
local steamMode = false -- true: connect through Steam, false: direct IP (one-PC testing)
local seen = {}         -- remote pawn address -> { pos, moved }
local lacking = {}      -- controller address -> { since, tries }

local function begin(newRole)
    role = newRole
    started, connected, failed = os.time(), false, false
    attempt, ticks = 0, 0
    wentIn, links, joinPc = false, 0, nil
    players.reset()
    setup = { pawn = 0, others = -1, age = 0 }
    seen, lacking, reported, history, ghosted, climbCapsules = {}, {}, {}, {}, {}, {}
end

-- Loading any level while a join is still waiting crashes the game ("Couldn't
-- spawn player"), because the engine loads it as a guest. Cancel the join first.
local function cancelJoin(pc)
    if role ~= "join" or connected then return end
    log("cancelling the join")
    try("cancel join", function() systemLibrary():ExecuteConsoleCommand(pc:GetWorld(), "cancel", pc) end)
    role = "idle"
end

local function tryHosting(pc)
    attempt, ticks = attempt + 1, 0
    local drivers = steamMode and { STEAM_DRIVER } or HOST_DRIVERS
    log("host attempt " .. attempt .. " of " .. #drivers)
    useDriver(drivers[attempt])
    useSafeHandshake(pc)
    if steamMode then openSession(pc) end
    -- Without bIsLanMatch, Steam's driver listens through Steam instead of a UDP port.
    try("host", function() openLevel(pc, LEVEL, steamMode and "listen" or "listen?bIsLanMatch=1") end)
end

local function doCommand(pc, text)
    local verb, arg, climbMode = text:match("^%s*(%S+)%s*(%S*)%s*(.-)%s*$")
    if verb == "host" then
        cancelJoin(pc)
        begin("host")
        climb.choose(climbMode ~= "" and climbMode or "new")
        steamMode = arg == "steam"
        log("---- hosting " .. (steamMode and "through Steam" or "on UDP port 7777") .. " ----")
        tryHosting(pc)
    elseif verb == "join" and (role == "idle" or (role == "join" and failed)) then
        begin("join")
        climb.choose(nil)
        steamMode = arg:match("^steam%.%d+$") ~= nil
        if not arg:match("^[%w%-]+%.[%w%.%-]+:?%d*$") then
            log("FAILED: '" .. arg .. "' is not an address like 203.0.113.5")
            failed = true
            return
        end
        log("---- joining " .. arg .. " (can take a minute) ----")
        useDriver(STEAM_DRIVER)
        useSafeHandshake(pc)
        try("join", function() openLevel(pc, arg, "") end)
    elseif verb == "leave" and role == arg then
        log("leaving")
        cancelJoin(pc)
        closeSession(pc)
        role = "idle"
        try("leave", function() openLevel(pc, MENU, "") end)
    end
end

-- ----------------------------------------------------------- host-side fix-ups
-- The game's character was made for single player. Let each player's own PC
-- decide where they are, otherwise the host keeps pulling them back.
local function trustRemotePawn(pawn)
    try("movement settings", function()
        local move = pawn.CharacterMovement
        if not valid(move) then return end
        move.bIgnoreClientMovementErrorChecksAndCorrection = true
        move.bServerAcceptClientAuthoritativePosition = true
    end)
    try("visibility settings", function() pawn.bAlwaysRelevant = true end)
end

local function giveCharacter(pc, hostPawn)
    local p = position(hostPawn)
    local t = {
        Rotation    = { X = 0, Y = 0, Z = 0, W = 1 },
        Translation = { X = p.X + 120, Y = p.Y, Z = p.Z + 60 },
        Scale3D     = { X = 1, Y = 1, Z = 1 },
    }
    local gs = gameplayStatics()
    local new = gs:BeginDeferredActorSpawnFromClass(hostPawn:GetWorld(), hostPawn:GetClass(), t, 1, nil)
    if not valid(new) then error("the game refused to create a second character") end
    -- Must be off before spawning finishes, or the copy could take over the host.
    new.AutoPossessPlayer = 0
    new.AutoPossessAI = 0
    gs:FinishSpawningActor(new, t)
    local old = pc.Pawn
    pc:Possess(new)
    if valid(old) and addr(old) ~= addr(hostPawn) and addr(old) ~= addr(new) then
        old:K2_DestroyActor()
    end
end

-- ------------------------------------------------------------ watching the game
local function watchPlayer(pawn)
    local pos, key = position(pawn), addr(pawn)
    local rec = seen[key]
    if not rec then
        rec = { pos = pos, moved = false }
        seen[key] = rec
        log("can see another player's character")
    elseif not rec.moved and metres(rec.pos, pos) > 1 then
        rec.moved = true
        log("SUCCESS: the other player's character is moving on this PC")
    end
end

local function watch(pc, others)
    local world = pc:GetWorld()
    local driver = world.NetDriver
    local online = valid(driver) and not systemLibrary():IsStandalone(world)
    local isServer = systemLibrary():IsServer(world)
    online = online and (isServer == (role == "host"))

    -- If Steam is off inside the game, the engine quietly falls back to direct IP.
    if online and steamMode and not failed and className(driver) ~= STEAM_DRIVER then
        failed = true
        log("FAILED: Steam is not active in the game. Close it and start it through Steam")
        try("return to menu", function() openLevel(pc, MENU, "") end)
    end

    if online and not connected and not failed then
        connected = true
        log((role == "host" and "host is up, using " or "connected, using ") .. className(driver))
    elseif connected and not online then
        connected = false
        failed = true
        log("DISCONNECTED")
    elseif not connected and not failed and role == "host" then
        ticks = ticks + 1
        if ticks >= HOST_TICKS then
            log("attempt " .. attempt .. " did not open a port (now in: " .. levelName .. ")")
            if not steamMode and attempt < #HOST_DRIVERS then
                tryHosting(pc)
            else
                failed = true
                log("FAILED: the game would not host")
            end
        end
    elseif not connected and not failed and os.time() - started > GIVE_UP then
        failed = true
        log("FAILED: no answer from the host")
    end

    local myPawn = pc.Pawn
    if not connected or not valid(myPawn) then return end
    localSetup(pc, myPawn, #others)
    try("pass through players", function() passThrough(myPawn) end)
    try("separate slow motion", function() ownGameSpeed(pc) end)

    if role == "host" then
        try("connection count", function()
            local n = #driver.ClientConnections
            if n ~= links then
                links = n
                log("network connections now: " .. n)
            end
        end)
        for _, other in ipairs(others) do
            local pawn, key = other.Pawn, addr(other)
            if valid(pawn) and addr(pawn:GetClass()) == addr(myPawn:GetClass()) then
                lacking[key] = nil
                trustRemotePawn(pawn)
                watchPlayer(pawn)
            else
                local l = lacking[key]
                if not l then
                    l = { since = os.time(), tries = 0 }
                    lacking[key] = l
                    log("player joined, but has " ..
                        (valid(pawn) and ("the wrong character: " .. className(pawn)) or "no character"))
                end
                if os.time() - l.since >= FIX_AFTER and l.tries < FIX_TRIES then
                    l.tries, l.since = l.tries + 1, os.time()
                    log("creating a character for them (try " .. l.tries .. ")")
                    try("creating a character", function() giveCharacter(other, myPawn) end)
                end
            end
        end
        try("player limit", function()
            local session = FindFirstOf("GameSession")
            if valid(session) and session.MaxPlayers ~= MAX_PLAYERS then session.MaxPlayers = MAX_PLAYERS end
        end)
        try("own visibility", function() myPawn.bAlwaysRelevant = true end)
    else
        for _, pawn in ipairs(FindAllOf("Character") or {}) do
            if valid(pawn) and addr(pawn) ~= addr(myPawn)
               and addr(pawn:GetClass()) == addr(myPawn:GetClass()) then
                watchPlayer(pawn)
            end
        end
    end
end

-- ------------------------------------------------------------------------ loop
local function tick()
    local pc, others = controllers()
    if not pc then return end       -- between levels
    local now = pc:GetWorld():GetFullName():match("([^%.%s]+)$") or "?"
    if now ~= levelName then
        levelName = now
        log("level: " .. now)
    end
    if role ~= "idle" then
        if LEVEL:match("[^/]+$") == levelName then
            wentIn = true
        elseif role == "join" and not wentIn and not failed then
            -- The engine reloads the menu when an attempt fails, which replaces the controller.
            if joinPc and joinPc ~= addr(pc) then
                failed = true
                log("FAILED: the attempt ended after " .. (os.time() - started) .. " s, back at the menu")
            end
            joinPc = addr(pc)
        elseif wentIn and MENU:match("[^/]+$") == levelName then
            log("back at the main menu")
            climbCapsules = {}
            players.reset()
            closeSession(pc)
            role = "idle"
        end
    end
    if role ~= "idle" then try("watching the game", function() watch(pc, others) end) end
end

-- The starter's update check opens a small window while the game loads and waits for it. The
-- game then never learns that it is in front again: its menu lights up, but ignores every
-- click. A second window that nobody waits for, open for an instant, makes Windows tell it.
local WAKE_AFTER = 2        -- main loop ticks in the menu
local menuTicks, helper = 0, nil
local function wakeMenu()
    if menuTicks > WAKE_AFTER + 3 or MENU:match("[^/]+$") ~= levelName then return end
    menuTicks = menuTicks + 1
    if menuTicks == WAKE_AFTER then
        helper = io.popen("exit")
        log("menu clicks: " .. (helper and "game brought back to the front" or "PROBLEM, the helper did not start"))
    elseif menuTicks == WAKE_AFTER + 3 and helper then
        helper:close()      -- it ended long ago, so there is nothing to wait for
        helper = nil
    end
end

LoopInGameThreadWithDelay(TICK_MS, function() try("main loop", tick) try("menu clicks", wakeMenu) end)
RegisterKeyBind(Key.F6, function()
    ExecuteInGameThread(function()
        try("F6", function()
            local pc = controllers()
            if pc and valid(pc.Pawn) then
                log("F6 pressed: redoing input and camera")
                fixInput(pc, pc.Pawn)
                fixCamera(pc, pc.Pawn)
            end
        end)
    end)
end)
-- The installer adds a setting that lets Steam pass traffic through its own servers
-- when two home networks cannot reach each other directly. Without it, joining can fail.
try("Steam relay setting", function()
    local path = (os.getenv("LOCALAPPDATA") or "") .. "\\OnlyUP\\Saved\\Config\\Windows\\Engine.ini"
    local f = io.open(path, "rb")
    local text = f and f:read("*a") or ""
    if f then f:close() end
    log("Steam relay setting: " .. (text:find("bAllowP2PPacketRelay=true", 1, true) and "present" or "MISSING, run the installer again"))
end)

local versions = require("versions")
players.start({
    files = FILES, log = log, try = try, valid = valid,
    state = function() return role, connected and not failed end,
    controller = controller,
    warning = versions.warning,
})
versions.start({
    mode = climb.mode,
    root = ROOT, version = VERSION, log = log, try = try, valid = valid, shorten = players.shorten,
    state = function() return role, connected and not failed end,
    controller = controller,
    others = function() local _, others = controllers() return others end,
})

-- Only on the PC where the mod is tested. Never part of what players get.
local testing = loadfile(ROOT .. "testing.lua")
testing = testing and testing()
local course = require("course")
course.setup({
    files = FILES, log = log, try = try, valid = valid, controller = controller,
    ridesMoved = function() require("recall").moved() end, useMap = players.useMap,
})
climb.start({
    course = course,
    root = testing and testing.folder() or ROOT, log = log, try = try, valid = valid,
    state = function() return role, connected and not failed end,
    controller = controller,
    stopped = players.stopped, milestones = players.milestones, ownMilestone = players.ownMilestone, giveMilestone = players.giveMilestone,
})

-- Races, statistics, watching and marking. They all look at the same player list.
local parts = {
    root = testing and testing.folder() or ROOT, log = log, try = try, valid = valid,
    state = function() return role, connected and not failed end,
    controller = controller,
    others = function() local _, others = controllers() return others end,
    startZ = players.startZ, milestones = players.milestones, clearMilestones = players.clearMilestones,
    mode = climb.mode, move = climb.move, bottom = climb.bottom, renewClimb = climb.renew, newId = climb.newId,
    raceTimes = function() return require("race").times() end,
}
require("link").start(parts)
for _, name in ipairs({ "records", "stats", "race", "watch", "repair", "swim", "train", "pass", "effects" }) do
    local part = require(name)
    part.start(parts)
    players.follow(name, part.tick, part.reset)
end

local trophies = require("trophies")
trophies.start(parts)
players.follow("trophies", trophies.tick, trophies.reset)

local motion = require("motion")
motion.start({
    log = log, try = try, valid = valid,
    state = function() return role, connected and not failed end,
    controller = controller,
    others = function() local _, others = controllers() return others end,
})

require("recall").start({
    log = log, try = try, valid = valid,
    state = function() return role, connected and not failed end,
    controller = controller,
    others = function() local _, others = controllers() return others end,
    pawns = motion.everybody, stopped = players.stopped,
})

local settings = require("settings")
settings.start({
    root = ROOT, log = log, try = try, valid = valid,
    controller = controller,
})

require("zoom").start({
    log = log, try = try, valid = valid,
    controller = controller,
    stopped = players.stopped, saved = settings.zoom, keep = settings.keepZoom,
})

-- The in-game menu (menu.lua) starts games through these.
local function fromMenu(text)
    local pc = controllers()
    if not pc then return end
    cancelJoin(pc)
    if text:match("^join") then closeSession(pc) end
    role = "idle"
    doCommand(pc, text)
end
require("menu").start({
    root = ROOT, log = log, try = try,
    host = function(climbMode) fromMenu("host steam " .. climbMode) end,
    saved = climb.saved, places = climb.places,
    join = function(id) fromMenu("join steam." .. id) end,
    cancel = function()
        local pc = controllers()
        if pc then cancelJoin(pc) end
    end,
    connected = function() return role ~= "idle" and connected end,
})
if testing then
    testing.start({
        root = ROOT, log = log, try = try,
        state = function() return role, connected, failed end,
        history = function() return history end,
        command = function(text) local pc = controllers() if pc then doCommand(pc, text) end end,
    })
end
log("version " .. VERSION .. " loaded")
