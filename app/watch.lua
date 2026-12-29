-- ============================================================================
--  Watching a friend, and marking a place for everybody.
--
--  Watching only moves this player's camera. Their character stays where it is and still
--  obeys the keys, so looking away is a risk. Every new press shows the next friend.
--  A mark is put on whatever is in the middle of the screen.
-- ============================================================================
local Watch = {}
local Ui = require("ui")
local Link = require("link")

local WATCH_KEY, MARK_KEY = "V", "Q"
local REACH     = 50000         -- how far away a place can be marked
local MARK_FOR  = 8             -- seconds
local MARK_EVERY = 0.5
local PLAYING   = 0

local net
local watching = nil            -- pawn on this player's screen
local turn = 0
local markedAt = 0

-- ------------------------------------------------------------------ watching
local function look(pc, pawn) pc.PlayerCameraManager:OnPossess(pawn) end

local function stopWatching(pc)
    if not watching then return end
    watching = nil
    look(pc, pc.Pawn)
end

local function watch(pc, list, me)
    if not Link.down(WATCH_KEY) or me.stop ~= PLAYING then
        Link.hit(WATCH_KEY)
        stopWatching(pc)
        Ui.prompt(pc, "watch", nil)
        return
    end
    local friends = {}
    for _, p in ipairs(list) do if not p.mine then friends[#friends + 1] = p end end
    table.sort(friends, function(a, b) return a.id < b.id end)
    if #friends > 0 and Link.hit(WATCH_KEY) then
        turn = turn % #friends + 1
        watching = friends[turn].pawn
        look(pc, watching)
    end
    local name
    for _, p in ipairs(friends) do if watching and p.pawn:GetAddress() == watching:GetAddress() then name = p.name end end
    if watching and not name then stopWatching(pc) end      -- they left
    Ui.prompt(pc, "watch", name and "Watching " .. name or nil)
end

-- ------------------------------------------------------------------- marking
local function placeInView(pc, me)
    local camera = pc.PlayerCameraManager
    local a, r = camera:GetCameraLocation(), camera:GetCameraRotation()
    local f = StaticFindObject("/Script/Engine.Default__KismetMathLibrary"):GetForwardVector({ Pitch = r.Pitch, Yaw = r.Yaw, Roll = 0 })
    local hit, none = {}, { R = 0, G = 0, B = 0, A = 0 }
    local yes = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):LineTraceSingle(me.pawn, { X = a.X, Y = a.Y, Z = a.Z },
        { X = a.X + f.X * REACH, Y = a.Y + f.Y * REACH, Z = a.Z + f.Z * REACH }, 0, false, { me.pawn }, 0, hit, true, none, none, 0)
    if yes and hit.ImpactPoint then return hit.ImpactPoint.X, hit.ImpactPoint.Y, hit.ImpactPoint.Z end
end

local names = {}                -- player id -> name
local function show(id, x, y, z)
    local pc = net.controller()
    if pc and net.valid(pc.Pawn) then Ui.mark(pc, id, names[id] or "", { X = x, Y = y, Z = z }, MARK_FOR) end
end

local function mark(role, pc, me)
    if not Link.hit(MARK_KEY) or me.stop ~= PLAYING or watching or os.clock() - markedAt < MARK_EVERY then return end
    local x, y, z = placeInView(pc, me)
    if not x then return end
    markedAt = os.clock()
    local text = string.format("%.0f %.0f %.0f", x, y, z)
    show(me.id, x, y, z)
    if role == "host" then Link.toAll("mark", me.id .. " " .. text) else Link.toHost("mark", text) end
end

-- ---------------------------------------------------------------------- loop
function Watch.tick(role, pc, list, me)
    for _, p in ipairs(list) do names[p.id] = p.name end
    watch(pc, list, me)
    net.try("marking a place", function() mark(role, pc, me) end)
    Ui.drawMarks(pc)
end

function Watch.reset() watching, names, turn = nil, {}, 0 end

function Watch.start(api)
    net = api
    Link.on("mark", function(pc, text)
        local x, y, z = text:match("^(%-?%d+) (%-?%d+) (%-?%d+)$")
        if not x or not net.valid(pc.PlayerState) then return end
        local id = pc.PlayerState.PlayerId
        show(id, tonumber(x), tonumber(y), tonumber(z))
        Link.toAll("mark", id .. " " .. text)
    end, function(text)
        local id, x, y, z = text:match("^(%d+) (%-?%d+) (%-?%d+) (%-?%d+)$")
        if id then show(tonumber(id), tonumber(x), tonumber(y), tonumber(z)) end
    end)
end

return Watch
