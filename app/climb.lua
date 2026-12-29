-- ============================================================================
--  Saved climbs and practice.
--
--  A climb has a number, chosen by its host. Every PC keeps its own player's last safe
--  place in each climb, so a climb can be continued later, and somebody who lost the
--  connection returns to where they were. A fall is never undone: whoever leaves while
--  falling returns in the air, still falling.
--
--  Only ground that stays put counts as a safe place. Rides are elsewhere the next time.
--
--  Practice starts everybody at a milestone the host has reached, at the place where the
--  host first stood there. It is never saved, and neither is the test map (course.lua).
--
--    climbs.txt     number | hosted here | x y z | direction | falling speed | milestone | last played
--                   | biggest fall | metres fallen | falls | seconds in the lead
--    practice.txt   milestone | x y z | direction
-- ============================================================================
local Climb = {}
local Ui = require("ui")
local Stats = require("stats")

local PREFIX   = "OUML_"
local KEY      = "R"
local TICK_MS  = 16
local LOOK_EVERY, SAVE_EVERY = 0.25, 1      -- seconds
local FELL     = 1000       -- this far below the last safe place counts as falling
local LONG_ENOUGH = 60      -- seconds after which a climb without progress is kept too
local HIGH_ENOUGH = 2000
local KEEP     = 20         -- climbs remembered
local ASK_EVERY, ASK_TIMES = 1, 20
local SETTLE   = 2          -- seconds before a player is moved: the host must trust their position first
local CLOSE_ENOUGH, TRIES = 500, 3
local NEAR_MILESTONE = 4000
local BELOW_START = 500     -- practice: this far down, going back is offered
local START_Z  = -2838
local WALKING, FALLING = 1, 3
local STATIC, MOVABLE  = 0, 2
local UNSAVED  = { practice = true, test = true }

local net
local climbs = {}           -- number -> { id, hosted, x, y, z, yaw, vz, milestone, played }
local places = {}           -- milestone name -> { x, y, z, yaw }
local wanted = nil          -- what the menu asked for
local run = nil             -- the climb going on now
local keyWasDown = true

local function valid(o) return net.valid(o) end
local function addr(o) return o:GetAddress() end

-- ------------------------------------------------------------------- on disk
-- The old file is only removed once the new one is complete, so a crash can't lose it.
local function readLines(name)
    local f = io.open(net.root .. name, "r") or io.open(net.root .. name .. ".new", "r")
    local lines = {}
    if f then
        for line in f:lines() do lines[#lines + 1] = line end
        f:close()
    end
    return lines
end
local function writeLines(name, lines)
    local path = net.root .. name
    local f, err = io.open(path .. ".new", "w")
    if not f then error(name .. " could not be saved: " .. tostring(err)) end
    f:write(table.concat(lines, "\n"), "\n")
    f:close()
    os.remove(path)
    local ok, why = os.rename(path .. ".new", path)
    if not ok then error(name .. " could not be saved: " .. tostring(why)) end
end

local NUMBER = "(%-?[%d%.]+)"
local function load()
    for _, line in ipairs(readLines("climbs.txt")) do
        local id, hosted, x, y, z, yaw, vz, milestone, played, rest = line:match("^(%d+) (%d) " .. (NUMBER .. " "):rep(5) .. "(%d+) (%d+)(.*)$")
        if id then
            climbs[id] = {
                id = id, hosted = hosted == "1", x = tonumber(x), y = tonumber(y), z = tonumber(z), yaw = tonumber(yaw),
                vz = tonumber(vz), milestone = tonumber(milestone), played = tonumber(played),
            }
            local a, b, c, d = rest:match("^ (%d+) (%d+) (%d+) (%d+)$")
            if a then climbs[id].stats = { biggest = tonumber(a), total = tonumber(b), falls = tonumber(c), lead = tonumber(d) } end
        elseif line:match("%S") then net.log("saved climbs: can't read this line: " .. line) end
    end
    for _, line in ipairs(readLines("practice.txt")) do
        local name, x, y, z, yaw = line:match("^(.-) | " .. NUMBER .. " " .. NUMBER .. " " .. NUMBER .. " " .. NUMBER .. "$")
        if name then places[name] = { x = tonumber(x), y = tonumber(y), z = tonumber(z), yaw = tonumber(yaw) }
        elseif line:match("%S") then net.log("practice places: can't read this line: " .. line) end
    end
end
local function saveClimbs()
    local list, lines = {}, {}
    for _, c in pairs(climbs) do list[#list + 1] = c end
    table.sort(list, function(a, b) return a.played > b.played end)
    for i = KEEP + 1, #list do climbs[list[i].id] = nil end
    for i = 1, math.min(#list, KEEP) do
        local c = list[i]
        lines[i] = string.format("%s %d %.1f %.1f %.1f %.1f %.0f %d %d", c.id, c.hosted and 1 or 0, c.x, c.y, c.z, c.yaw, c.vz, c.milestone, c.played)
        if c.stats then lines[i] = lines[i] .. string.format(" %.0f %.0f %d %.0f", c.stats.biggest, c.stats.total, c.stats.falls, c.stats.lead) end
    end
    writeLines("climbs.txt", lines)
end
local function savePlaces()
    local lines = {}
    for name, p in pairs(places) do lines[#lines + 1] = string.format("%s | %.1f %.1f %.1f %.1f", name, p.x, p.y, p.z, p.yaw) end
    table.sort(lines)
    writeLines("practice.txt", lines)
end

-- ------------------------------------------------------------------ the menu
local function latest()
    local best
    for _, c in pairs(climbs) do if c.hosted and (not best or c.played > best.played) then best = c end end
    return best
end

-- Height of the climb that can be continued, or nil.
function Climb.saved()
    local c = latest()
    return c and math.max(0, math.floor((c.z - START_Z) / 100 + 0.5))
end

-- Names of the milestones that can be practised, from lowest to highest.
function Climb.places()
    local list = {}
    for _, m in ipairs(net.milestones()) do if places[m.name] then list[#list + 1] = m.name end end
    return list
end

-- "new", "continue", "race", "test" or "practice <milestone>"; nil when joining, because then the host decides.
function Climb.choose(what)
    wanted, run = what, nil
    net.course.forget()         -- the last game may have been on another map
end

-- ------------------------------------------------------------ moving a player
-- A joined player's PC may merge two movement steps into one, which starts by going back to
-- where the first step began. That undoes a move by the mod, so merging is switched off just
-- before one. Steps that already wait for merging need a moment to pass first.
local QUIET, CHECK_AFTER, DONE_AFTER = 0.1, 0.3, 1      -- seconds
local placed = nil          -- the newest move by the mod: { to, at, waiting, tries, checked }
local function mergeSteps(pc, on)
    StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):ExecuteConsoleCommand(pc:GetWorld(), "p.NetEnableMoveCombining " .. (on and 1 or 0), pc)
end
local function place(pc, pawn, to)
    Stats.moved()
    pawn.CharacterMovement:StopMovementImmediately()
    pawn:K2_SetActorLocation({ X = to.x, Y = to.y, Z = to.z + 2 }, false, {}, true)
    pawn:K2_SetActorRotation({ Pitch = 0, Yaw = to.yaw, Roll = 0 }, false)
    pc:SetControlRotation({ Pitch = 0, Yaw = to.yaw, Roll = 0 })
    if (to.vz or 0) < 0 then
        pawn.CharacterMovement:SetMovementMode(FALLING, 0)
        pawn.CharacterMovement.Velocity = { X = 0, Y = 0, Z = to.vz }
    end
end

local function put(pc, pawn, to)
    if net.state() ~= "join" then place(pc, pawn, to) return end
    if not placed then mergeSteps(pc, false) end
    placed = { to = to, at = os.clock(), waiting = true, tries = 0 }
end
local function checkPlaced(pc, pawn)
    local p, passed = placed, os.clock() - placed.at
    if p.waiting then
        if passed < QUIET then return end
        p.waiting, p.at, p.tries = nil, os.clock(), p.tries + 1
        place(pc, pawn, p.to)
    elseif passed > CHECK_AFTER and not p.checked then
        p.checked = true
        local l = pawn:K2_GetActorLocation()
        local off = math.sqrt((l.X - p.to.x) ^ 2 + (l.Y - p.to.y) ^ 2 + (l.Z - p.to.z) ^ 2)
        if off > CLOSE_ENOUGH and (p.to.vz or 0) >= 0 then
            local again = p.tries < TRIES
            net.log(string.format("%s: moving you did not work, %.0f m away", again and "trying again" or "PROBLEM", off / 100))
            if again then p.waiting, p.checked = true, nil end
        end
    elseif passed > DONE_AFTER then
        placed = nil
        mergeSteps(pc, true)
    end
end
-- For races.
function Climb.move(to)
    local pc = net.controller()
    if not pc or not valid(pc.Pawn) then return end
    put(pc, pc.Pawn, to)
    if run then run.safe = { x = to.x, y = to.y, z = to.z, yaw = to.yaw, vz = 0 } run.save = run.safe end
end
function Climb.mode() return run and run.ready and run.mode or nil end
function Climb.bottom() return run.bottom end
function Climb.newId() return string.format("%d%03d", os.time(), math.random(0, 999)) end
-- A new race counts as a new climb, so that somebody who returns comes back into this one.
function Climb.renew(id) if run then run.id, run.milestone, run.newMilestone, run.began = id, 0, nil, os.clock() end end

local function movePlayer(pc, pawn)
    local r, clock = run, os.clock()
    if clock - r.began < SETTLE then return end
    if r.movedAt then
        if clock - r.movedAt < 0.5 then return end
        local l = pawn:K2_GetActorLocation()
        local off = math.sqrt((l.X - r.to.x) ^ 2 + (l.Y - r.to.y) ^ 2 + (l.Z - r.to.z) ^ 2)
        if off < CLOSE_ENOUGH or (r.to.vz or 0) < 0 then
            net.log("you are back at your place")
            r.safe, r.to, r.ready = r.to, nil, true
            return
        end
        if r.tries >= TRIES then
            net.log(string.format("PROBLEM: you could not be put back, %.0f m away. This session is not saved", off / 100))
            r.to = nil          -- never ready, so the saved place stays as it was
            return
        end
    end
    r.movedAt, r.tries = clock, (r.tries or 0) + 1
    put(pc, pawn, r.to)
end

-- ----------------------------------------------------------- host and joiners
local function startHosting(pc, pawn)
    local mode, name = (wanted or "new"):match("^(%a+)%s*(.-)$")
    wanted = nil
    local r = { mode = mode, began = os.clock() }
    if mode == "continue" and latest() then
        local c = latest()
        r.id, r.to = c.id, c
        Stats.load(c.stats)
        if c.milestone > 0 then net.giveMilestone(pawn.PlayerState, c.milestone) end
        net.log("continuing the climb at " .. Climb.saved() .. " m")
    elseif mode == "practice" and places[name] then
        r.id, r.to, r.start = "0", places[name], places[name]
        net.log("practice from " .. name)
    elseif mode == "test" and net.course.build() then
        r.id, r.to, r.start = "0", net.course.start(), net.course.start()
        net.log("test map")
    else
        r.mode, r.id, r.ready = mode == "race" and "race" or "new", Climb.newId(), true
        net.log(r.mode == "race" and "race" or "new climb")
    end
    return r
end

local function answer(pc)
    if not run or not run.mode or not valid(pc.Pawn) or not valid(pc.PlayerState) then return end
    local s = run.start or { x = 0, y = 0, z = 0, yaw = 0 }
    pc:ClientMessage(string.format("%s%s %s %.1f %.1f %.1f %.1f", PREFIX, run.mode, run.id, s.x, s.y, s.z, s.yaw), FName("None"), 0)
end

local function hostSays(text)
    local mode, id, x, y, z, yaw = text:match("^(%a+) (%d+) " .. NUMBER .. " " .. NUMBER .. " " .. NUMBER .. " " .. NUMBER .. "$")
    if not mode or not run or run.mode then return end
    run.mode, run.id, run.began = mode, id, os.clock()
    if mode == "practice" then
        run.start = { x = tonumber(x), y = tonumber(y), z = tonumber(z), yaw = tonumber(yaw) }
        run.to = run.start
        net.log("the host started practice")
    elseif mode == "test" then
        if not net.course.build() then net.log("PROBLEM: the test map could not be built here") end
        run.start = { x = tonumber(x), y = tonumber(y), z = tonumber(z), yaw = tonumber(yaw), vz = 0 }
        run.to = run.start
        net.log("the host started the test map")
    elseif climbs[id] then
        run.to = climbs[id]
        Stats.load(climbs[id].stats)
        net.log("returning to your place in this climb")
        local pc = net.controller()
        if pc and climbs[id].milestone > 0 then pc:ServerCamera(FName(PREFIX .. "milestone " .. climbs[id].milestone)) end
    else
        run.ready = true
        net.log("first time in this climb")
    end
end

local function listen()
    net.try("climb questions from joined players", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
            net.try("climb question from a joined player", function()
                local text = mode:get():ToString():match("^" .. PREFIX .. "(.+)$")
                if not text or net.state() ~= "host" then return end
                local pc = self:get()
                local milestone = tonumber(text:match("^milestone (%d+)$"))
                if milestone and valid(pc.PlayerState) then net.giveMilestone(pc.PlayerState, milestone)
                elseif text == "hello" then answer(pc) end
            end)
        end)
    end)
    net.try("climb answers from the host", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("climb answer from the host", function()
                local text = message:get():ToString():match("^" .. PREFIX .. "(.+)$")
                if text and net.state() == "join" then hostSays(text) end
            end)
        end)
    end)
end

-- ------------------------------------------------------- remembering the place
local function standsOnSolidGround(pawn)
    local base = pawn.BasedMovement.MovementBase
    if not valid(base) then return false end
    if base.Mobility ~= MOVABLE then return true end
    -- A few plain pieces of the map are marked as movable, but never move.
    local owner = base:GetOwner()
    return valid(owner) and owner:GetClass():GetFName():ToString() == "StaticMeshActor" and not base:IsSimulatingPhysics(FName("None"))
end

local function noteMilestone(l, yaw)
    if run.mode == "test" then return end     -- its milestones can't be practised yet
    local n = net.ownMilestone()
    if n > (run.milestone or 0) then run.newMilestone = n end
    run.milestone = n
    local m = run.newMilestone and net.milestones()[run.newMilestone]
    if not m or not l then return end
    if (l.X - m.x) ^ 2 + (l.Y - m.y) ^ 2 > NEAR_MILESTONE ^ 2 or math.abs(l.Z - m.z) > FELL then return end
    run.newMilestone = nil
    if places[m.name] or n == #net.milestones() then return end        -- the ending can't be practised
    places[m.name] = { x = l.X, y = l.Y, z = l.Z, yaw = yaw }
    savePlaces()
    net.log("can now be practised: " .. m.name)
end

local function look(pawn, clock)
    local l, mode = pawn:K2_GetActorLocation(), pawn.CharacterMovement.MovementMode
    local safe = run.safe
    if mode == WALKING and standsOnSolidGround(pawn) then
        local yaw = pawn:K2_GetActorRotation().Yaw
        run.safe = { x = l.X, y = l.Y, z = l.Z, yaw = yaw, vz = 0 }
        run.save = run.safe
        noteMilestone(l, yaw)
    else
        noteMilestone(nil)
        if l.Z < START_Z - FELL then run.save = run.bottom       -- off the map, where a fall never ends
        elseif mode == FALLING and safe and l.Z < safe.z - FELL then
            run.save = { x = l.X, y = l.Y, z = l.Z, yaw = safe.yaw, vz = math.min(pawn:GetVelocity().Z, -1) }
        end
    end
    local s = run.save
    if net.ownMilestone() == #net.milestones() then return end       -- the climb is over
    if UNSAVED[run.mode] or not s or clock - (run.savedAt or 0) < SAVE_EVERY then return end
    local c = climbs[run.id]
    if c then run.milestone = math.max(run.milestone, c.milestone) end
    if not c and run.milestone == 0 and s.z - START_Z < HIGH_ENOUGH and clock - run.began < LONG_ENOUGH then return end
    if c and c.vz == s.vz and c.milestone == run.milestone and (c.x - s.x) ^ 2 + (c.y - s.y) ^ 2 + (c.z - s.z) ^ 2 < 50 ^ 2 then return end
    run.savedAt = clock
    climbs[run.id] = {
        id = run.id, hosted = net.state() == "host" and run.mode ~= "race", x = s.x, y = s.y, z = s.z, yaw = s.yaw, vz = s.vz,
        milestone = run.milestone, played = os.time(),
    }
    local s2 = Stats.mine()
    climbs[run.id].stats = { biggest = s2.biggest, total = s2.total, falls = s2.falls, lead = s2.lead }
    if not c then net.log("this climb is being saved") end
    saveClimbs()
end

-- ------------------------------------------------------------------ practice
local function offerReturn(pc, pawn)
    local down = pc:IsInputKeyDown({ KeyName = FName(KEY) })
    local pressed = down and not keyWasDown
    keyWasDown = down
    local s = run.ready and run.start
    if not s then return end
    if run.mode == "test" then          -- it has real ground, but the land ends far outside
        if not placed and net.course.fellOff(pawn) then put(pc, pawn, s) end
        return
    end
    local mode = pawn.CharacterMovement.MovementMode
    local offer = not net.stopped() and pawn:K2_GetActorLocation().Z < s.z - BELOW_START and (mode == WALKING or mode == FALLING)
    Ui.prompt(pc, "practice", offer and "Back to the milestone" or nil, KEY)
    if offer and pressed then put(pc, pawn, s) end
end

-- ---------------------------------------------------------------------- loop
local function tick()
    local role, connected = net.state()
    local pc = connected and net.controller()
    -- While a level loads, there can be a plain stand-in without the character's properties.
    if not pc or not valid(pc.Pawn) or type(pc.Pawn.DesiredGait) ~= "number" or not valid(pc.Pawn.PlayerState) then
        if not connected then run = nil net.course.forget() end
        return
    end
    local pawn, clock = pc.Pawn, os.clock()
    if not run then
        local l = pawn:K2_GetActorLocation()
        run = role == "host" and startHosting(pc, pawn) or { began = clock, asked = 0, askedAt = 0 }
        run.bottom = run.mode == "test" and run.start or { x = l.X, y = l.Y, z = l.Z, yaw = pawn:K2_GetActorRotation().Yaw, vz = 0 }
    end
    if placed then net.try("checking a move", function() checkPlaced(pc, pawn) end) end
    if not run.mode then
        -- A host with a version before 17 never answers. Then nothing is saved.
        if run.asked < ASK_TIMES and clock - run.askedAt > ASK_EVERY then
            run.asked, run.askedAt = run.asked + 1, clock
            pc:ServerCamera(FName(PREFIX .. "hello"))
            if run.asked == ASK_TIMES then net.log("the host does not save climbs") end
        end
        return
    end
    if run.to then net.try("putting you back", function() movePlayer(pc, pawn) end) return end
    if not run.ready then return end
    offerReturn(pc, pawn)
    if placed and placed.waiting or clock - (run.lookedAt or 0) < LOOK_EVERY then return end
    run.lookedAt = clock
    net.try("saving the climb", function() look(pawn, clock) end)
end

function Climb.start(api)
    net = api
    math.randomseed(os.time())
    net.try("saved climbs", load)
    listen()
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("climb", tick) end)
end

return Climb
