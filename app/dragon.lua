-- ============================================================================
--  The dragon: a fresh one for every player.
--
--  Running through the tunnel starts the dragon, exactly as in the original game, where
--  that works only once: it then flies in circles, and disappears for good when its rider
--  has reached the top. So when another player rides up the last elevator before the
--  dragon, it is put back completely, and then only that player's run through the tunnel
--  starts it, as if they were playing alone.
--
--  The dragon follows the slow motion of the player it flies for, on every PC.
--  The host decides who gets it. Every PC moves its own dragon.
-- ============================================================================
local Dragon = {}

local PREFIX     = "OUMD_"
local CLASS      = "BP_DRAGON_C"
local ELEVATOR   = "BP_liftBABEL_C"     -- the last elevator before the tunnel
local ON_BOARD   = 1        -- seconds on it going up; somebody falling through does not count
local BELOW      = 1000     -- 10 m under the elevator's start: fell off
local ABOVE      = 5000     -- 50 m over the tunnel: went on without the dragon
local SOUNDS     = { "drakonWings", "drakon2" }

local net
local d = nil               -- { actor, timer, tunnel, top, body, skin, turn, z }
local flying = false        -- it has been started since it was last put back
local owner = nil           -- player number it flies for
local armed = nil           -- after a reset: the only player who can start it
local renewed = false       -- it has been put back at least once
local atTop, ended = false, false   -- the owner is in, or has left, the zone at the top
local since = {}            -- host: player number -> when they were first seen going up
local lift = nil            -- { actor, timer, box, z }

local function valid(o) return net.valid(o) end
local function idOf(pawn) return pawn.PlayerState.PlayerId end
local function pawnOf(id)
    for _, pawn in ipairs(net.pawns()) do if idOf(pawn) == id then return pawn end end
end

local function findLift()
    for _, a in ipairs(FindAllOf(ELEVATOR) or {}) do
        if valid(a) and not a:GetFName():ToString():find("^Default__") and valid(a.Timeline) and valid(a.Box) then
            lift = { actor = a, timer = a.Timeline, box = a.Box, z = a.Box:K2_GetComponentLocation().Z }
            return
        end
    end
end

local function find()
    for _, a in ipairs(FindAllOf(CLASS) or {}) do
        if valid(a) and not a:GetFName():ToString():find("^Default__") and valid(a.Timeline) and a.Timeline:GetPlaybackPosition() == 0 then
            local r = a.Cube.RelativeRotation
            d = { actor = a, timer = a.Timeline, tunnel = a.Box, top = a.BoxEnd, body = a.Cube, skin = a.SkeletalMesh,
                turn = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll }, z = a.Box:K2_GetComponentLocation().Z }
            return
        end
    end
end

-- Exactly as it was before anybody came.
local function putBack()
    d.timer:Stop()
    d.timer:SetPlaybackPosition(0, false, true)
    d.body:K2_SetRelativeRotation(d.turn, false, {}, true)
    d.skin:SetHiddenInGame(false, false)
    d.skin:SetVisibility(true, false)
    d.skin:SetPosition(0, false)
    d.skin:Stop()
    for _, name in ipairs(SOUNDS) do d.actor[name]:Stop() end
    d.actor.CustomTimeDilation = 1
end

local function renewFor(id)
    putBack()
    flying, owner, armed, renewed, atTop, ended = false, nil, id, true, false, false
    net.log("the dragon is back at its start")
end

-- host: decides it and tells everybody
local function giveTo(id)
    renewFor(id)
    for _, pc in ipairs(net.others()) do pc:ClientMessage(PREFIX .. id, FName("None"), 0) end
end

-- host: somebody riding up while the dragon is out for another player gets it
local function watchElevator()
    local goingUp = lift.timer:IsPlaying() and not lift.timer:IsReversing()
    local seen = {}
    for _, pawn in ipairs(net.pawns()) do
        if goingUp and lift.box:IsOverlappingActor(pawn) then
            local id = idOf(pawn)
            seen[id] = since[id] or os.clock()
            if flying and owner ~= id and os.clock() - seen[id] >= ON_BOARD then giveTo(id) end
        end
    end
    since = seen
end

-- The chosen player fell down, went on without the dragon or left the game.
local function gaveUp(pawn)
    if not pawn then return true end
    local z = pawn:K2_GetActorLocation().Z
    return z > d.z + ABOVE or (lift ~= nil and z < lift.z - BELOW)
end

-- Who started it? With a player chosen, nobody else can.
local function watchStart()
    if armed and not flying then
        if gaveUp(pawnOf(armed)) then armed = nil end       -- anybody's again
    end
    if flying or not d.timer:IsPlaying() then return end
    local starter
    for _, pawn in ipairs(net.pawns()) do
        if d.tunnel:IsOverlappingActor(pawn) and (not armed or idOf(pawn) == armed) then starter = idOf(pawn) break end
    end
    if armed and not starter then putBack() return end
    flying, owner, armed = true, starter, nil
    net.log("the dragon was started")
end

-- The game hides the dragon some seconds after anybody has left the top. After a
-- reset, only the player it flies for can end the flight.
local function keepVisible()
    local pawn = owner and pawnOf(owner)
    if pawn and flying then
        local there = d.top:IsOverlappingActor(pawn)
        if atTop and not there then ended = true end
        atTop = there
    end
    if not renewed or ended or d.skin:IsVisible() then return end
    d.skin:SetHiddenInGame(false, false)
    d.skin:SetVisibility(true, false)
    if flying then
        d.skin:Play(true)
        for _, name in ipairs(SOUNDS) do d.actor[name]:Play(0) end
    end
end

-- A copy of another player already runs at that player's speed here. The dragon does the same.
local function followSpeed(me)
    local pawn = flying and owner and pawnOf(owner)
    local speed = pawn and pawn:GetAddress() ~= me:GetAddress() and pawn.CustomTimeDilation or 1
    if math.abs(d.actor.CustomTimeDilation - speed) > 0.001 then d.actor.CustomTimeDilation = speed end
end

-- ------------------------------------------------------- used by recall.lua
function Dragon.forget()
    d, lift, flying, owner, armed, renewed, atTop, ended, since = nil, nil, false, nil, nil, false, false, false, {}
end

function Dragon.tick(role, pc, mayLook)
    if d and not valid(d.actor) then d = nil end
    if lift and not valid(lift.actor) then lift = nil end
    if not lift and mayLook then findLift() end
    if not d then if mayLook then find() end return end
    if role == "host" and lift then net.try("elevator before the dragon", watchElevator) end
    net.try("dragon start", watchStart)
    net.try("dragon visible", keepVisible)
    net.try("dragon speed", function() followSpeed(pc.Pawn) end)
end

function Dragon.start(api)
    net = api
    net.try("dragon news", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("dragon news from the host", function()
                local id = message:get():ToString():match("^" .. PREFIX .. "(%d+)$")
                if id and net.state() == "join" and d and valid(d.actor) then renewFor(tonumber(id)) end
            end)
        end)
    end)
end

return Dragon
