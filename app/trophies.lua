-- ============================================================================
--  Trophies: a few small objects on an extra map (course.lua). The first player to touch one
--  keeps it. It is gone for everybody then, and stands beside that player's name.
--
--    trophy | name | object | x | y | height of its top | turned by (degrees) | size
--
--  Only the host decides who has what, so two can't have the same one: if two touch it in the
--  same moment, it goes to the nearer one. The host tells everybody at every change and every few
--  seconds, so somebody who joins late sees the right state too.
--   * A new race puts all of them back.
--   * Whoever leaves the game loses theirs. They return to their places.
--   * Extra maps are never saved, and so neither are these.
-- ============================================================================
local Trophies = {}
local Link = require("link")

local BODY, TALL  = 60, 110     -- how near counts, besides the object's own size: sideways, up and down
local TELL_EVERY  = 3           -- seconds
local NOT_BEFORE  = 3           -- seconds after all were put back: joined players may still stand where they were
local PLAYING     = 0

local net
local things = {}               -- { name, actor (nil = could not be made here), x, y, z, side, up }
local owners = {}               -- number of the trophy -> player id
local toldAt, freeFrom = 0, 0

local function valid(o) return net.valid(o) end

-- One line of the map. Returns nil if it can't be read. The rest is as for a view in course.lua.
function Trophies.read(words)
    local n = {}
    for i = 4, #words do n[#n + 1] = tonumber(words[i]) end
    if #words == 8 and #n == 5 then return { name = words[2], mesh = words[3], x = n[1], y = n[2], top = n[3], yaw = n[4], scale = n[5], look = true } end
end

local function show()
    for i, t in ipairs(things) do
        if t.actor and valid(t.actor) then t.actor:SetActorHiddenInGame(owners[i] ~= nil) end
    end
end

local function tell()
    toldAt = os.clock()
    local words = {}
    for i, id in pairs(owners) do words[#words + 1] = i .. ":" .. id end
    Link.toAll("trophy", #words > 0 and table.concat(words, " ") or "-")
end
local function changed() show() tell() end

local function distance(t, l)
    local side = math.sqrt((l.X - t.x) ^ 2 + (l.Y - t.y) ^ 2)
    if side <= BODY + t.side and math.abs(l.Z - t.z) <= TALL + t.up then return side end
end

-- ------------------------------------------------------------- used by the others
-- course.lua, when the map stands. The order must be the same on every PC.
function Trophies.begin(list)
    things, owners, toldAt, freeFrom = list, {}, 0, 0
    if #list > 0 then net.log("trophies: " .. #list) end
end
function Trophies.finish() things, owners = {}, {} end

-- race.lua on the host: a new race begins.
function Trophies.restore()
    if #things == 0 then return end
    owners, freeFrom = {}, os.clock() + NOT_BEFORE
    changed()
    net.log("trophies: all back in their places")
end

function Trophies.any() return #things > 0 end
-- What this player has, as words, or nil.
function Trophies.of(id)
    local names = {}
    for i, t in ipairs(things) do if owners[i] == id then names[#names + 1] = t.name end end
    return #names > 0 and table.concat(names, ", ") or nil
end

-- For every new player list.
function Trophies.tick(role, _, list)
    if role ~= "host" or #things == 0 then return end
    local here, news = {}, false
    for _, p in ipairs(list) do here[p.id] = true end
    for i, id in pairs(owners) do
        if not here[id] then
            owners[i], news = nil, true
            net.log("trophies: " .. things[i].name .. " is back, its owner left")
        end
    end
    if os.clock() >= freeFrom then
        for i, t in ipairs(things) do
            if not owners[i] and t.actor then
                local best, nearest
                for _, p in ipairs(list) do
                    local d = p.stop == PLAYING and distance(t, p.pawn:K2_GetActorLocation())
                    if d and (not nearest or d < nearest) then best, nearest = p, d end
                end
                if best then
                    owners[i], news = best.id, true
                    net.log("trophies: " .. t.name .. " goes to " .. (best.mine and "you" or "another player"))
                end
            end
        end
    end
    if news then changed() elseif os.clock() - toldAt > TELL_EVERY then tell() end
end

Trophies.reset = Trophies.finish
function Trophies.start(api)
    net = api
    Link.on("trophy", nil, function(text)
        if #things == 0 then return end
        local before = owners
        owners = {}
        for i, id in text:gmatch("(%d+):(%d+)") do owners[tonumber(i)] = tonumber(id) end
        for i, t in ipairs(things) do
            if owners[i] ~= before[i] then net.log("trophies: " .. t.name .. (owners[i] and " was taken" or " is back")) end
        end
        show()
    end)
end

return Trophies
