-- ============================================================================
--  Warns when players have different versions of the mod or of the game.
--
--  Each joined player tells the host their version, and the host answers with its own.
--  Versions before 16 say nothing, so silence means an old version.
--  Different versions may build different extra maps, so there the warning stays as long as they differ.
-- ============================================================================
local Versions = {}

local PREFIX    = "OUMV_"
local SILENCE   = 20        -- seconds without an answer before the other is taken for old
local SHOW_FOR  = 20        -- seconds a warning stays on screen
local TICK_MS   = 1000

local net
local build = 0             -- size of the game's list of contents, different in every build
local players = {}          -- host: controller address -> { since, version, build, warned }
local host = nil            -- joined player: the same about the host
local queue, shownAt = {}, nil

local function valid(o) return net.valid(o) end
local function addr(o) return o:GetAddress() end

local function gameBuild()
    local f = io.open(net.root .. "..\\..\\..\\..\\..\\Content\\Paks\\OnlyUP-Windows.utoc", "rb")
    if not f then net.log("game build: contents file not found") return 0 end
    local size = f:seek("end")
    f:close()
    return size
end

local function warn(them, title, small)
    them.differs = true
    queue[#queue + 1] = { title = title, big = "", small = small, them = them }
    net.log("WARNING: " .. title .. ". " .. small)
end

local function compare(who, them, name)
    if them.warned then return end
    them.differs = false
    if them.version and them.version == net.version and them.build == build then
        them.warned = true
        net.log("same versions as " .. who)
        return
    end
    if not them.version and os.time() - them.since < SILENCE then return end
    them.warned = true
    local theirs = them.version or 0
    if theirs < net.version then
        warn(them, name .. " has an older version of multiplayer", "They need to restart the game to update")
    elseif theirs > net.version then
        warn(them, "Your version of multiplayer is older", "Restart the game to update")
    end
    if them.version and them.build ~= build then
        warn(them, name .. " has a different version of Only Up!", "The map may not match")
    end
end

local function read(text)
    local version, size = text:match("^" .. PREFIX .. "(%d+)_(%d+)$")
    return tonumber(version), tonumber(size)
end
local function mine() return PREFIX .. net.version .. "_" .. build end

local function listen()
    net.try("versions of joined players", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
            net.try("version of a joined player", function()
                local version, size = read(mode:get():ToString())
                if not version or net.state() ~= "host" then return end
                local pc = self:get()
                local p = players[addr(pc)] or { since = os.time() }
                p.version, p.build, p.warned = version, size, false
                players[addr(pc)] = p
                pc:ClientMessage(mine(), FName("None"), 0)
            end)
        end)
    end)
    net.try("version of the host", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("version from the host", function()
                local version, size = read(message:get():ToString())
                if version and host and net.state() == "join" then host.version, host.build = version, size end
            end)
        end)
    end)
end

local function stillDiffers(w)
    if not w.them.differs then return false end
    if w.them == host then return true end
    for _, them in pairs(players) do if w.them == them then return true end end
    return false
end

-- What should be on screen now, or nil. Asked by players.lua, which owns the notice.
function Versions.warning()
    if #queue == 0 then return nil end
    local stay = net.mode() == "test"
    if stay then
        for i = #queue, 1, -1 do if not stillDiffers(queue[i]) then table.remove(queue, i) end end
        if #queue == 0 then shownAt = nil return nil end
    end
    shownAt = shownAt or os.time()
    if os.time() - shownAt >= SHOW_FOR then
        local shown = table.remove(queue, 1)
        shownAt = nil
        if not stay then return nil end
        queue[#queue + 1] = shown       -- several take turns
    end
    return queue[1]
end

local function tick()
    local role, connected = net.state()
    local pc = connected and net.controller()
    if not pc or not valid(pc.Pawn) then
        if not connected then players, host, queue, shownAt = {}, nil, {}, nil end
        return
    end
    if role == "join" then
        if not host then
            host = { since = os.time() }
            pc:ServerCamera(FName(mine()))
        end
        compare("the host", host, "The host")
        return
    end
    local here = {}
    for _, other in ipairs(net.others()) do
        if valid(other.Pawn) and valid(other.PlayerState) then
            local key = addr(other)
            here[key] = players[key] or { since = os.time() }
            compare("a joined player", here[key], net.shorten(other.PlayerState:GetPlayerName():ToString()))
        elseif players[addr(other)] then here[addr(other)] = players[addr(other)] end
    end
    players = here
end

function Versions.start(api)
    net = api
    net.try("game build", function() build = gameBuild() end)
    listen()
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("comparing versions", tick) end)
end

return Versions
