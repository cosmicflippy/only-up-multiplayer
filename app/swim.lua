-- ============================================================================
--  The turtle that swims back and forth all the time, also with nobody on it.
--
--  It is a second one of the game's own turtles, made for this session. The host creates it and
--  the engine passes it on, because a player who stands on something is followed relative to it,
--  and that needs an object that every PC knows as the same one. The other turtle stays a ride.
--
--  Where it is follows only from the time it has been swimming. The host keeps that time and
--  tells everybody, so all see it in the same place, also somebody who joins late.
--   * It rests at the first end, where people get off, and lies across its way there. At the
--     other end it only turns around.
--   * While anybody's game stands still (a pause, or making up for one), it waits. So it is
--     exactly where it was for whoever paused, and a pause can't be used to wait for it.
--   * It swims at normal speed as long as somebody plays at normal speed. Only when all are in
--     slow motion, it slows down too. Alone that is as in the original game.
--
--  It is not a ride for recall.lua and sync.lua: nobody can call it, and boarding or leaving
--  changes nothing. Its line in racemap.txt is read by course.lua.
-- ============================================================================
local Swim = {}
local Link = require("link")

-- The middle of the shell, seen from the object's own point, at normal size. It turns around this.
local MIDDLE     = { BP_Turtle_C = { x = 95, y = 0, z = 58 } }
local EASE       = 3        -- seconds to slow down before an end, and again to get going; it turns meanwhile
local TELL_EVERY = 2        -- seconds between messages about it
local LOOK_EVERY = 1        -- seconds between looks for it on a joined PC...
local LATE       = 20       -- ...and after which it is reported missing
local JUMP       = 1.5      -- seconds of swimming; further away it jumps, but never with this player on it
local CATCH_UP   = 0.25     -- largest change of speed while catching up
local SMOOTH     = 2        -- share of the difference made up per second
local STOPPED    = 0.01     -- this PC's own game stands still
local OFF_FOR    = 1        -- seconds without contact after which a player has left it; a jump is shorter
local ALIKE      = 0.02     -- share by which a size may differ and still be the same
local APART      = 200      -- cm between where it is and where it should be...
local TOO_LONG   = 3        -- ...and seconds of that before the log says so
local COUNT_AT   = 10       -- seconds after which it is checked once that there is no second giant
local PLAYING    = 0
local NOTHING    = 0        -- collision: none

local net
local plan = nil            -- { class, from, to, yaw, seconds, size, rest, middle }
local turtle = nil          -- the actor
local time = nil            -- what the host says: { phase, speed, at }
local shown = nil           -- the phase it has on this PC
local moving = nil          -- the speed it was last given
local toldAt, lookedAt, plannedAt, late = 0, 0, 0, false
local frame = nil
local aboard = {}           -- player id -> when last seen standing on it
local level = nil           -- names of the turtles that belong to the level: name -> true. They are the same on every PC.
local since, apart, apartSaid, counted = 0, nil, false, false

local function valid(o) return net.valid(o) end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end
local function system() return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end

-- ------------------------------------------------------------------ its way
-- One lap is there and back and the rest: 0 at the first end, plan.seconds at the other one.
local function lap() return 2 * plan.seconds + plan.rest end
local function current() return (time.phase + time.speed * (os.clock() - time.at)) % lap() end
local function smooth(k) return k * k * (3 - 2 * k) end

-- How far along (0 to 1), how fast (share of the way per second, negative on the way back), turned by
local function onItsWay(phase)
    local T = plan.seconds
    if phase >= 2 * T then return 0, 0, 270 end
    local there = phase < T
    local u, fast = there and phase or phase - T, 1 / (T - EASE)
    local s, pace = fast * (u - EASE / 2), fast
    if u < EASE then s, pace = fast * u * u / (2 * EASE), fast * u / EASE
    elseif u > T - EASE then s, pace = 1 - fast * (T - u) ^ 2 / (2 * EASE), fast * (T - u) / EASE end
    local turn = there and 0 or 180
    if math.abs(phase - T) < EASE then turn = 180 * smooth((phase - T + EASE) / (2 * EASE))
    elseif phase < EASE then turn = 270 + 90 * smooth(phase / EASE)
    elseif phase > 2 * T - EASE then turn = 180 + 90 * smooth((phase - 2 * T + EASE) / EASE) end
    if there then return s, pace, turn end
    return 1 - s, -pace, turn
end

-- Where the object's own point has to be: x, y, z, looks along, pace
local function placeFor(phase)
    local s, pace, turn = onItsWay(phase)
    local a, b, m, yaw = plan.from, plan.to, plan.middle, plan.yaw + turn
    local cos, sin = math.cos(math.rad(yaw)), math.sin(math.rad(yaw))
    local mx, my, mz = m.x * plan.size, m.y * plan.size, m.z * plan.size
    return a.X + (b.X - a.X) * s - (mx * cos - my * sin), a.Y + (b.Y - a.Y) * s - (mx * sin + my * cos), a.Z + (b.Z - a.Z) * s - mz, yaw % 360, pace
end

local function placeAt(phase, speed)
    local a, b = plan.from, plan.to
    local x, y, z, yaw, pace = placeFor(phase)
    turtle:K2_SetActorLocationAndRotation({ X = x, Y = y, Z = z }, { Pitch = 0, Yaw = yaw, Roll = 0 }, false, {}, true)
    -- Whoever jumps on it keeps its speed, as on anything that really moves. Otherwise it would
    -- swim away from under them.
    pace = pace * speed
    turtle.RootComponent.ComponentVelocity = { X = (b.X - a.X) * pace, Y = (b.Y - a.Y) * pace, Z = (b.Z - a.Z) * pace }
end

-- ------------------------------------------------------------- getting hold of it
-- From now on only this file moves it: the game's own start and return are switched off.
local function takeOver(actor)
    if not valid(actor.Box) or not valid(actor.Timeline) or not valid(actor.RootComponent) then error("it is built differently in this game version") end
    actor.Box:SetCollisionEnabled(NOTHING)
    actor.Timeline:Stop()
    if actor.Timeline:GetPlaybackPosition() > 0 then actor.Timeline:SetPlaybackPosition(0, false, true) end
    actor:SetActorScale3D({ X = plan.size, Y = plan.size, Z = plan.size })
    turtle, shown, moving = actor, nil, nil
    since, apart, apartSaid, counted = os.clock(), nil, false, false
end

local function nameOf(actor) return actor:GetFName():ToString() end
local function all()
    local list = {}
    for _, actor in ipairs(FindAllOf(plan.class) or {}) do
        if valid(actor) and not nameOf(actor):find("^Default__") then list[#list + 1] = actor end
    end
    return list
end
-- The one from the host has the wanted size from its first moment, and its name is not one of the level's.
-- (HasAuthority does not tell them apart: on a joined PC it is false for the level's own turtle as well.)
local function isGiant(actor)
    return math.abs(actor:GetActorScale3D().X - plan.size) <= plan.size * ALIKE and not (level and level[nameOf(actor)])
end

local function make(model)
    local turn = math.rad(plan.yaw) / 2
    local at = {
        Rotation = { X = 0, Y = 0, Z = math.sin(turn), W = math.cos(turn) },
        Translation = plan.from,
        Scale3D = { X = plan.size, Y = plan.size, Z = plan.size },
    }
    level = {}
    for _, other in ipairs(all()) do level[nameOf(other)] = true end
    local actor = statics():BeginDeferredActorSpawnFromClass(model:GetWorld(), model:GetClass(), at, 1, nil)
    if not valid(actor) then error("the game refused to create it") end
    statics():FinishSpawningActor(actor, at)
    actor.bAlwaysRelevant = true
    actor:SetReplicates(true)
    takeOver(actor)
    time = { phase = 0, speed = 0, at = os.clock() }
    placeAt(0, 0)
    net.log(string.format("swimming turtle: made %s, size %.2f, %.0f s each way, rest %.0f s", nameOf(actor), plan.size, plan.seconds, plan.rest))
end

-- joined PC: takes the one from the host, but not before the host has said which ones belong to the level
local function look()
    local clock = os.clock()
    if clock - lookedAt < LOOK_EVERY then return end
    lookedAt = clock
    for _, actor in ipairs(level and all() or {}) do
        if isGiant(actor) then
            local size = actor:GetActorScale3D().X
            takeOver(actor)
            net.log(string.format("swimming turtle: found %s, size %.2f, after %.1f s", nameOf(actor), size, clock - plannedAt))
            return
        end
    end
    if not late and clock - plannedAt > LATE then
        late = true
        net.log("PROBLEM: the swimming turtle did not arrive from the host" .. (level and "" or ", nor any word about it"))
    end
end

-- ------------------------------------------------------------------- its time
local function setTime(phase, speed) time = { phase = phase, speed = speed, at = os.clock() } end

-- host: how fast does it swim now?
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
        if speed == 0 or time.speed == 0 then net.log(string.format("swimming turtle: %s at %.2f s", speed == 0 and "waits" or "swims", current())) end
        setTime(current(), speed)
    end
    if changed or clock - toldAt > TELL_EVERY then
        toldAt = clock
        local names = {}
        for name in pairs(level) do names[#names + 1] = name end
        Link.toAll("swim", string.format("%.3f %.3f %s", current(), time.speed, #names > 0 and table.concat(names, ",") or "-"))
    end
    -- The engine's own schedule stands still with the host. Somebody may be joining just now.
    if me.stop ~= PLAYING then turtle:ForceNetUpdate() end
end

-- ------------------------------------------------------------------ who is on it
local function standsOnIt(pawn)
    local base = pawn.BasedMovement.MovementBase
    if not valid(base) then return false end
    local owner = base:GetOwner()
    return valid(owner) and owner:GetAddress() == turtle:GetAddress()
end

-- Only for the log: the lines of all PCs must agree.
local function watchRiders(list)
    local clock, here = os.clock(), {}
    for _, p in ipairs(list) do
        here[p.id] = true
        local who = p.mine and "you" or "another player"
        if standsOnIt(p.pawn) then
            if not aboard[p.id] then net.log(string.format("swimming turtle: %s landed on it at %.2f s", who, shown or 0)) end
            aboard[p.id] = clock
        elseif aboard[p.id] and clock - aboard[p.id] > OFF_FOR then
            aboard[p.id] = nil
            net.log(string.format("swimming turtle: %s left it", who))
        end
    end
    for id in pairs(aboard) do if not here[id] then aboard[id] = nil end end
end

-- Only for the log: is it where the host's time says, and is it the only one of its kind?
local function watchPlace()
    local clock, pc = os.clock(), net.controller()
    if not time or not shown or not pc or statics():GetGlobalTimeDilation(pc:GetWorld()) < STOPPED then apart = nil return end
    local x, y, z = placeFor(current())
    local l = turtle:K2_GetActorLocation()
    local far = math.sqrt((l.X - x) ^ 2 + (l.Y - y) ^ 2 + (l.Z - z) ^ 2)
    if far <= APART then
        if apartSaid then net.log("swimming turtle: in its place again") end
        apart, apartSaid = nil, false
    else
        apart = apart or clock
        if not apartSaid and clock - apart > TOO_LONG then
            apartSaid = true
            net.log(string.format("PROBLEM: the swimming turtle %s is %.1f m from its place", nameOf(turtle), far / 100))
        end
    end
    if counted or clock - since < COUNT_AT then return end
    counted = true
    for _, actor in ipairs(all()) do
        if actor:GetAddress() ~= turtle:GetAddress() and isGiant(actor) then net.log("PROBLEM: a second giant turtle that nobody moves: " .. nameOf(actor)) end
    end
end

-- ---------------------------------------------------------------------- loops
-- For every new player list.
function Swim.tick(role, _, list, me)
    if not plan then return end
    if turtle and not valid(turtle) then
        turtle, shown = nil, nil
        net.log("PROBLEM: the swimming turtle is gone")
    end
    if not turtle then
        if role == "join" then net.try("looking for the swimming turtle", look) end
        return
    end
    if role == "host" then net.try("time of the swimming turtle", function() keepTime(list, me) end) end
    net.try("who is on the swimming turtle", function() watchRiders(list) end)
    net.try("place of the swimming turtle", watchPlace)
end

local function everyFrame()
    if not turtle or not time or not valid(turtle) then return end
    local count = system():GetFrameCount()
    if count == frame then return end
    frame = count
    local pc = net.controller()
    if not pc or not valid(pc.Pawn) then return end
    local world = pc:GetWorld()
    local own = statics():GetGlobalTimeDilation(world)
    if own < STOPPED then return end        -- nothing moves for this player now
    local passed = statics():GetWorldDeltaSeconds(world) / own
    local before = shown
    if not shown then shown = current()
    else
        shown = (shown + passed * time.speed) % lap()
        local off = (current() - shown + lap() / 2) % lap() - lap() / 2
        if math.abs(off) > JUMP and not standsOnIt(pc.Pawn) then
            shown = current()
            net.log(string.format("swimming turtle: put in step, was %.1f s off", off))
        else
            local most = CATCH_UP * passed
            shown = (shown + math.max(-most, math.min(most, off * math.min(SMOOTH * passed, 1)))) % lap()
        end
    end
    if shown ~= before or time.speed ~= moving then
        moving = time.speed
        placeAt(shown, time.speed / own)
    end
end

-- ----------------------------------------------------------- used by the others
-- course.lua, when the map is built. Nil: there is none on this map.
-- { model = one of the game's own, from, to = middle of the shell, yaw = looks along its way, seconds = one way, size, rest = seconds at the first end }
function Swim.begin(p)
    plan, turtle, time, shown, aboard, late, level = nil, nil, nil, nil, {}, false, nil
    if not p then return end
    local class = p.model:GetClass():GetFName():ToString()
    if not MIDDLE[class] then error("only the turtle can swim, not " .. class) end
    if p.seconds < 3 * EASE then error("too fast for the swimming turtle, it needs at least " .. 3 * EASE .. " s") end
    plan = { class = class, middle = MIDDLE[class], from = p.from, to = p.to, yaw = p.yaw, seconds = p.seconds, size = p.size, rest = p.rest }
    plannedAt, lookedAt, toldAt = os.clock(), 0, 0
    if net.state() == "host" then make(p.model) end
end

-- recall.lua: is this object the swimming one? It must not become a ride.
function Swim.owns(actor)
    if not plan then return false end
    if turtle and valid(turtle) then return actor:GetAddress() == turtle:GetAddress() end
    return net.state() == "join" and actor:GetClass():GetFName():ToString() == plan.class and isGiant(actor)
end

function Swim.reset() Swim.begin(nil) end

function Swim.start(api)
    net = api
    Link.on("swim", nil, function(text)
        local phase, speed, names = text:match("^(%S+) (%S+) (%S+)$")
        if not plan or not phase then return end
        setTime(tonumber(phase), tonumber(speed))
        level = {}
        for name in names:gmatch("[^,]+") do level[name] = true end
    end)
    LoopInGameThreadWithDelay(1, function() net.try("the swimming turtle", everyFrame) end)
end

return Swim
