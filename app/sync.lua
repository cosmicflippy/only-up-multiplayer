-- ============================================================================
--  Keeps elevators, the ship and other rides in the same place for everybody.
--
--  Every PC moves its own copy of a ride, at its own game speed. After slow motion or a
--  pause the copies were apart, and nothing brought them together again. So for every ride
--  that is under way, one player's copy is the right one, and the others follow it:
--  somebody who is on it, otherwise whoever is nearest. That player's own ride is never
--  touched, so it feels exactly as in the original game, also in slow motion.
--
--  The host chooses that player ("driver") and passes the position on. Followers run a
--  little faster or slower until they are level. They only jump when far behind, and never
--  with this player on board.
--
--  The original game turns a ride around when anybody gets off. Here it goes on as long as
--  somebody is still on it, unless it was called back: every PC sees to that for its own
--  player (keepGoing), and the others follow that player's copy.
-- ============================================================================
local Sync = {}

local PREFIX     = "OUMR_"
local LOOK_EVERY = 0.1      -- seconds
local TELL_EVERY = 0.4      -- seconds between messages about a ride
local FRESH      = 2        -- seconds a message counts
local KEEP_GOING = 3        -- seconds a ride is still talked about after it has come to rest
local JUMP       = 1        -- seconds of travel; followers further away jump
local CLOSE      = 0.03     -- seconds of travel; near enough
local CATCH_UP   = 0.25     -- largest change of speed while catching up
local NEARER     = 0.7      -- another player must be this much nearer to become the driver
local EDGE       = 0.05     -- the game must reach both ends of a ride by itself
local STOPPED    = 0.01     -- this PC's own game stands still (a pause)
local EMPTY      = 3.5      -- seconds without anybody; some elevators wait 3 before they turn around
local EMPTY_NOW  = 0.3      -- the same when the ride itself had already turned around with nobody on it
local ARRIVING   = 0.15     -- the first part of a ride's way, where it can meet waiting players
local NUDGED     = 0.5      -- seconds in the air after which a waiting player is taken to be boarding
local CALLED     = 1.5      -- seconds after a call in which older news can still arrive

local net
local lookedAt = 0
local groundAt = nil         -- when this player last stood on something that never moves

local function valid(o) return net.valid(o) end
local function dilation(pc) return math.max(StaticFindObject("/Script/Engine.Default__GameplayStatics"):GetGlobalTimeDilation(pc:GetWorld()), 0.0001) end
local function idOf(pawn) return valid(pawn.PlayerState) and pawn.PlayerState.PlayerId or -1 end

-- What this PC's copy does: position, direction (1, -1, 0), called back, player on board
local function own(r, pawn)
    local way = not r.timer:IsPlaying() and 0 or r.timer:IsReversing() and -1 or 1
    return { at = r.timer:GetPlaybackPosition(), way = way, coming = r.coming == true, aboard = r.box:IsOverlappingActor(pawn) }
end
local function active(s) return s.way ~= 0 or s.at > EDGE end

local function write(name, driver, s, speed)
    return string.format("%s%s:%d:%d:%d:%d:%d:%d", PREFIX, name, driver, math.floor(s.at * 100 + 0.5), s.way + 1,
        s.coming and 1 or 0, s.aboard and 1 or 0, math.floor(speed * 1000 + 0.5))
end
local function read(text)
    local name, driver, at, way, coming, aboard, speed = text:match("^" .. PREFIX .. "(.+):(%-?%d+):(%d+):(%d):(%d):(%d):(%d+)$")
    if not name then return end
    return name, tonumber(driver), { at = tonumber(at) / 100, way = tonumber(way) - 1, coming = coming == "1",
        aboard = aboard == "1", speed = tonumber(speed) / 1000, heard = os.clock() }
end

local function free(r) if r.rate then r.rate = nil r.timer:SetPlayRate(r.base) end end

-- Called back, as far as this PC knows from itself or from the others?
local function called(r)
    if r.coming then return true end
    local s = r.truth or (r.reports and r.driver and r.reports[r.driver])
    return s ~= nil and s.coming and os.clock() - s.heard < FRESH
end

-- Standing on something that never moves, so only next to the ride. A ride coming down nudges
-- a waiting player, who is then in the air for moments: that still counts as standing there.
local function onGround(pawn)
    local base = pawn.BasedMovement.MovementBase
    if pawn.CharacterMovement.MovementMode == 1 and valid(base) then
        groundAt = base.Mobility == 0 and os.clock() or nil
        return groundAt ~= nil
    end
    return groundAt ~= nil and os.clock() - groundAt < NUDGED
end

local function standsOn(r, pawn)
    local base = pawn.BasedMovement.MovementBase
    if not valid(base) then return false end
    local owner = base:GetOwner()
    return valid(owner) and owner:GetAddress() == r.actor:GetAddress()
end

-- Has it already left with somebody else, while this player still waits beside it?
local function leftWithout(r, pawn)
    local function going(id, s)
        if not s or s.way <= 0 or s.coming or os.clock() - s.heard > FRESH then return false end
        for _, p in ipairs(net.pawns()) do if idOf(p) == id then return standsOn(r, p) end end
        return false
    end
    if net.state() ~= "host" then return r.driver ~= nil and r.driver ~= idOf(pawn) and going(r.driver, r.truth) end
    for id, s in pairs(r.reports or {}) do if going(id, s) then return true end end
    return false
end

-- With this player on board, a ride that was not called back goes forward. Somebody who only
-- waits at its start is not on board: the game takes them for a passenger as soon as a ride
-- coming down touches them, and it then went up and down in front of them without arriving.
-- Close to its start such a ride arrives first (held), even if it lifts them up a little, and
-- then leaves with whoever is on it. It is not held back from somebody else who already rides it.
-- Gives back the new direction if it was changed.
local function keepGoing(r, pawn)
    if r.stays or called(r) or not r.box:IsOverlappingActor(pawn) then return end
    local waiting, at = onGround(pawn), r.timer:GetPlaybackPosition()
    if (waiting or r.held) and r.back and leftWithout(r, pawn) then
        r.back, r.held = nil, nil
        if r.timer:IsPlaying() and not r.timer:IsReversing() then return end
        r.owed = true
        r.timer:Play()
        return 1
    end
    if waiting and r.back and at < r.timer:GetTimelineLength() * ARRIVING then r.held = true end
    if not r.timer:IsPlaying() then
        if r.back and not waiting and at <= EDGE then
            r.back, r.held = nil, nil
            r.timer:Play()
            return 1
        end
    elseif r.timer:IsReversing() then
        if waiting or r.held then r.back = true return end
        r.back, r.owed = nil, true
        r.timer:Play()
        return 1
    elseif not waiting and not r.held then
        if pawn.CharacterMovement.MovementMode == 1 then r.back = nil end
    elseif r.back and at > EDGE then
        r.timer:Reverse()
        return -1
    end
end

-- Remembers that a ride is on its way back, until it is back or really leaves again.
local function watchBack(r, mine)
    if mine.way > 0 and not mine.aboard then
        r.leftAt = r.leftAt or os.clock()
        if os.clock() - r.leftAt > 1 then r.back, r.held = nil, nil end
        return
    end
    r.leftAt = nil
    if mine.way < 0 then r.back = true elseif mine.way == 0 and not mine.aboard then r.back, r.held = nil, nil end
end

-- The game turns a ride around only at the moment somebody gets off. If that was undone for a
-- player who then got off as well, it is made up for here, so no ride leaves without anybody.
local function anybodyOn(r, pawns)
    for _, pawn in ipairs(pawns) do if r.box:IsOverlappingActor(pawn) then return true end end
    return false
end
local function turnEmpty(r, me, mine, pawns)
    if not r.owed then return end
    if mine.way < 0 or mine.at <= EDGE or r.coming then r.owed, r.emptyAt, r.turned = nil, nil, nil return end
    if anybodyOn(r, pawns) then r.emptyAt, r.turned = nil, nil return end
    r.emptyAt = r.emptyAt or os.clock()
    if os.clock() - r.emptyAt < (r.turned and EMPTY_NOW or EMPTY) or (#pawns > 1 and r.driver and r.driver ~= me) then return end
    r.owed, r.emptyAt, r.turned = nil, nil, nil
    r.timer:Reverse()
    mine.way = -1
    net.log("nobody on it any more, going back: " .. r.name)
end

-- Brings this PC's copy to where the driver's copy is.
local function follow(r, truth, pc, mine)
    local clock = os.clock()
    r.base = r.base or r.timer:GetPlayRate()
    if r.coming and not truth.coming and clock - (r.calledAt or 0) > CALLED then
        if r.loops then r.timer:SetLooping(true) end
        r.coming, r.loops = nil, nil
    end
    -- The other player has just got off, and their copy turned around. This player is still on it.
    if mine.aboard and truth.way < 0 and not truth.coming and not r.coming and not r.stays then free(r) return end
    local length = r.timer:GetTimelineLength()
    local target = truth.at + truth.way * truth.speed * r.base * (clock - truth.heard)
    if truth.way == 0 then
        free(r)
        if mine.way ~= 0 then r.timer:Stop() end
        -- This player has just started it, and the other one, who only waits at its start, has not
        -- heard of that yet. It is put right to the start and remembered, so that keepGoing lets it leave.
        local starting = mine.way > 0 and mine.aboard and truth.at <= EDGE
        if starting then r.back = true end
        if math.abs(mine.at - truth.at) > (starting and 0 or CLOSE) then
            -- With the player on board, the last bit is travelled instead of jumped.
            if mine.aboard and math.abs(mine.at - truth.at) > JUMP / 2 then
                if truth.at > mine.at then r.timer:Play() else r.timer:Reverse() end
            else
                r.timer:SetPlaybackPosition(truth.at, false, true)
            end
        end
        return
    end
    if r.timer:IsLooping() then target = target % length else target = math.min(math.max(target, EDGE), length - EDGE) end
    local behind = target - mine.at
    if r.timer:IsLooping() then behind = (behind + length / 2) % length - length / 2 end
    if math.abs(behind) > JUMP and not mine.aboard then
        r.timer:SetPlaybackPosition(target, false, true)
        r.jumps = (r.jumps or 0) + 1
        net.log(string.format("ride put in step: %s, was %.1f s off", r.name, behind))
        behind = 0
    end
    if mine.way ~= truth.way then if truth.way > 0 then
        if mine.way < 0 then r.owed, r.turned = true, not anybodyOn(r, net.pawns()) end
        r.timer:Play() else r.timer:Reverse() end end
    if dilation(pc) < STOPPED then
        -- Speeding the ride up to make it move in a stopped game would shoot it to its end the
        -- moment the game goes on. It is put in place bit by bit instead.
        free(r)
        if not mine.aboard then r.timer:SetPlaybackPosition(target, false, true) end
        return
    end
    local push = math.abs(behind) < CLOSE and 0 or math.max(-CATCH_UP, math.min(CATCH_UP, behind * truth.way))
    local rate = r.base * math.max(truth.speed + push, 0) / dilation(pc)
    if not r.rate or math.abs(r.rate - rate) > 0.01 * r.base then
        r.rate = rate
        r.timer:SetPlayRate(rate)
    end
end

local function distance(r, pawn)
    local a, b = r.box:K2_GetComponentLocation(), pawn:K2_GetActorLocation()
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

-- host: whose copy is the right one?
local function choose(r, me, pawns, mine)
    local clock, reports = os.clock(), r.reports or {}
    local function onIt(id)
        if id == me then return mine.aboard end
        local s = reports[id]
        return s ~= nil and s.aboard and clock - s.heard < FRESH
    end
    local here, nearest, least = false, nil, nil
    local beside, rider = false, nil        -- the driver only waits next to it, and somebody else stands on it
    for _, pawn in ipairs(pawns) do
        local id = idOf(pawn)
        if onIt(id) then
            if standsOn(r, pawn) then rider = rider or id
            elseif id == r.driver then beside = pawn.CharacterMovement.MovementMode == 1 end
        end
        local d = distance(r, pawn)
        if id == r.driver then here, d = true, d * NEARER end
        if not least or d < least then nearest, least = id, d end
    end
    if beside and rider then return rider end
    if here and onIt(r.driver) then return r.driver end
    for _, pawn in ipairs(pawns) do if onIt(idOf(pawn)) then return idOf(pawn) end end
    return nearest
end

local function news(s) return s.way .. (s.coming and "c" or "") .. (s.aboard and "a" or "") end
local function due(r, s, driver)
    local text = news(s) .. driver
    if text == r.told and os.clock() - (r.toldAt or 0) < TELL_EVERY then return false end
    r.told, r.toldAt = text, os.clock()
    return true
end

local function hostTick(r, pc, me, pawns, mine)
    local clock = os.clock()
    local busy = active(mine)
    for id, s in pairs(r.reports or {}) do
        if clock - s.heard > FRESH then r.reports[id] = nil elseif active(s) then busy = true end
    end
    if busy then r.busyAt = clock end
    if clock - (r.busyAt or -KEEP_GOING) >= KEEP_GOING then r.driver = nil free(r) return end
    r.driver = choose(r, me, pawns, mine)
    local truth = r.driver ~= me and r.reports and r.reports[r.driver]
    if truth then follow(r, truth, pc, mine) else free(r) end
    -- Passed on as it is now, not as it was when it was heard.
    local s = truth and own(r, pc.Pawn) or mine
    if truth then s.coming = truth.coming or s.coming end
    if due(r, s, r.driver or me) then
        local text = write(r.name, r.driver or me, s, truth and truth.speed or dilation(pc))
        for _, other in ipairs(net.others()) do other:ClientMessage(text, FName("None"), 0) end
    end
end

local function joinedTick(r, pc, me, mine)
    local clock = os.clock()
    local truth = r.truth and clock - r.truth.heard < FRESH and r.truth or nil
    if truth and r.driver ~= me then follow(r, truth, pc, mine) else free(r) end
    if active(mine) then r.busyAt = clock end
    -- The host has to know about a ride that only moves here, and about who is on board.
    if clock - (r.busyAt or -KEEP_GOING) < KEEP_GOING and (not truth or r.driver == me or mine.aboard) and due(r, mine, me) then
        pc:ServerCamera(FName(write(r.name, me, mine, dilation(pc))))
    end
end

-- ------------------------------------------------------- used by recall.lua
function Sync.tick(role, pc, rides, usable)
    local clock = os.clock()
    if clock - lookedAt < LOOK_EVERY then return end
    lookedAt = clock
    local me, pawns = idOf(pc.Pawn), net.pawns()
    onGround(pc.Pawn)
    for _, r in pairs(rides) do
        if usable(r) then
            net.try("keeping a ride in step", function()
                local mine = own(r, pc.Pawn)
                r.aboard = mine.aboard
                watchBack(r, mine)
                mine.way = keepGoing(r, pc.Pawn) or mine.way
                turnEmpty(r, me, mine, pawns)
                if #pawns < 2 then free(r) return end
                if role == "host" then hostTick(r, pc, me, pawns, mine) else joinedTick(r, pc, me, mine) end
            end)
        end
    end
end

-- Between two looks: the ride this player is on must not even start to go back.
Sync.keepGoing = keepGoing

function Sync.start(api, find)
    net = api
    net.try("rides of joined players", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
            net.try("ride of a joined player", function()
                local name, _, s = read(mode:get():ToString())
                local r = name and net.state() == "host" and find(name)
                local pc = r and self:get()
                if not r or not valid(pc.PlayerState) then return end
                r.reports = r.reports or {}
                r.reports[pc.PlayerState.PlayerId] = s
            end)
        end)
    end)
    net.try("rides of the host", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("ride from the host", function()
                local name, driver, s = read(message:get():ToString())
                local r = name and net.state() == "join" and find(name)
                if r then r.driver, r.truth = driver, s end
            end)
        end)
    end)
end

return Sync
