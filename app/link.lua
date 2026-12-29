-- ============================================================================
--  Shared by the newer parts: short messages between players, and key presses.
--
--  Joined players can only talk to the host, through an engine request the game does not
--  use (ServerCamera). The host can talk to everybody (ClientMessage).
-- ============================================================================
local Link = {}

local PREFIX  = "OUMX_"
local KEYS    = { "G", "V", "Q", "Tab" }
local TICK_MS = 16
local FRESH   = 0.3         -- seconds in which a key press can still be used

local net
local handlers = {}         -- kind -> { fromJoined = function(pc, text), fromHost = function(text) }
local down, hitAt = {}, {}

function Link.on(kind, fromJoined, fromHost) handlers[kind] = { fromJoined = fromJoined, fromHost = fromHost } end

function Link.toHost(kind, text)
    local pc = net.controller()
    if pc then pc:ServerCamera(FName(PREFIX .. kind .. " " .. text)) end
end
function Link.to(pc, kind, text)
    if pc and net.valid(pc) then pc:ClientMessage(PREFIX .. kind .. " " .. text, FName("None"), 0) end
end
function Link.toAll(kind, text) for _, pc in ipairs(net.others()) do Link.to(pc, kind, text) end end

local function hear(message, role, who, ...)
    local kind, text = message:get():ToString():match("^" .. PREFIX .. "(%a+) (.*)$")
    local h = kind and net.state() == role and handlers[kind]
    if h and h[who] then
        if who == "fromJoined" then h[who]((...):get(), text) else h[who](text) end
    end
end

-- true once for every press
function Link.hit(key)
    local at = hitAt[key]
    hitAt[key] = nil
    return at ~= nil and os.clock() - at < FRESH
end
function Link.down(key) return down[key] == true end

function Link.start(api)
    net = api
    net.try("messages from joined players", function()
        RegisterHook("/Script/Engine.PlayerController:ServerCamera", function(self, mode)
            net.try("message from a joined player", function() hear(mode, "host", "fromJoined", self) end)
        end)
    end)
    net.try("messages from the host", function()
        RegisterHook("/Script/Engine.PlayerController:ClientMessage", function(_, message)
            net.try("message from the host", function() hear(message, "join", "fromHost") end)
        end)
    end)
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("keys", function()
        local _, connected = net.state()
        local pc = connected and net.controller()
        if not pc then down, hitAt = {}, {} return end
        for _, key in ipairs(KEYS) do
            local now = pc:IsInputKeyDown({ KeyName = FName(key) })
            if now and not down[key] then hitAt[key] = os.clock() end
            down[key] = now
        end
    end) end)
end

return Link
