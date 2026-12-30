-- ============================================================================
--  Falls and time in the lead, and the table that shows them.
--
--  Every PC counts for its own player and shares the numbers through the host. Holding a
--  key shows the table. It also appears by itself when somebody reaches the top.
-- ============================================================================
local Stats = {}
local Ui = require("ui")
local Link = require("link")
local Trophies = require("trophies")
local Effects = require("effects")

local KEY          = "Tab"
local SMALLEST     = 500        -- a drop of at least this much counts as a fall
local AHEAD        = 100        -- this much higher than everybody else is in the lead
local SHARE_EVERY  = 2          -- seconds
local SHOW_AFTER, SHOW_FOR = 4.5, 25    -- seconds
local NOT_BEFORE   = 3          -- seconds somebody must have been below the top, as in effects.lua
local FALLING, PLAYING = 3, 0

local net
local mine = { biggest = 0, total = 0, falls = 0, lead = 0 }     -- metres, metres, number, seconds
local theirs = {}               -- player id -> the same
local peak = nil                -- highest point of the current jump or fall
local shared, sharedAt = nil, 0
local showFrom, below = nil, {}  -- when the table comes by itself; player id -> since when below the top

-- For a new race. A table that is still to come, or is there, belongs to the one before.
function Stats.clear() mine, peak, showFrom, below = { biggest = 0, total = 0, falls = 0, lead = 0 }, nil, nil, {} end
function Stats.mine() return mine end
function Stats.load(s) if s then mine = { biggest = s.biggest, total = s.total, falls = s.falls, lead = s.lead } end end
-- After the mod moved this player, that is not a fall.
function Stats.moved() peak = nil end
-- Not in front of the fireworks.
function Stats.showResults() showFrom = os.clock() + math.max(SHOW_AFTER, Effects.fireworksLast() + 0.4) end

local function write(s) return string.format("%.0f %.0f %d %.0f", s.biggest, s.total, s.falls, s.lead) end
local function read(text)
    local a, b, c, d = text:match("^(%d+) (%d+) (%d+) (%d+)$")
    if a then return { biggest = tonumber(a), total = tonumber(b), falls = tonumber(c), lead = tonumber(d) } end
end

local function count(me, list, dt)
    local z = me.z
    if me.pawn.CharacterMovement.MovementMode == FALLING then
        peak = math.max(peak or z, z)
    elseif peak then
        local drop = peak - z
        peak = nil
        if drop >= SMALLEST then
            mine.falls, mine.total = mine.falls + 1, mine.total + drop / 100
            mine.biggest = math.max(mine.biggest, drop / 100)
        end
    end
    if #list > 1 and me.stop == PLAYING then
        for _, p in ipairs(list) do if not p.mine and p.z > z - AHEAD then return end end
        mine.lead = mine.lead + dt
    end
end

local function time(seconds)
    seconds = math.floor(seconds)
    if seconds >= 3600 then return string.format("%d:%02d:%02d", seconds // 3600, seconds // 60 % 60, seconds % 60) end
    return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function rows(list)
    local order = {}
    for _, p in ipairs(list) do order[#order + 1] = p end
    local race = net.raceTimes()
    table.sort(order, function(a, b)
        local x, y = race and race[a.id] and race[a.id].done, race and race[b.id] and race[b.id].done
        if x and y then return race[a.id].seconds < race[b.id].seconds end
        if x or y then return x and true or false end
        return a.z > b.z
    end)
    local columns = { { "PLAYER" }, { "HEIGHT" }, { "BIGGEST FALL" }, { "TOTAL FALLEN" }, { "FALLS" }, { "IN THE LEAD" } }
    if race then columns[7] = { "RACE TIME" } end
    local prizes = Trophies.any() and #columns + 1
    if prizes then columns[prizes] = { "TROPHIES" } end
    for _, p in ipairs(order) do
        local s = p.mine and mine or theirs[p.id] or { biggest = 0, total = 0, falls = 0, lead = 0 }
        local function add(i, text) columns[i][#columns[i] + 1] = text end
        add(1, p.name)
        add(2, math.max(0, math.floor((p.z - net.startZ()) / 100 + 0.5)) .. " m")
        add(3, string.format("%.0f m", s.biggest))
        add(4, string.format("%.0f m", s.total))
        add(5, tostring(s.falls))
        add(6, time(s.lead))
        if race then
            local r = race[p.id]
            add(7, r and (time(r.seconds) .. (r.done and "" or "  climbing")) or "-")
        end
        if prizes then
            add(prizes, Trophies.of(p.id) or "-")
        end
    end
    return columns
end

function Stats.tick(role, pc, list, me, dt)
    if net.mode() ~= "practice" then count(me, list, dt) end
    -- Somebody at the very top: the climb is over for them. The first look only takes note. A joined player who
    -- still stood there when a new race began can be given the finish once more for a moment: that does not count.
    local last, clock = #net.milestones(), os.clock()
    for _, p in ipairs(list) do
        if p.milestone ~= last then below[p.id] = below[p.id] or clock
        else
            local since = below[p.id]
            below[p.id] = nil
            if since and clock - since > NOT_BEFORE and net.mode() ~= "race" and net.mode() ~= "practice" then Stats.showResults() end
        end
    end
    local text = write(mine)
    if text ~= shared and clock - sharedAt > SHARE_EVERY then
        shared, sharedAt = text, clock
        if role == "host" then Link.toAll("stats", me.id .. " " .. text) else Link.toHost("stats", text) end
    end
    local auto = showFrom and clock > showFrom and clock < showFrom + SHOW_FOR
    if showFrom and clock > showFrom + SHOW_FOR then showFrom = nil end
    local show = not pc.bShowMouseCursor and (Link.down(KEY) or auto)
    Ui.table(pc, show and rows(list) or nil)
end

function Stats.reset()
    Stats.clear()
    theirs, shared, sharedAt = {}, nil, 0
end

function Stats.start(api)
    net = api
    Link.on("stats", function(pc, text)
        local s = read(text)
        if not s or not net.valid(pc.PlayerState) then return end
        local id = pc.PlayerState.PlayerId
        theirs[id] = s
        Link.toAll("stats", id .. " " .. text)
    end, function(text)
        local id, rest = text:match("^(%d+) (.+)$")
        local s = rest and read(rest)
        if s then theirs[tonumber(id)] = s end
    end)
end

Stats.time = time
return Stats
