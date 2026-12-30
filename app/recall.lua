-- ============================================================================
--  Calling elevators and other rides back to their start.
--
--  A ride starts when somebody steps in and turns around when the last one gets off. Near its
--  start, a waiting player can press a key to make it turn around at once, wherever it
--  is and whoever is on it. The riders get no warning. Nothing they do on board makes
--  it go up again until it has been all the way back.
--
--  Every PC moves its own copy of a ride, so the host decides and tells everybody.
--  sync.lua keeps those copies in the same place.
--  The dragon has its own rules, see dragon.lua, and so has the swimming turtle, see swim.lua.
-- ============================================================================
local Recall = {}
local Ui = require("ui")
local Dragon = require("dragon")
local Sync = require("sync")
local Swim = require("swim")

local PREFIX    = "OUMC_"
local KEY       = "E"
local TICK_MS   = 16
local AWAY      = 0.5       -- seconds of travel before a ride counts as gone
local HOME      = 0.05      -- seconds of travel at which it counts as back
local NEAR_SIDE = 700       -- how far from the ride's start one can call it, sideways...
local NEAR_UP   = 500       -- ...and up or down
local SCAN_EVERY, SCANS = 5, 12   -- seconds, times

-- What counts as a ride. Doors, the hammer and the big wheel don't: they never leave.
-- "oneWay" rides never turn around in the original game, so they must not reach the
-- very start by themselves: the game would take that for the end of the ride.
local RIDES = {
    BP_lift_C = {}, BP_lift1_C = {}, BP_lift2_C = {}, BP_proverka_C = {}, BP_Drezina_C = {},
    elevator1_C = {}, elevator3_C = {}, BP_bus_C = {}, liftToHome_C = {},
    Modern_Bathroom_Backdrop_0_Blueprint_C = {}, BP_liftTOHEVEN_C = {}, BP_RUKA_Lift_C = {},
    BP_Turtle_C = {}, BP_KORABL_C = {}, BP_HelicopterICE_C = {}, BP_HaronShip_C = {},
    BP_liftBABEL_C = {}, BP_Final_Scate_C = {},
    BP_DINOSAUR_C = { oneWay = true }, BP_lift_Final_C = { oneWay = true },
    BP_Koleso_C = { stays = true },     -- the big wheel: only kept in step, never called back
}
local RIDE_COUNT = 23

local net
local rides, world = {}, nil        -- actor name -> ride
local scans, scannedAt = 0, 0
local keyWasDown = true

local function valid(o) return net.valid(o) end
local function addr(o) return o:GetAddress() end
local function nameOf(o) return o:GetFName():ToString() end
local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

-- --------------------------------------------------------------------- rides
local function findRides()
    scans, scannedAt = scans + 1, os.clock()
    for _, timer in ipairs(FindAllOf("TimelineComponent") or {}) do
        if valid(timer) and nameOf(timer) == "Timeline" then
            local actor = timer:GetOwner()
            local kind = valid(actor) and RIDES[nameOf(actor:GetClass())]
            local name = kind and nameOf(actor)
            if kind and not rides[name] and not name:find("^Default__") and valid(actor.Box) and not Swim.owns(actor) then
                local at, size = actor.Box:K2_GetComponentLocation(), actor.Box:GetScaledBoxExtent()
                rides[name] = {
                    name = name, actor = actor, timer = timer, box = actor.Box, oneWay = kind.oneWay, stays = kind.stays,
                    x = at.X, y = at.Y, z = at.Z, side = math.max(size.X, size.Y) + NEAR_SIDE, up = size.Z + NEAR_UP,
                }
            end
        end
    end
    if count(rides) == RIDE_COUNT or scans == SCANS then net.log("rides: " .. count(rides)) scans = SCANS end
end

local function usable(r) return valid(r.actor) and valid(r.timer) and valid(r.box) end
local function isAway(r) return r.timer:GetPlaybackPosition() > AWAY end
local function goingBack(r) return r.coming or (r.timer:IsPlaying() and r.timer:IsReversing()) end

local function turnAround(r)
    r.coming, r.calledAt = true, os.clock()
    r.loops = r.loops or r.timer:IsLooping()
    if r.loops then r.timer:SetLooping(false) end       -- it would start again from the far end
    r.timer:Reverse()
end

-- Keeps a called ride on its way, and lets it leave again once it is back.
local function follow(r)
    local at = r.timer:GetPlaybackPosition()
    if at > HOME then
        if not (r.timer:IsPlaying() and r.timer:IsReversing()) then r.timer:Reverse() end
        return
    end
    if r.oneWay then
        r.timer:Stop()
        r.timer:SetPlaybackPosition(0, false, true)
    elseif r.timer:IsPlaying() and at > 0 then
        if not r.timer:IsReversing() then r.timer:Reverse() end
        return
    end
    if r.loops then r.timer:SetLooping(true) end
    r.coming, r.loops = nil, nil
    r.back = true       -- sync.lua lets it leave with whoever is on it
end

-- ------------------------------------------------------------------- calling
-- host: checks a call, carries it out and tells everybody
local function decide(name)
    local r = rides[name]
    if not r or r.stays or not usable(r) or not isAway(r) or goingBack(r) then return end
    turnAround(r)
    net.log("called back: " .. name)
    local text = PREFIX .. name
    for _, pc in ipairs(net.others()) do pc:ClientMessage(text, FName("None"), 0) end
end

local function listen()
    net.try("calls from joined players", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(_, mode)
            net.try("call from a joined player", function()
                local name = mode:get():ToString():match("^" .. PREFIX .. "(.+)$")
                if name and net.state() == "host" then decide(name) end
            end)
        end)
    end)
    net.try("calls from the host", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("call from the host", function()
                local name = message:get():ToString():match("^" .. PREFIX .. "(.+)$")
                local r = name and net.state() == "join" and rides[name]
                if r and usable(r) then turnAround(r) end
            end)
        end)
    end)
end

-- ---------------------------------------------------------------------- loop
-- The nearest ride whose start is close to this player, unless the player is on it.
local function nearest(pawn)
    local l = pawn:K2_GetActorLocation()
    local best, least
    for _, r in pairs(rides) do
        local d = (l.X - r.x) ^ 2 + (l.Y - r.y) ^ 2
        if d <= r.side ^ 2 and math.abs(l.Z - r.z) <= r.up and (not least or d < least) and not r.stays and usable(r)
            and (r.coming or isAway(r)) and not r.box:IsOverlappingActor(pawn) then best, least = r, d end
    end
    return best
end

local function tick()
    local role, connected = net.state()
    local pc = connected and net.controller()
    if not pc or not valid(pc.Pawn) then rides, world = {}, nil Dragon.forget() return end
    local here = addr(pc:GetWorld())
    if world ~= here then rides, world, scans, scannedAt = {}, here, 0, 0 Dragon.forget() end
    local look = scans < SCANS and os.clock() - scannedAt > SCAN_EVERY
    if look then net.try("finding rides", findRides) end
    net.try("dragon", function() Dragon.tick(role, pc, look) end)
    net.try("rides in step", function() Sync.tick(role, pc, rides, usable) end)
    for name, r in pairs(rides) do
        if r.coming then
            if usable(r) then net.try("ride coming back", function() follow(r) end) else rides[name] = nil end
        elseif (r.aboard or r.back) and usable(r) then
            net.try("ride with somebody on it", function() Sync.keepGoing(r, pc.Pawn) end)
        end
    end

    local down = pc:IsInputKeyDown({ KeyName = FName(KEY) })
    local pressed = down and not keyWasDown
    keyWasDown = down
    local r = not net.stopped() and nearest(pc.Pawn) or nil
    if not r then Ui.prompt(pc, "ride", nil) return end
    if r.coming then
        local left = math.ceil(r.timer:GetPlaybackPosition() / math.max(r.timer:GetPlayRate(), 0.01))
        Ui.prompt(pc, "ride", string.format("Coming back  %d:%02d", left // 60, left % 60))
    elseif goingBack(r) then
        Ui.prompt(pc, "ride", nil)
    else
        Ui.prompt(pc, "ride", "Call it back", KEY)
        if pressed then
            if role == "host" then decide(r.name) else pc:ServerCamera(FName(PREFIX .. r.name)) end
        end
    end
end

-- After a ride was moved to another map: look at all of them again.
function Recall.moved() rides, scans, scannedAt = {}, 0, 0 end

function Recall.start(api)
    net = api
    listen()
    Dragon.start(api)
    Sync.start(api, function(name) return rides[name] end)
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("calling rides", tick) end)
end

return Recall
