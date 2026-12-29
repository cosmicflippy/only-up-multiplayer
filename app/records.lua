-- ============================================================================
--  What the host remembers about each player during a session, for races:
--  how long they have really played (pauses left out) and which milestones they reached.
--
--  A player who loses the connection and returns keeps their record, found by name.
-- ============================================================================
local Records = {}

local NEWS_AFTER = 12       -- seconds; until then a player may still be put back at an old milestone
local PLAYING = 0

local net
local list = {}             -- all records
local byState = {}          -- player state address -> record
local listeners = {}        -- called when a player reaches a new milestone: function(record, number)

function Records.all() return list end
function Records.of(state) return byState[state:GetAddress()] end
function Records.onRise(fn) listeners[#listeners + 1] = fn end

local function find(p)
    for _, r in ipairs(list) do if not r.here and r.name == p.name then return r end end
    local r = { name = p.name, clock = 0 }
    list[#list + 1] = r
    return r
end

-- Each record: name, clock (seconds played), here, p (from players.lua), best
function Records.tick(role, _, players, _, dt)
    if role ~= "host" then return end
    local present = {}
    for _, p in ipairs(players) do present[p.state:GetAddress()] = true end
    for key, r in pairs(byState) do if not present[key] then byState[key], r.here, r.p = nil, false, nil end end
    for _, p in ipairs(players) do
        local key = p.state:GetAddress()
        local r = byState[key]
        if not r then
            r = find(p)
            byState[key], r.here, r.since, r.best = r, true, os.clock(), p.milestone
        end
        r.p = p
        if p.stop == PLAYING then r.clock = r.clock + dt end
        if p.milestone ~= r.best then
            local rose = p.milestone > r.best
            r.best = p.milestone
            if rose and os.clock() - r.since > NEWS_AFTER then
                for _, fn in ipairs(listeners) do net.try("new milestone", function() fn(r, p.milestone) end) end
            end
        end
    end
end

function Records.reset() list, byState = {}, {} end
function Records.start(api) net = api end

return Records
