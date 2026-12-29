-- ============================================================================
--  Makes other players' characters move the way they really do.
--
--  The game animates a character from its player's camera and key presses. Those
--  are missing for characters controlled on another PC, which caused:
--   * spinning: the character is thought to look north, so when it stands still
--     facing another way, it keeps playing "turn around"
--   * a stopping pose mixed into running, because no key seems to be pressed
--   * feet that keep turning on the spot, because the engine does not note when it
--     last turned a character that belongs to another PC
--   * a slow walk instead of sprinting on the host's PC: sprinting lowers the character's
--     acceleration, which the host took for a key that is hardly pressed
--   * no vaulting, climbing or rolling animation at all, and a falling pose that stays
--     after a vault, because the engine misses that the character stands again
--  Direction and key presses are worked out from the movement that does arrive.
--  A joined player's facing direction, and everybody's sprinting and special moves, are announced
--  by the player's own PC. The host passes the moves on.
-- ============================================================================
local Motion = {}

local PREFIX   = "OUMA_"
local FACING   = "OUMY_"
local FACING_STEP, FACING_EVERY = 2, 0.05   -- degrees, seconds
local TURN     = "TurnIP"   -- part of the names of the animations for turning on the spot
local MOVING   = 10         -- cm/s
local EASE_OFF = 0.85       -- slower than this share of the recent speed = keys released
local RUN      = 1          -- the game's Gait (0 walk, 1 run, 2 sprint); every character starts with this
local CLIMB_START = 0.5     -- seconds in which the vaulting movement must follow its announcement
local CLIMB_LONGEST = 5     -- seconds
local MEMORY   = 0.25       -- seconds of speed remembered
local GROUND, AIR, CLIMB = 1, 2, 3          -- the game's MovementState
local WALKING, FALLING   = 1, 3             -- the engine's MovementMode (0 = none, while vaulting)

local net
local views = {}            -- pawn address -> what its player is thought to be doing
local views2 = {}           -- the same, by the address of its movement component
local montages, turns = {}, {}   -- name -> animation
local ready = false              -- animations have been looked up
local facing = {}           -- host: joined player's pawn address -> true direction
local sentFacing, sentAt = nil, 0
local climbing = {}         -- pawn address -> when its last vault was announced
local sentGait = RUN
local playing, playingAt = nil, 0   -- special move this PC's own character is doing, and how far it is

local function valid(o) return net.valid(o) end
local function addr(o) return o:GetAddress() end

-- -------------------------------------------------- direction and key presses
local function turned(from, to) return (to - from + 180) % 360 - 180 end

-- Everybody's characters, from the engine's own player list (searching all objects is slow).
local function pawns(pc)
    local list, world = {}, pc:GetWorld()
    if not valid(world) or not valid(world.GameState) then return list end
    local all = world.GameState.PlayerArray
    for i = 1, #all do
        local state = all[i]
        local pawn = valid(state) and state.PawnPrivate
        if pawn and valid(pawn) then list[#list + 1] = pawn end
    end
    return list
end

function Motion.everybody()
    local pc = net.controller()
    return pc and pawns(pc) or {}
end

-- keeps the pose in step with the way of moving that arrived
local function catchUp(pawn, move)
    local arrived = pawn.ReplicatedMovementMode
    if move.MovementMode == 0 and (arrived == WALKING or arrived == FALLING) then move:SetMovementMode(arrived, 0) end
    local since = os.clock() - (climbing[addr(pawn)] or 0)
    if move.MovementMode ~= 0 and pawn.MovementState == CLIMB and since > CLIMB_START then
        pawn.MovementState = move.MovementMode == WALKING and GROUND or AIR
    elseif move.MovementMode == 0 and pawn.MovementState ~= CLIMB and since < CLIMB_LONGEST then
        pawn.MovementState = CLIMB
    end
end

local function watchCopies(role, pc)
    local seen, seen2, me = {}, {}, pc.Pawn
    for _, pawn in ipairs(pawns(pc)) do
        if addr(pawn) ~= addr(me) and addr(pawn:GetClass()) == addr(me:GetClass()) then
            local key, clock, move = addr(pawn), os.clock(), pawn.CharacterMovement
            local v = views[key] or { peak = 0, peakAt = clock }
            local velocity = pawn:GetVelocity()
            local speed = math.sqrt(velocity.X ^ 2 + velocity.Y ^ 2)
            local yaw = pawn:K2_GetActorRotation().Yaw
            v.before = v.now or yaw
            v.yaw, v.x = nil, nil
            catchUp(pawn, move)

            -- Each PC works out turning by itself, with different results. The player's own PC is right.
            local truth
            if role == "host" then truth = facing[key] else truth = pawn.ReplicatedMovement.Rotation.Yaw end
            if truth and (role == "join" or speed < MOVING) then
                local rest = turned(yaw, truth)
                if math.abs(rest) > 0.5 then
                    yaw = yaw + rest * 0.3
                    pawn:K2_SetActorRotation({ Pitch = 0, Yaw = yaw, Roll = 0 }, false)
                end
                v.pitch, v.yaw = pawn:GetBaseAimRotation().Pitch, yaw
            end

            -- The host's engine knows a joined player's keys. A joined PC has to work them out.
            if role == "join" then
                if speed >= v.peak or clock - v.peakAt > MEMORY then v.peak, v.peakAt = speed, clock end
                v.x, v.y = 0, 0
                if speed > MOVING and speed >= v.peak * EASE_OFF then
                    local push = move.MaxAcceleration / speed
                    v.x, v.y = velocity.X * push, velocity.Y * push
                end
            end
            v.now = yaw
            seen[key], seen2[addr(move)] = v, v
        end
    end
    views, views2 = seen, seen2
end

-- The game asks these questions about every character, every frame.
local function answerForCopies()
    net.try("looking direction", function()
        RegisterHook("/Script/Engine.Pawn:GetControlRotation", function() end, function(self, result)
            if next(views) == nil then return end
            local v = views[addr(self:get())]
            if v and v.yaw then local r = result:get() r.Pitch, r.Yaw, r.Roll = v.pitch, v.yaw, 0 end
        end)
    end)
    net.try("key presses", function()
        RegisterHook("/Script/Engine.CharacterMovementComponent:GetCurrentAcceleration", function() end, function(self, result)
            if next(views2) == nil then return end
            local v = views2[addr(self:get())]
            if not v then return end
            local r = result:get()
            if v.x then
                r.X, r.Y, r.Z = v.x, v.y, 0
            else
                local push = math.sqrt(r.X ^ 2 + r.Y ^ 2)
                if push > 1 then
                    local full = self:get().MaxAcceleration / push
                    r.X, r.Y = r.X * full, r.Y * full
                end
            end
        end)
    end)
    net.try("last turn", function()
        RegisterHook("/Script/Engine.CharacterMovementComponent:GetLastUpdateRotation", function() end, function(self, result)
            if next(views2) == nil then return end
            local v = views2[addr(self:get())]
            if v then local r = result:get() r.Pitch, r.Yaw, r.Roll = 0, v.before, 0 end
        end)
    end)
end

-- -------------------------------------------------------------- special moves
-- Looked up once per level, because searching takes a moment.
local function lookUpAnimations()
    montages, turns = {}, {}
    for _, m in ipairs(FindAllOf("AnimMontage") or {}) do
        if valid(m) then montages[m:GetFName():ToString()] = m end
    end
    for _, a in ipairs(FindAllOf("AnimSequence") or {}) do
        if valid(a) then
            local name = a:GetFName():ToString()
            if name:find(TURN, 1, true) then turns[name] = a end
        end
    end
    ready = true
end

local function show(pawn, name, position, rate)
    local gait = name:match("^Gait(%d)$")
    if gait then pawn.DesiredGait = tonumber(gait) return end
    local anim = pawn.Mesh:GetAnimInstance()
    if not valid(anim) then return end
    if valid(montages[name]) then
        anim:Montage_Play(montages[name], rate, 0, position, false)
        if name:find("Mantle", 1, true) then
            pawn.MovementState, climbing[addr(pawn)] = CLIMB, os.clock()
        end
    elseif valid(turns[name]) then
        local slot = name:find("CLF", 1, true) and "(CLF) Turn/Rotate" or "(N) Turn/Rotate"
        anim:PlaySlotAnimationAsDynamicMontage(turns[name], FName(slot), 0.2, 0.2, rate, 1, 0, position)
    else
        net.log("special move not known here: " .. name)
    end
end

local function pawnOf(id)
    local pc = net.controller()
    for _, pawn in ipairs(pc and pawns(pc) or {}) do
        if pawn.PlayerState.PlayerId == id then return pawn end
    end
end

-- host: tells every joined player except the one it came from
local function passOn(id, text, exceptPawn)
    for _, pc in ipairs(net.others()) do
        if not (exceptPawn and valid(pc.Pawn) and addr(pc.Pawn) == addr(exceptPawn)) then
            pc:ClientMessage(PREFIX .. id .. ":" .. text, FName("None"), 0)
        end
    end
end

local function read(text)
    local name, position, rate = text:match("^(.+)_(%d+)_(%d+)$")
    if name then return name, tonumber(position) / 100, tonumber(rate) / 100 end
end

local function listen()
    net.try("moves from joined players", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
            net.try("special move from a joined player", function()
                local text = mode:get():ToString():match("^" .. PREFIX .. "(.+)$")
                if not text or net.state() ~= "host" then return end
                local pawn = self:get().Pawn
                local name, position, rate = read(text)
                if not name or not valid(pawn) or not valid(pawn.PlayerState) then return end
                show(pawn, name, position, rate)
                passOn(pawn.PlayerState.PlayerId, text, pawn)
            end)
        end)
    end)
    net.try("facing directions", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
            net.try("facing direction of a joined player", function()
                local yaw = mode:get():ToString():match("^" .. FACING .. "(%d+)$")
                local pawn = yaw and self:get().Pawn
                if yaw and valid(pawn) then facing[addr(pawn)] = tonumber(yaw) end
            end)
        end)
    end)
    net.try("moves from the host", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("special move from the host", function()
                local id, text = message:get():ToString():match("^" .. PREFIX .. "(%d+):(.+)$")
                if not id or net.state() ~= "join" then return end
                local pawn = pawnOf(tonumber(id))
                local name, position, rate = read(text)
                if pawn and name then show(pawn, name, position, rate) end
            end)
        end)
    end)
end

local function announce(role, pc, name, position, rate)
    local text = string.format("%s_%d_%d", name, math.floor(position * 20 + 0.5) * 5, math.floor(rate * 100 + 0.5))
    if role == "join" then pc:ServerCamera(FName(PREFIX .. text))
    else passOn(pc.Pawn.PlayerState.PlayerId, text) end
end

local function announceGait(role, pc)
    local gait = pc.Pawn.DesiredGait
    if gait ~= sentGait then
        announce(role, pc, "Gait" .. gait, 0, 1)
        sentGait = gait
    end
end

local function announceOwn(role, pc)
    local anim = pc.Pawn.Mesh:GetAnimInstance()
    if not valid(anim) then return end
    local montage = anim:GetCurrentActiveMontage()
    local id = valid(montage) and montage:GetFName():ToString() or nil
    local at = id and anim:Montage_GetPosition(montage) or 0
    if id and (id ~= playing or at < playingAt - 0.1) then     -- a new one, or the same one again
        local name = id
        if id:find("^AnimMontage_%d") then
            -- Made on the spot by the game. Of these only turning is announced: stopping and
            -- shifting the feet follow from the movement, and each PC does them well by itself.
            name = montage.SlotAnimTracks[1].AnimTrack.AnimSegments[1].AnimReference:GetFName():ToString()
            if not name:find(TURN, 1, true) then name = nil end
        end
        if name then announce(role, pc, name, at, anim:Montage_GetPlayRate(montage)) end
    end
    playing, playingAt = id, at
end

local function announceFacing(pc)
    local clock = os.clock()
    if clock - sentAt < FACING_EVERY then return end
    local yaw = math.floor(pc.Pawn:K2_GetActorRotation().Yaw / FACING_STEP + 0.5) * FACING_STEP % 360
    if yaw == sentFacing then return end
    sentFacing, sentAt = yaw, clock
    pc:ServerCamera(FName(FACING .. math.floor(yaw)))
end

-- ---------------------------------------------------------------------- loop
function Motion.start(api)
    net = api
    answerForCopies()
    listen()
    LoopInGameThreadWithDelay(8, function() net.try("motion", function()
        local role, connected = net.state()
        local pc = connected and net.controller()
        -- While a level loads, there can be a plain stand-in without the character's properties.
        if not pc or not valid(pc.Pawn) or type(pc.Pawn.DesiredGait) ~= "number" then
            views, views2, facing, climbing = {}, {}, {}, {}
            playing, sentFacing, sentGait, ready = nil, nil, RUN, false
            return
        end
        if not ready then net.try("animation list", lookUpAnimations) ready = true end
        net.try("copies", function() watchCopies(role, pc) end)
        if role == "join" then net.try("own direction", function() announceFacing(pc) end) end
        net.try("own sprinting", function() announceGait(role, pc) end)
        net.try("own special move", function() announceOwn(role, pc) end)
    end) end)
end

return Motion
