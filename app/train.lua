-- ============================================================================
--  A train that runs back and forth all the time on an extra map (course.lua), with or without
--  anybody on it. Its line in racemap.txt, both places are the middle of the train at an end:
--
--    train | object | x | y | height of its top | x | y | height of its top | turned | size
--          | seconds one way | rest at each end | throws towards (degrees)
--
--  Whoever is in its way is thrown to that side and up, once. It neither slows down nor stops.
--  Each PC throws only its own player; the host takes over where a joined player goes. Whoever
--  stands on the roof rides along.
--
--  It is made like the swimming turtle (swim.lua, where the reasons are explained): the host
--  creates it, the engine passes it on, and where it is follows only from a time that the host
--  keeps. It waits while anybody's game stands still, and slows down only if all are in slow motion.
-- ============================================================================
local Train = {}
local Link = require("link")

local EASE       = 1.5      -- seconds to get going and to slow down
local TELL_EVERY = 2        -- seconds between messages about it
local LOOK_EVERY = 1        -- seconds between looks for it on a joined PC...
local LATE       = 20       -- ...and after which it is reported missing...
local RARELY, GIVE_UP = 10, 120     -- ...is looked for only this often, and no longer after this
local NEAR       = 1500     -- cm from the first end within which a joined PC looks for it...
local ALIKE      = 0.02     -- ...and share by which the size may differ
local JUMP       = 1.5      -- seconds; further away it jumps, but never with this player on it
local CATCH_UP   = 0.25     -- largest change of speed while catching up
local SMOOTH     = 2        -- share of the difference made up per second
local STOPPED    = 0.01     -- this PC's own game stands still
local OFF_FOR    = 1        -- seconds without contact after which a player has left it
-- who is in its way
local AHEAD      = 100      -- cm before its front
local BEHIND     = 150      -- cm behind its front
local ASIDE      = 200      -- cm from its middle line
local ON_ROOF    = 50       -- cm below the roof: feet higher than this are on it
local UNDER      = 100      -- cm below its floor: whoever is lower is not in its way
local SIDEWAYS, UP = 600, 500   -- cm per second
local PEACE      = 0.5      -- seconds without another throw; meanwhile it can't hold the player either

local PLAYING    = 0
local STATIC_MESH_ACTOR = "/Script/Engine.StaticMeshActor"
local MOVABLE, AWAKE = 2, 1

local net
local plan = nil            -- see Train.begin
local train = nil           -- the actor
local time = nil            -- what the host says: { phase, speed, at }
local shown, moving = nil, nil      -- the phase it has on this PC, the speed it was last given
local toldAt, lookedAt, plannedAt, late = 0, 0, 0, false
local frame = nil
local aboard = {}           -- player id -> when last seen standing on it
local peace = nil           -- { pawn, left = seconds of the game } after a throw

local function valid(o) return net.valid(o) end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end
local function system() return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end

-- ------------------------------------------------------------------ its way
-- One lap: there, rest, back, rest.
local function lap() return 2 * (plan.seconds + plan.rest) end
local function current() return (time.phase + time.speed * (os.clock() - time.at)) % lap() end

-- How far along (0 to 1) and how fast (share of the way per second, negative on the way back)
local function onItsWay(phase)
    local T, back = plan.seconds, false
    if phase >= T + plan.rest then phase, back = phase - T - plan.rest, true end
    local s, pace = 1, 0
    if phase < T then
        local fast = 1 / (T - EASE)
        if phase < EASE then s, pace = fast * phase * phase / (2 * EASE), fast * phase / EASE
        elseif phase > T - EASE then s, pace = 1 - fast * (T - phase) ^ 2 / (2 * EASE), fast * (T - phase) / EASE
        else s, pace = fast * (phase - EASE / 2), fast end
    end
    if back then return 1 - s, -pace end
    return s, pace
end

local function middleAt(phase)
    local s, pace = onItsWay(phase)
    local a, b = plan.from, plan.to
    return a.X + (b.X - a.X) * s, a.Y + (b.Y - a.Y) * s, a.Z + (b.Z - a.Z) * s, pace
end

local function placeAt(phase, speed)
    local x, y, top, pace = middleAt(phase)
    local a, b, o = plan.from, plan.to, plan.offset
    train:K2_SetActorLocation({ X = x + o.x, Y = y + o.y, Z = top + o.z }, false, {}, true)
    -- whoever jumps on it keeps its speed
    pace = pace * speed
    train.RootComponent.ComponentVelocity = { X = (b.X - a.X) * pace, Y = (b.Y - a.Y) * pace, Z = (b.Z - a.Z) * pace }
end

-- ------------------------------------------------------------- getting hold of it
local function takeOver(actor)
    train, shown, moving = actor, nil, nil
end

local function make(world)
    local turn, a, o = math.rad(plan.yaw) / 2, plan.from, plan.offset
    local at = {
        Rotation = { X = 0, Y = 0, Z = math.sin(turn), W = math.cos(turn) },
        Translation = { X = a.X + o.x, Y = a.Y + o.y, Z = a.Z + o.z },
        Scale3D = { X = plan.size, Y = plan.size, Z = plan.size },
    }
    local actor = statics():BeginDeferredActorSpawnFromClass(world, StaticFindObject(STATIC_MESH_ACTOR), at, 1, nil)
    if not valid(actor) then error("the game refused to create it") end
    local part = actor.StaticMeshComponent
    part:SetMobility(MOVABLE)
    part:SetStaticMesh(plan.mesh)
    statics():FinishSpawningActor(actor, at)
    part:SetCollisionProfileName(FName("BlockAll"), true)
    actor.bAlwaysRelevant = true
    actor:SetNetDormancy(AWAKE)
    actor:SetReplicates(true)
    takeOver(actor)
    time = { phase = 0, speed = 0, at = os.clock() }
    placeAt(0, 0)
    net.log(string.format("train: made, size %.2f, %.0f s each way, %.1f m/s, rest %.0f s", plan.size, plan.seconds, plan.fastest / 100, plan.rest))
end

-- Joined PC: the only object near the first or the second end or between them that has the size of the
-- train and belongs to the host. What this PC made for the map belongs to itself. The engine passes on
-- neither the shape of such an object nor that it can move, so both are given to it here.
local function look()
    local clock = os.clock()
    if clock - lookedAt < (late and RARELY or LOOK_EVERY) then return end
    if clock - plannedAt > GIVE_UP then
        lookedAt = math.huge
        net.log("PROBLEM: the train is not looked for any more")
        return
    end
    lookedAt = clock
    for _, actor in ipairs(FindAllOf("StaticMeshActor") or {}) do
        if valid(actor) and not actor:HasAuthority() and math.abs(actor:GetActorScale3D().X - plan.size) <= plan.size * ALIKE then
            local l, a, o = actor:K2_GetActorLocation(), plan.from, plan.offset
            if math.abs(l.X - a.X - o.x) < NEAR + math.abs(plan.to.X - a.X) and math.abs(l.Y - a.Y - o.y) < NEAR + math.abs(plan.to.Y - a.Y) and math.abs(l.Z - a.Z - o.z) < NEAR + math.abs(plan.to.Z - a.Z) then
                local part = actor.StaticMeshComponent
                part:SetMobility(MOVABLE)
                part:SetStaticMesh(plan.mesh)
                part:SetCollisionProfileName(FName("BlockAll"), true)
                takeOver(actor)
                net.log(string.format("train: found after %.1f s, looking took %.0f ms", clock - plannedAt, (os.clock() - clock) * 1000))
                return
            end
        end
    end
    if not late and clock - plannedAt > LATE then
        late = true
        net.log("PROBLEM: the train did not arrive from the host")
    end
end

-- ------------------------------------------------------------------- its time
local function setTime(phase, speed) time = { phase = phase, speed = speed, at = os.clock() } end

local function speedFor(list)
    local fastest = 0
    for _, p in ipairs(list) do
        if p.stop ~= PLAYING then return 0 end
        fastest = math.max(fastest, p.speed)
    end
    return math.min(fastest, 1)
end

local function keepTime(list, me)
    local speed, clock = speedFor(list), os.clock()
    local changed = math.abs(speed - time.speed) > 0.01 or speed == 0 and time.speed ~= 0
    if changed then
        if speed == 0 or time.speed == 0 then net.log(string.format("train: %s at %.2f s", speed == 0 and "waits" or "runs", current())) end
        setTime(current(), speed)
    end
    if changed or clock - toldAt > TELL_EVERY then
        toldAt = clock
        Link.toAll("train", string.format("%.3f %.3f", current(), time.speed))
    end
    -- The engine's own schedule stands still with the host. Somebody may be joining just now.
    if me.stop ~= PLAYING then train:ForceNetUpdate() end
end

-- ------------------------------------------------------------------ who is on it
local function standsOnIt(pawn)
    local base = pawn.BasedMovement.MovementBase
    if not valid(base) then return false end
    local owner = base:GetOwner()
    return valid(owner) and owner:GetAddress() == train:GetAddress()
end

-- Only for the log: the lines of all PCs must agree.
local function watchRiders(list)
    local clock, here = os.clock(), {}
    for _, p in ipairs(list) do
        here[p.id] = true
        local who = p.mine and "you" or "another player"
        if standsOnIt(p.pawn) then
            if not aboard[p.id] then net.log(string.format("train: %s got on at %.2f s", who, shown or 0)) end
            aboard[p.id] = clock
        elseif aboard[p.id] and clock - aboard[p.id] > OFF_FOR then
            aboard[p.id] = nil
            net.log("train: " .. who .. " left it")
        end
    end
    for id in pairs(aboard) do if not here[id] then aboard[id] = nil end end
end

-- ------------------------------------------------------------- who is in its way
local function makePeace(passed)
    if not peace then return end
    peace.left = peace.left - passed
    if peace.left > 0 then return end
    if valid(peace.pawn) then peace.pawn.CapsuleComponent:IgnoreActorWhenMoving(train, false) end
    peace = nil
end

local function clearTheWay(pawn)
    if peace then return end
    local x, y, top, pace = middleAt(shown)
    if pace == 0 or time.speed == 0 then return end
    local l = pawn:K2_GetActorLocation()
    local feet = l.Z - pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
    if feet > top - ON_ROOF or l.Z < top - plan.tall - UNDER then return end
    local way = pace > 0 and 1 or -1
    local dx, dy = (l.X - x) * way, (l.Y - y) * way
    local along, aside = dx * plan.along.x + dy * plan.along.y, math.abs(dy * plan.along.x - dx * plan.along.y)
    if aside >= ASIDE or along > plan.half + AHEAD or along < plan.half - BEHIND then return end
    pawn.CapsuleComponent:IgnoreActorWhenMoving(train, true)
    pawn:LaunchCharacter({ X = plan.throw.x * SIDEWAYS, Y = plan.throw.y * SIDEWAYS, Z = UP }, true, true)
    peace = { pawn = pawn, left = PEACE }
    net.log(string.format("train: threw you aside at %.2f s, %.0f before its front, %.0f from its middle line", shown, along - plan.half, aside))
end

-- ---------------------------------------------------------------------- loops
-- For every new player list.
function Train.tick(role, _, list, me)
    if not plan then return end
    if train and not valid(train) then
        train, shown, peace = nil, nil, nil
        plannedAt, lookedAt, late = os.clock(), 0, false
        net.log("PROBLEM: the train is gone")
    end
    if not train then
        if role == "join" then net.try("looking for the train", look) end
        return
    end
    if role == "host" then net.try("time of the train", function() keepTime(list, me) end) end
    net.try("who is on the train", function() watchRiders(list) end)
end

local function everyFrame()
    if not train or not time or not valid(train) then return end
    local count = system():GetFrameCount()
    if count == frame then return end
    frame = count
    local pc = net.controller()
    if not pc or not valid(pc.Pawn) then return end
    local world = pc:GetWorld()
    local own = statics():GetGlobalTimeDilation(world)
    if own < STOPPED then return end        -- nothing moves for this player now
    local delta = statics():GetWorldDeltaSeconds(world)
    local passed, before = delta / own, shown
    if not shown then shown = current()
    else
        shown = (shown + passed * time.speed) % lap()
        local off = (current() - shown + lap() / 2) % lap() - lap() / 2
        if math.abs(off) > JUMP and not standsOnIt(pc.Pawn) then
            shown = current()
            net.log(string.format("train: put in step, was %.1f s off", off))
        else
            local most = CATCH_UP * passed
            shown = (shown + math.max(-most, math.min(most, off * math.min(SMOOTH * passed, 1)))) % lap()
        end
    end
    if shown ~= before or time.speed ~= moving then
        moving = time.speed
        placeAt(shown, time.speed / own)
    end
    makePeace(delta)
    clearTheWay(pc.Pawn)
end

-- ----------------------------------------------------------- used by the others
-- One line of the map. Returns nil if it can't be read.
function Train.read(words)
    local n = {}
    for i = 3, #words do n[#n + 1] = tonumber(words[i]) end
    if #words == 13 and #n == 11 and n[8] > 0 and n[9] > 2 * EASE and n[10] >= 0 then
        return { path = words[2], from = { n[1], n[2], n[3] }, to = { n[4], n[5], n[6] }, yaw = n[7], size = n[8], seconds = n[9], rest = n[10], throw = n[11] }
    end
end

-- course.lua, when the map is built. Nil: there is none on this map. from and to are points of the world now.
function Train.begin(world, t, from, to)
    if peace and train and valid(train) and valid(peace.pawn) then net.try("the train", function() peace.pawn.CapsuleComponent:IgnoreActorWhenMoving(train, false) end) end
    plan, train, time, shown, aboard, peace, late = nil, nil, nil, nil, {}, nil, false
    if not t then return end
    local mesh = StaticFindObject(t.path)
    if not valid(mesh) then error("the game has no " .. t.path) end
    local b, s, yaw, throw = mesh:GetBoundingBox(), t.size, math.rad(t.yaw), math.rad(t.throw)
    local cos, sin = math.cos(yaw), math.sin(yaw)
    local cx, cy = (b.Min.X + b.Max.X) / 2 * s, (b.Min.Y + b.Max.Y) / 2 * s
    local dx, dy = to.X - from.X, to.Y - from.Y
    local far = math.sqrt(dx * dx + dy * dy)
    if far < 1 then error("both ends of the train are the same place") end
    local ax, ay = dx / far, dy / far
    plan = { mesh = mesh, from = from, to = to, yaw = t.yaw, size = s, seconds = t.seconds, rest = t.rest,
        offset = { x = -(cx * cos - cy * sin), y = -(cx * sin + cy * cos), z = -b.Max.Z * s },
        along = { x = ax, y = ay }, throw = { x = math.cos(throw), y = math.sin(throw) },
        half = (math.abs(ax * cos + ay * sin) * (b.Max.X - b.Min.X) + math.abs(ay * cos - ax * sin) * (b.Max.Y - b.Min.Y)) / 2 * s,
        tall = (b.Max.Z - b.Min.Z) * s, fastest = far / (t.seconds - EASE) }
    plannedAt, lookedAt, toldAt = os.clock(), 0, 0
    if net.state() == "host" then make(world) end
end

function Train.reset() Train.begin(nil, nil) end

function Train.start(api)
    net = api
    Link.on("train", nil, function(text)
        local phase, speed = text:match("^(%S+) (%S+)$")
        if plan and phase then setTime(tonumber(phase), tonumber(speed)) end
    end)
    LoopInGameThreadWithDelay(1, function() net.try("the train", everyFrame) end)
end

return Train
