-- ============================================================================
--  Race mode.
--
--  Everybody waits at the bottom until the host starts. All are put on the same spot and
--  held there while the countdown runs. The host measures how long each player has really
--  played, so pauses don't count. The last milestone is the finish.
--
--  On the test map a race can be started too, but nobody has to.
-- ============================================================================
local Race = {}
local Ui = require("ui")
local Link = require("link")
local Records = require("records")
local Stats = require("stats")
local Trophies = require("trophies")
local Pass = require("pass")
local Effects = require("effects")

local KEY       = "G"
local COUNTDOWN = 5             -- seconds
local SHOW_GO   = 1.2
local TELL_LATE = 4             -- seconds after which a returning player hears about the race
local PLAYING   = 0

local net
local phase = nil               -- nil, "count", "run"
local countFrom = 0
local clock = 0                 -- this player's own race time
local done = false              -- this player has finished
local goUntil = 0
local times = {}                -- player id -> { seconds, done }
local first = {}                -- host: milestone -> best time there
local finished = 0              -- host

local function raceMode() local m = net.mode() return m == "race" or m == "test" end
local function hold(pc, on)
    if not net.valid(pc.Pawn) then return end
    if on then pc.Pawn:DisableInput(pc) else pc.Pawn:EnableInput(pc) end
end

-- ------------------------------------------------------------ on every PC
local function beginCountdown(x, y, z, yaw, id)
    local pc = net.controller()
    if not pc then return end
    phase, countFrom, clock, done, times = "count", os.clock(), 0, false, {}
    Stats.clear()
    Effects.endShow()
    net.renewClimb(id)
    net.move({ x = x, y = y, z = z, yaw = yaw })
    hold(pc, true)
    net.log("race countdown")
end

local function nameOf(list, id) for _, p in ipairs(list) do if p.id == id then return p.name end end return "?" end
local players = {}              -- newest list, for names

local function showSplit(id, n, seconds, gap, place)
    local m = net.milestones()[n]
    local text = nameOf(players, id) .. "     " .. Stats.time(seconds) .. (gap >= 1 and "     +" .. Stats.time(gap) or "")
    times[id] = { seconds = seconds, done = place > 0 }
    if place > 0 then
        Ui.announce("Finished " .. ({ "1st", "2nd", "3rd", "4th" })[math.min(place, 4)], text)
    else
        Ui.announce(m.name .. " reached", text)
    end
    for _, p in ipairs(players) do
        if p.mine and p.id == id then
            clock = seconds
            if place > 0 then done = true Stats.showResults() end
        end
    end
end

-- --------------------------------------------------------------------- host
local function startRace()
    local s = net.bottom()
    local id = net.newId()
    net.clearMilestones()
    first, finished = {}, 0
    Trophies.restore()
    net.try("new tries for the dragon", Pass.renew)
    for _, r in ipairs(Records.all()) do r.race = nil end
    Link.toAll("race", string.format("count %.1f %.1f %.1f %.1f %s", s.x, s.y, s.z, s.yaw, id))
    beginCountdown(s.x, s.y, s.z, s.yaw, id)
end

local function keepTime(dt)
    local longest = 0
    for _, r in ipairs(Records.all()) do if r.race then longest = math.max(longest, r.race.seconds) end end
    for _, r in ipairs(Records.all()) do
        -- Whoever arrives late, or returns, has the time of the player who has played longest.
        if r.here and not r.race then r.race = { seconds = longest } end
        if r.here and not r.race.done then
            if r.wasAway then r.race.seconds, r.wasAway, r.told = math.max(r.race.seconds, longest), nil, nil end
            if r.p.stop == PLAYING then r.race.seconds = r.race.seconds + dt end
            if not r.told and os.clock() - r.since > TELL_LATE then
                r.told = true
                if not r.p.mine and r.since > countFrom then Link.to(r.p.pawn.Controller, "race", string.format("running %.0f", r.race.seconds)) end
            end
        elseif not r.here then r.wasAway = true end
    end
end

local function reached(r, n)
    if not raceMode() or phase ~= "run" or not r.race or r.race.done then return end
    local t = r.race.seconds
    first[n] = first[n] or t
    local place = 0
    if n == #net.milestones() then
        finished = finished + 1
        place, r.race.done = finished, true
        net.log(string.format("race: finished as number %d after %.1f s", place, t))
    end
    Link.toAll("race", string.format("split %d %d %.2f %.2f %d", r.p.id, n, t, math.max(t - first[n], 0), place))
    showSplit(r.p.id, n, t, math.max(t - first[n], 0), place)
end

-- ---------------------------------------------------------------------- loop
function Race.tick(role, pc, list, me, dt)
    players = list
    local racing = raceMode()
    Ui.quiet = net.mode() == "race" or racing and phase ~= nil       -- the race announces milestones itself, with times
    if not racing then return end
    local now = os.clock()
    if phase == "count" then
        local left = COUNTDOWN - (now - countFrom)
        if left <= 0 then
            phase, goUntil = "run", now + SHOW_GO
            hold(pc, false)
            -- A joined player who still stood at the finish when the race was started has been given it again.
            if role == "host" then net.clearMilestones() end
            if role == "host" then for _, r in ipairs(Records.all()) do if r.here then r.race = { seconds = 0 } end end end
            net.log("race started")
        end
        Ui.text(pc, "count", left > 0 and tostring(math.ceil(left)) or "GO!")
        Ui.prompt(pc, "race", nil)
        return
    end
    Ui.text(pc, "count", now < goUntil and "GO!" or nil)
    if phase == "run" then
        if not done and me.stop == PLAYING then clock = clock + dt end
        if role == "host" then keepTime(dt) end
    end
    -- Nothing in front of the ending, which everybody sees when somebody gets there.
    local view = pc:GetViewTarget()
    local scene = net.valid(view) and view:GetAddress() ~= pc.Pawn:GetAddress()
    Ui.text(pc, "clock", phase == "run" and not scene and me.stop == PLAYING and Stats.time(clock) or nil)
    if role ~= "host" then
        Ui.prompt(pc, "race", not phase and me.stop == PLAYING and "Waiting for the host to start the race" or nil)
        return
    end
    -- A race can be started again once somebody has finished.
    local quietNow = true
    for _, p in ipairs(list) do quietNow = quietNow and p.stop == PLAYING end
    local ready = quietNow and not scene and (not phase or finished > 0)
    Ui.prompt(pc, "race", ready and "Start the race" or nil, KEY)
    if Link.hit(KEY) and ready then startRace() end
end

-- For the table: player id -> { seconds, done }, or nil outside a race.
function Race.times()
    if not raceMode() or phase ~= "run" then return nil end
    local t = {}
    for _, p in ipairs(players) do
        local r = net.state() == "host" and Records.of(p.state)
        if r and r.race then t[p.id] = { seconds = r.race.seconds, done = r.race.done }
        elseif times[p.id] and times[p.id].done then t[p.id] = times[p.id]
        else t[p.id] = { seconds = clock, done = false } end
    end
    return t
end

function Race.reset() phase, clock, done, times, first, finished, players, Ui.quiet = nil, 0, false, {}, {}, 0, {}, false end

function Race.start(api)
    net = api
    Records.onRise(reached)
    Link.on("race", nil, function(text)
        local x, y, z, yaw, id = text:match("^count (%S+) (%S+) (%S+) (%S+) (%d+)$")
        if x then beginCountdown(tonumber(x), tonumber(y), tonumber(z), tonumber(yaw), id) return end
        local who, n, t, gap, place = text:match("^split (%d+) (%d+) (%S+) (%S+) (%d+)$")
        if who then showSplit(tonumber(who), tonumber(n), tonumber(t), tonumber(gap), tonumber(place)) return end
        local seconds = text:match("^running (%d+)$")
        if seconds and phase == nil then phase, clock = "run", tonumber(seconds) end
    end)
end

return Race
