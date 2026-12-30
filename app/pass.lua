-- ============================================================================
--  The dragon of an extra map (course.lua). There is ONE for everybody, and one try per player.
--  Not to be confused with dragon.lua, which is about the original climb. Its lines in racemap.txt
--  (without the first one there is no dragon; places are in cm from the start, times in seconds after the cry):
--
--    dragon      | object | x | y | height of the floor | trigger: cm around that place | seconds on it
--                | place: cm around it | shared at | moment | solid from | carries until | wings start at | size
--    dragonway   | second | x | y | height          two or more, the first at second 0
--    dragonpush  | from | to | x | y | height | x | y | height | push x | y | up       two corners of a box
--    dragonsound | second, or near | drakon2 or drakonWings      near: under the place, for who comes there with a try left
--    dragonglide | from | to                        its wings stand still
--    dragonfloor | length | width | above the bone | slope     of the floor on its back, FLAT when left out; slope in degrees, above 0: rises towards the head
--
--  The way is where the feet of somebody are who stands on the middle of its back. Between the points it
--  flies in a smooth curve and looks where it flies. "wings start at" is the second of its own movement
--  with which it begins, so that a beat can be put on the moment.
--
--   * A player with a try left who stands at the trigger long enough starts it, and that was their try.
--     Everybody else with a try left who is at the place at "shared at" shares the flight and has had theirs too.
--   * Is it out already, it vanishes wherever it is and starts from the beginning for that player. It only
--     waits until the pass before is over: AFTER seconds behind the moment, or until its back is empty.
--   * What carries is not its body, which bends with every beat and shakes people off, but an unseen
--     floor on its back, as steep as the back, that glides evenly along the way. The body touches nobody, neither do the wings.
--     The floor is the box with which the original starts the dragon; every PC knows it by the same name.
--   * It is solid only for those who share the flight, and no longer once they have missed or left it.
--     With nobody on it after the pass, and after "carries until", it is solid for nobody.
--   * After the pass it flies on. Whoever is in one of the boxes at that time is pushed, once per flight
--     and box, but nobody who rides on it.
--   * A new race or a new game gives everybody a new try. Falling or joining again does not: the host remembers it.
--
--  It is the game's own dragon, moved here for this session. Every PC knows it by the same name, so
--  somebody standing on it is followed relative to it.
--  The host decides when it starts and says so once. Every PC then flies the same way by its own clock,
--  from the moment it hears of it. So the time from the cry to the right moment is the same on every
--  screen, whatever the connection is like. Later news only matter if they differ by more than IN_STEP.
-- ============================================================================
local Pass = {}
local Link = require("link")
local Records = require("records")

-- The floor on its back: along, across, cm from the bone in the middle of the back up to the feet of somebody standing there,
-- degrees it rises towards the head. Measured with the wings low, as they stand in the glide (2026-12-29): the feet are then at most
-- 35 above or 17 in its middle line. In another pose of the wings it lies differently. Somebody can stand with their middle up to about 35 beyond its edge.
local FLAT       = { long = 600, wide = 400, high = 193, slope = 23.5 }
local THICK      = 20       -- half of its thickness
local PEOPLE, BLOCKS, THING = 2, 2, 1   -- collision: the kind players are, what stops them, the kind the floor is
local BACK, FRONT = "spine_04", "spine_08"      -- bones; from one to the other is the way it looks
local AFTER      = 1.5      -- seconds after the moment until it may start again, or stops being solid for who missed it
local OFF_FOR    = 1        -- seconds without contact after which somebody has left it
local FLOOR      = 60       -- cm the feet may be above or below the floor at the trigger
local TALL       = 300      -- ...and at the place
local TELL_EVERY = 2
local IN_STEP    = 0.15     -- seconds
local JUMP       = 1.5      -- seconds; further away it jumps, but never with this player on it
local CATCH_UP, SMOOTH = 0.25, 2
local STOPPED    = 0.01     -- this PC's own game stands still
local PLAYING, WALKING = 0, 1
local MOVABLE    = 2
local NOTHING, SOLID = 0, 3
local ALWAYS     = 0        -- its bones move also while nobody sees it
local SOUNDS     = { drakon2 = true, drakonWings = true }

local net
local plan = nil            -- the lines of the map, places in the world
local d = nil               -- { actor, skin, floor, back, offset, yaw, looks, actorYaw, pitch, roll }
local time = nil            -- { phase, speed, at }; nil: it is away
local run = 0               -- number of the flight
local checked = 0           -- host: second up to which it was looked who shares it
local sharing = {}          -- player id -> true: whose flight this is
local tried = {}            -- player id -> true: has had their try
local shown, moving, solid, seen = nil, nil, nil, nil
local since = {}            -- host: player id -> how long at the trigger
local toldAt, frame, myId = 0, nil, nil
local onIt = {}             -- player id -> when they last stood on it
local rider = {}            -- player id -> { who, second of the flight at which they last stood on it }, for the log
local through = {}          -- pawn address -> pawn: can't be touched by it now
local pushed = {}           -- boxes that have pushed this player in this flight
local played = {}           -- sounds of this flight
local near = false          -- this player is at the place

local function valid(o) return net.valid(o) end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end
local function system() return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary") end
local function current() return time.phase + time.speed * (os.clock() - time.at) end
local function last() return plan.way[#plan.way].t end

-- ------------------------------------------------------------------ its way
-- A smooth curve through all points: place and speed at a moment.
local function slope(i, k)
    local w = plan.way
    local a, b = w[math.max(i - 1, 1)], w[math.min(i + 1, #w)]
    if i > 1 and i < #w and (w[i][k] == a[k] or w[i][k] == b[k]) then return 0 end      -- a level stretch stays exactly level
    return (b[k] - a[k]) / (b.t - a.t)
end
local function onItsWay(t)
    local w = plan.way
    t = math.max(0, math.min(t, last()))
    local i = 1
    while i < #w - 1 and t >= w[i + 1].t do i = i + 1 end
    local a, b = w[i], w[i + 1]
    local long = b.t - a.t
    local u = (t - a.t) / long
    local place, pace = {}, {}
    for _, k in ipairs({ "x", "y", "z" }) do
        local m, n = slope(i, k) * long, slope(i + 1, k) * long
        place[k] = (2 * u ^ 3 - 3 * u ^ 2 + 1) * a[k] + (u ^ 3 - 2 * u ^ 2 + u) * m + (3 * u ^ 2 - 2 * u ^ 3) * b[k] + (u ^ 3 - u ^ 2) * n
        pace[k] = ((6 * u ^ 2 - 6 * u) * (a[k] - b[k]) + (3 * u ^ 2 - 4 * u + 1) * m + (3 * u ^ 2 - 2 * u) * n) / long
    end
    return place, pace
end

-- Its back moves with every beat of its wings, and other than when the map was built. So it is measured anew in
-- every frame and held on the way: the timing then depends on neither the pose nor the beat.
local function measureBack()
    local b, l, turn = d.skin:GetSocketLocation(d.back), d.actor:K2_GetActorLocation(), math.rad(d.looks - d.yaw)
    local x, y, cos, sin = b.X - l.X, b.Y - l.Y, math.cos(turn), math.sin(turn)
    local z = b.Z + plan.flat.high * plan.size
    -- how far it really was from where the last frame wanted it
    if d.wanted and solid and shown <= plan.moment then
        d.astray = math.max(d.astray or 0, math.sqrt((b.X - d.wanted.x) ^ 2 + (b.Y - d.wanted.y) ^ 2 + (z - d.wanted.z) ^ 2))
    end
    d.offset = { x = x * cos + y * sin, y = y * cos - x * sin, z = z - l.Z }
end

local function placeAt(phase, speed)
    local p, v = onItsWay(phase)
    if v.x * v.x + v.y * v.y > 100 then d.looks = math.deg(math.atan(v.y, v.x)) end
    local turn = math.rad(d.looks - d.yaw)
    local cos, sin, o = math.cos(turn), math.sin(turn), d.offset
    d.wanted = p
    local at = { X = p.x - (o.x * cos - o.y * sin), Y = p.y - (o.x * sin + o.y * cos), Z = p.z - o.z }
    d.actor:K2_SetActorLocationAndRotation(at, { Pitch = d.pitch, Yaw = (d.actorYaw + d.looks - d.yaw) % 360, Roll = d.roll }, false, {}, true)
    -- whoever jumps on it keeps its speed
    local pace = { X = v.x * speed, Y = v.y * speed, Z = v.z * speed }
    d.actor.RootComponent.ComponentVelocity = pace
    -- its upper side goes through the point of the way, also when it slopes
    local slope, h = math.rad(plan.flat.slope), math.rad(d.looks)
    local ahead = THICK * math.sin(slope)
    d.floor:K2_SetWorldLocationAndRotation({ X = p.x + ahead * math.cos(h), Y = p.y + ahead * math.sin(h), Z = p.z - THICK * math.cos(slope) },
        { Pitch = plan.flat.slope, Yaw = d.looks % 360, Roll = 0 }, false, {}, true)
    d.floor.ComponentVelocity = pace
end

-- ------------------------------------------------------------- getting hold of it
-- From now on only this file moves it: the game's own start and end are switched off.
local function takeOver(actor)
    local skin, body, root = actor.SkeletalMesh, actor.Cube, actor.RootComponent
    for _, part in ipairs({ skin or false, body or false, root or false, actor.Timeline or false, actor.Box or false, actor.BoxEnd or false }) do
        if not part or not valid(part) then error("the dragon is built differently in this game version") end
    end
    actor.Timeline:Stop()
    local floor = actor.Box
    floor:SetCollisionEnabled(NOTHING)
    floor:SetGenerateOverlapEvents(false)
    skin:SetCollisionEnabled(NOTHING)
    body:SetCollisionEnabled(NOTHING)
    actor.BoxEnd:SetCollisionEnabled(NOTHING)
    if root.Mobility ~= MOVABLE then root:SetMobility(MOVABLE) end
    actor:SetActorScale3D({ X = plan.size, Y = plan.size, Z = plan.size })
    if floor.Mobility ~= MOVABLE then floor:SetMobility(MOVABLE) end
    floor:SetWorldScale3D({ X = 1, Y = 1, Z = 1 })
    floor:SetBoxExtent({ X = plan.flat.long / 2, Y = plan.flat.wide / 2, Z = THICK }, false)
    -- Only people stand on it. Cameras and the feeling for edges to climb go through, so nobody pulls themselves up on it.
    floor:SetCollisionObjectType(THING)
    floor:SetCollisionResponseToAllChannels(NOTHING)
    floor:SetCollisionResponseToChannel(PEOPLE, BLOCKS)
    skin.VisibilityBasedAnimTickOption = ALWAYS
    local bones = {}
    for i = 0, skin:GetNumBones() - 1 do
        local name = skin:GetBoneName(i)
        for _, start in ipairs({ BACK, FRONT }) do if name:ToString():sub(1, #start) == start then bones[start] = name end end
    end
    if not bones[BACK] or not bones[FRONT] then error("the dragon has other bones in this game version") end
    local back, front = skin:GetSocketLocation(bones[BACK]), skin:GetSocketLocation(bones[FRONT])
    local l, r = actor:K2_GetActorLocation(), actor:K2_GetActorRotation()
    if (front.X - back.X) ^ 2 + (front.Y - back.Y) ^ 2 < 100 then error("can't tell where the dragon looks") end
    local yaw = math.deg(math.atan(front.Y - back.Y, front.X - back.X))
    d = { actor = actor, skin = skin, floor = floor, back = bones[BACK], yaw = yaw, looks = yaw, actorYaw = r.Yaw, pitch = r.Pitch, roll = r.Roll,
        offset = { x = back.X - l.X, y = back.Y - l.Y, z = back.Z - l.Z + plan.flat.high * plan.size } }
    net.log(string.format("dragon of the map: ready, middle of its back %.0f %.0f %.0f from its own point, looks along %.0f, way of %.0f s, %d boxes, floor %.0f by %.0f, %.0f above the bone, slope %.1f",
        d.offset.x, d.offset.y, d.offset.z, yaw, last(), #plan.boxes, plan.flat.long, plan.flat.wide, plan.flat.high, plan.flat.slope))
end

local function setSolid(on)
    if solid == on then return end
    solid = on
    d.floor:SetCollisionEnabled(on and SOLID or NOTHING)
end
local function setSeen(on)
    if seen == on then return end
    seen = on
    d.skin:SetHiddenInGame(not on, false)
    d.skin:SetVisibility(on, false)
    if not on then
        d.skin:Stop()
        for name in pairs(SOUNDS) do
            local s = d.actor[name]
            if s and valid(s) then s:Stop() end
        end
    end
end

-- ------------------------------------------------------------------ its start and end
local function goAway()
    time, sharing, shown, moving = nil, {}, nil, nil
    if d then setSolid(false) setSeen(false) end
end
local function gotOff(id)
    net.log(string.format("dragon of the map: %s left it at %.2f s", rider[id].who, rider[id].at))
    onIt[id], rider[id] = nil, nil
end
local function begin(number, phase, speed)
    for id in pairs(rider) do gotOff(id) end
    goAway()
    run, time, pushed, played, checked = number, { phase = phase, speed = speed, at = os.clock() }, {}, {}, 0
    for i, s in ipairs(plan.sounds) do if s.t and s.t < phase - 1 then played[i] = true end end
    played.moment = phase > plan.moment     -- joined later: there is nothing to say about it
end

local function words(ids)
    local list = {}
    for id in pairs(ids) do list[#list + 1] = id end
    return #list > 0 and table.concat(list, ",") or "-"
end
local function numbers(text)
    local ids = {}
    for id in text:gmatch("%d+") do ids[tonumber(id)] = true end
    return ids
end
local function tell()
    toldAt = os.clock()
    Link.toAll("pass", string.format("%d %.3f %.3f %s %s", run, time and current() or -1, time and time.speed or 0, words(sharing), words(tried)))
end

-- ------------------------------------------------------------------------ host
local function within(pawn, wide, tall)
    local l, a = pawn:K2_GetActorLocation(), plan.at
    local feet = l.Z - pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
    return (l.X - a.x) ^ 2 + (l.Y - a.y) ^ 2 <= wide * wide and math.abs(feet - a.z) <= tall
end
local function share(p)
    local r = Records.of(p.state)
    if r then r.dragonTried = true end
    sharing[p.id], tried[p.id] = true, true
    net.log("dragon of the map: this is the try of " .. (p.mine and "you" or "another player"))
end

-- Can it start from the beginning now?
local function free()
    if not time then return true end
    local phase = current()
    return phase > plan.moment + AFTER and (next(onIt) == nil or phase > plan.carries)
end

-- Somebody who waits while it isn't free starts it the moment it is.
local function watchTrigger(list, passed)
    local here, starter = {}, nil
    for _, p in ipairs(list) do
        if Records.of(p.state) and not tried[p.id] and p.stop == PLAYING and p.pawn.CharacterMovement.MovementMode == WALKING and within(p.pawn, plan.trigger, FLOOR) then
            here[p.id] = (since[p.id] or 0) + passed
            if here[p.id] >= plan.hold and not starter then starter = p end
        end
    end
    since = here
    if not starter or not free() then return false end
    since = {}
    net.log("dragon of the map: started" .. (time and string.format(", it was out for %.1f s", current()) or ""))
    begin(run + 1, 0, 1)
    share(starter)
    return true
end

-- Slow motion counts only for those whose flight it is. While anybody's game stands still, it waits.
local function speedFor(list)
    local fastest, all = 0, 0
    for _, p in ipairs(list) do
        if p.stop ~= PLAYING then return 0 end
        all = math.max(all, p.speed)
        if sharing[p.id] then fastest = math.max(fastest, p.speed) end
    end
    return math.min(fastest > 0 and fastest or all, 1)
end

local function lead(list, passed)
    tried = {}
    for _, p in ipairs(list) do
        local r = Records.of(p.state)
        if r and r.dragonTried then tried[p.id] = true end
    end
    local news = watchTrigger(list, passed)
    if time then
        local phase, speed = current(), speedFor(list)
        if math.abs(speed - time.speed) > 0.01 or speed == 0 and time.speed ~= 0 then
            time, news = { phase = phase, speed = speed, at = os.clock() }, true
        end
        if checked < plan.shared and phase >= plan.shared then
            for _, p in ipairs(list) do
                if Records.of(p.state) and not tried[p.id] and within(p.pawn, plan.wide, TALL) then share(p) news = true end
            end
        end
        checked = phase
        if phase > last() then
            goAway()
            net.log("dragon of the map: its way is over")
            news = true
        end
    end
    if news or os.clock() - toldAt > TELL_EVERY then tell() end
end

-- ------------------------------------------------------------------- every PC
local function standsOnIt(pawn)
    local base = pawn.BasedMovement.MovementBase
    if not valid(base) then return false end
    local owner = base:GetOwner()
    return valid(owner) and owner:GetAddress() == d.actor:GetAddress()
end

local function letThrough(pawn, on)
    local key = pawn:GetAddress()
    if on == (through[key] ~= nil) then return end
    pawn.CapsuleComponent:IgnoreActorWhenMoving(d.actor, on)
    through[key] = on and pawn or nil
end

local function watchPlayers(list)
    local clock, here, pawns = os.clock(), {}, {}
    for _, p in ipairs(list) do
        here[p.id], pawns[p.pawn:GetAddress()] = true, true
        local who = p.mine and "you" or "another player"
        if time and solid and standsOnIt(p.pawn) then
            if not onIt[p.id] then net.log(string.format("dragon of the map: %s got on at %.2f s", who, shown or 0)) end
            onIt[p.id], rider[p.id] = clock, { who = who, at = shown or 0 }
        elseif onIt[p.id] and clock - onIt[p.id] > OFF_FOR then
            gotOff(p.id)
        end
        letThrough(p.pawn, time ~= nil and (not sharing[p.id] or (shown or 0) > plan.moment + AFTER and not onIt[p.id]))
    end
    for id in pairs(onIt) do if not here[id] then onIt[id], rider[id] = nil, nil end end
    for key in pairs(through) do if not pawns[key] then through[key] = nil end end
end

local function play(name)
    local s = d.actor[name]
    if not s or not valid(s) then error("the dragon has no sound " .. name) end
    s:Play(0)
end
-- Somebody with a try left comes to the place. It is the same whether the dragon is out or not.
local function growl(me)
    local before = near
    near = within(me.pawn, plan.wide, TALL)
    if before or not near or tried[me.id] then return end
    for _, s in ipairs(plan.sounds) do
        if not s.t then
            local from = d.actor[s.name]
            if not from or not valid(from) or not valid(from.Sound) then error("the dragon has no sound " .. s.name) end
            local at = { X = plan.at.x, Y = plan.at.y, Z = plan.at.z - 1000 }
            statics():PlaySoundAtLocation(me.pawn, from.Sound, at, { Pitch = 0, Yaw = 0, Roll = 0 }, 1, 1, 0, nil, nil, nil, nil)
        end
    end
end

local function push(pawn)
    if onIt[myId] or time.speed == 0 then return end        -- it stands still while anybody is paused
    for i, b in ipairs(plan.boxes) do
        if not pushed[i] and shown >= b.from and shown <= b.to then
            local l = pawn:K2_GetActorLocation()
            local feet = l.Z - pawn.CapsuleComponent:GetScaledCapsuleHalfHeight()
            if l.X >= b.x1 and l.X <= b.x2 and l.Y >= b.y1 and l.Y <= b.y2 and feet >= b.z1 and feet <= b.z2 then
                pushed[i] = true
                pawn:LaunchCharacter(b.push, true, true)
                net.log(string.format("dragon of the map: pushed you at %.2f s, box %d", shown, i))
            end
        end
    end
end

-- ---------------------------------------------------------------------- loops
-- For every new player list.
function Pass.tick(role, _, list, me, passed)
    if not plan or not d then return end
    if not valid(d.actor) then
        d, time = nil, nil
        net.log("PROBLEM: the dragon of the map is gone")
        return
    end
    myId = me.id
    net.try("who is on the dragon", function() watchPlayers(list) end)
    if role == "host" then net.try("leading the dragon", function() lead(list, passed) end) end
    net.try("growl of the dragon", function() growl(me) end)
end

local function gliding(t)
    for _, g in ipairs(plan.glides) do if t >= g.from and t <= g.to then return true end end
    return false
end

local function everyFrame()
    if not d or not time or not valid(d.actor) then return end
    local count = system():GetFrameCount()
    if count == frame then return end
    frame = count
    local pc = net.controller()
    if not pc or not valid(pc.Pawn) then return end
    local world = pc:GetWorld()
    local own = statics():GetGlobalTimeDilation(world)
    if own < STOPPED then return end        -- nothing moves for this player now
    local passed = statics():GetWorldDeltaSeconds(world) / own
    local first = shown == nil
    if first then shown = current()
    else
        shown = shown + passed * time.speed
        local off = current() - shown
        if math.abs(off) > JUMP and not standsOnIt(pc.Pawn) then
            shown = current()
            net.log(string.format("dragon of the map: put in step, was %.1f s off", off))
        else
            local most = CATCH_UP * passed
            shown = shown + math.max(-most, math.min(most, off * math.min(SMOOTH * passed, 1)))
        end
    end
    if shown > last() then setSolid(false) setSeen(false) return end
    if first then d.wanted, d.astray = nil, nil else measureBack() end
    placeAt(shown, time.speed / own)
    if first then
        d.skin:Play(true)
        d.skin:SetPosition(plan.wings + shown, false)
    end
    local rate = gliding(shown) and 0 or time.speed / own
    if rate ~= moving then
        moving = rate
        d.skin:SetPlayRate(rate)
    end
    setSeen(true)
    setSolid(shown >= plan.solid and shown <= plan.carries and (shown <= plan.moment + AFTER or next(onIt) ~= nil or standsOnIt(pc.Pawn)))
    for i, s in ipairs(plan.sounds) do
        if s.t and not played[i] and shown >= s.t then
            played[i] = true
            net.try("sound of the dragon", function() play(s.name) end)
        end
    end
    -- the log must show the same second and the same place on every PC and every time
    if not played.moment and shown >= plan.moment then
        played.moment = true
        local b, l = d.skin:GetSocketLocation(d.back), pc.Pawn:K2_GetActorLocation()
        net.log(string.format("dragon of the map: the moment, %.3f s, flight %d, back planned at %.0f %.0f %.0f, is at %.0f %.0f %.0f, at most %.0f cm astray since it is solid, you at %.0f %.0f %.0f",
            shown, run, d.wanted.x, d.wanted.y, d.wanted.z, b.X, b.Y, b.Z + plan.flat.high * plan.size, d.astray or -1, l.X, l.Y, l.Z))
    end
    if myId then net.try("push of the dragon", function() push(pc.Pawn) end) end
end

-- ----------------------------------------------------------- used by the others
-- One line of the map. Returns nil if it can't be read.
function Pass.read(line)
    local kind, n = line[1], {}
    for i = 2, #line do n[i - 1] = tonumber(line[i]) end
    local function all(from, to)
        for i = from, to do if not n[i] then return false end end
        return #line == to + 1
    end
    if kind == "dragon" and all(2, 13) and n[5] > 0 and n[6] >= 0 and n[7] >= n[5] and n[8] > 0 and n[9] > n[8] and n[10] >= n[8] and n[10] < n[9] and n[11] > n[9] + AFTER and n[12] >= 0 and n[13] > 0 then
        return { kind = kind, name = line[2], at = { n[2], n[3], n[4] }, trigger = n[5], hold = n[6], wide = n[7], shared = n[8], moment = n[9], solid = n[10], carries = n[11], wings = n[12], size = n[13] }
    elseif kind == "dragonway" and all(1, 4) then return { kind = kind, t = n[1], at = { n[2], n[3], n[4] } }
    elseif kind == "dragonpush" and all(1, 11) and n[2] > n[1] then
        return { kind = kind, from = n[1], to = n[2], a = { n[3], n[4], n[5] }, b = { n[6], n[7], n[8] }, push = { X = n[9], Y = n[10], Z = n[11] } }
    elseif kind == "dragonsound" and #line == 3 and SOUNDS[line[3]] and (n[1] or line[2] == "near") then return { kind = kind, t = n[1], name = line[3] }
    elseif kind == "dragonglide" and all(1, 2) and n[2] > n[1] then return { kind = kind, from = n[1], to = n[2] }
    elseif kind == "dragonfloor" and (all(1, 2) or all(1, 4)) and n[1] > 0 and n[2] > 0 and math.abs(n[4] or 0) < 30 then
        return { kind = kind, long = n[1], wide = n[2], high = n[3] or FLAT.high, slope = n[4] or FLAT.slope }
    end
end

-- course.lua, when the map is built, with all lines of the kinds above. Nil: there is none on this map.
-- toWorld makes a place of the map one of the world.
function Pass.begin(lines, toWorld)
    if d and valid(d.actor) then
        for _, pawn in pairs(through) do if valid(pawn) then net.try("the dragon", function() pawn.CapsuleComponent:IgnoreActorWhenMoving(d.actor, false) end) end end
    end
    plan, d, time, sharing, tried, shown, moving, solid, seen = nil, nil, nil, {}, {}, nil, nil, nil, nil
    since, onIt, rider, through, pushed, played, near, toldAt, run, checked = {}, {}, {}, {}, {}, {}, false, 0, 0, 0
    if not lines or #lines == 0 then return end
    local main
    local made = { flat = FLAT, way = {}, boxes = {}, sounds = {}, glides = {} }
    for _, l in ipairs(lines) do
        if l.kind == "dragon" then
            if main then error("there can be only one dragon") end
            main = l
        elseif l.kind == "dragonway" then
            local before, p = made.way[#made.way], toWorld(l.at)
            if before and l.t <= before.t then error("the dragon's way is not in order at second " .. l.t) end
            made.way[#made.way + 1] = { t = l.t, x = p.X, y = p.Y, z = p.Z }
        elseif l.kind == "dragonpush" then
            local a, b = toWorld(l.a), toWorld(l.b)
            made.boxes[#made.boxes + 1] = { from = l.from, to = l.to, push = l.push, x1 = math.min(a.X, b.X), x2 = math.max(a.X, b.X),
                y1 = math.min(a.Y, b.Y), y2 = math.max(a.Y, b.Y), z1 = math.min(a.Z, b.Z), z2 = math.max(a.Z, b.Z) }
        elseif l.kind == "dragonfloor" then made.flat = l
        elseif l.kind == "dragonsound" then made.sounds[#made.sounds + 1] = l
        else made.glides[#made.glides + 1] = l end
    end
    if not main then error("lines about a dragon, but no dragon") end
    if #made.way < 2 or made.way[1].t ~= 0 then error("the dragon needs a way of two or more points that begins at second 0") end
    if made.way[#made.way].t < main.carries then error("the dragon's way ends before its back stops carrying") end
    for k, v in pairs(main) do made[k] = v end
    local at = toWorld(main.at)
    made.at = { x = at.X, y = at.Y, z = at.Z }
    plan = made
    for _, actor in ipairs(FindAllOf("BP_DRAGON_C") or {}) do
        if valid(actor) and actor:GetFName():ToString() == plan.name then takeOver(actor) break end
    end
    if not d then error("the game has no " .. plan.name) end
    goAway()
    placeAt(0, 0)
end

-- race.lua on the host: a new race begins, everybody has a new try.
function Pass.renew()
    if not plan or not d then return end
    for _, r in ipairs(Records.all()) do r.dragonTried = nil end
    since, tried = {}, {}
    goAway()
    tell()
    net.log("dragon of the map: everybody has a new try")
end

function Pass.reset() Pass.begin(nil) end

function Pass.start(api)
    net = api
    Link.on("pass", nil, function(text)
        if not plan or not d or not valid(d.actor) then return end
        local number, phase, speed, whose, had = text:match("^(%d+) (%S+) (%S+) (%S+) (%S+)$")
        if not number then return end
        number, phase, speed = tonumber(number), tonumber(phase), tonumber(speed)
        tried = numbers(had)
        if phase < 0 then
            if time then goAway() end
            run = number
            return
        end
        if not time or number ~= run then begin(number, phase, speed)
        elseif math.abs(speed - time.speed) > 0.001 or math.abs(phase - current()) > IN_STEP then
            time = { phase = phase, speed = speed, at = os.clock() }
        end
        sharing = numbers(whose)
    end)
    LoopInGameThreadWithDelay(1, function() net.try("the dragon of the map", everyFrame) end)
end

return Pass
