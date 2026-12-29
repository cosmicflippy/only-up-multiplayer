-- ============================================================================
--  Extra maps, built from things the game already has.
--
--  A map is only a list (racemap.txt): which object, where, turned how far, what size. Every
--  PC builds it by itself, far away from the original climb, which is not changed. All of it
--  is gone when the level is left.
--
--  A moving ride is one of the game's own, moved to the new map for this session. Every PC
--  knows it by the same name, so staying in step and calling it back work as they always do.
-- ============================================================================
local Course = {}

local FILE     = "racemap.txt"
local STATIC, MOVABLE = 0, 2
local WORLD_SPACE, LINEAR = 1, 0
local FEET     = 92         -- from the middle of a standing character down to the ground
local TOO_LOW  = 25000      -- this far below the start there is no ground left: a player left the land

local net
local origin, start = nil, nil
local pieces, rides, beds, milestones = {}, {}, {}, {}
local throws = {}           -- by bed: how it throws
local hooked = nil          -- the bed function that is being listened to
local builtIn = nil         -- the level the map was built in

local function valid(o) return net.valid(o) end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end

-- ---------------------------------------------------------------------- list
local function load()
    local f = io.open(net.files .. FILE, "r")
    if not f then error(FILE .. " is missing, run the installer again") end
    for line in f:lines() do
        local words = {}
        for word in line:gmatch("[^|]+") do words[#words + 1] = word:match("^%s*(.-)%s*$") end
        local n = {}
        for i = 3, #words do n[#n + 1] = tonumber(words[i]) end
        if line:match("^%s*#") or not line:match("%S") then     -- a comment
        elseif words[1] == "origin" and tonumber(words[2]) and #n == 3 then origin = { x = tonumber(words[2]), y = n[1], z = n[2] - FEET, yaw = n[3] }
        elseif (words[1] == "piece" or words[1] == "view") and #n == 5 then
            pieces[#pieces + 1] = { mesh = words[2], x = n[1], y = n[2], top = n[3], yaw = n[4], scale = n[5], look = words[1] == "view" }
        elseif words[1] == "ride" and #n == 8 then
            rides[#rides + 1] = { name = words[2], from = { n[1], n[2], n[3] }, to = { n[4], n[5], n[6] }, yaw = n[7], seconds = n[8] }
        elseif words[1] == "bed" and #n == 7 then
            beds[#beds + 1] = { class = words[2], x = n[1], y = n[2], z = n[3], yaw = n[4], throw = { X = n[5], Y = n[6], Z = n[7] } }
        elseif words[1] == "milestone" and #n == 4 then
            milestones[#milestones + 1] = { name = words[2], x = n[1], y = n[2], z = n[3], near = n[4] }
        else net.log("test map: can't read this line: " .. line) end
    end
    f:close()
    if not origin or #pieces == 0 or #milestones == 0 then error("nothing usable in " .. FILE) end
    start = { x = origin.x, y = origin.y, z = origin.z + FEET, yaw = origin.yaw }
    for _, m in ipairs(milestones) do m.x, m.y, m.z = origin.x + m.x, origin.y + m.y, start.z + m.z end
end

-- ------------------------------------------------------------------ building
-- x and y are the middle of the object, "top" is the height of its highest point.
local function placePiece(world, p)
    local mesh = StaticFindObject(p.mesh)
    if not valid(mesh) then error("the game has no " .. p.mesh) end
    local b, turn = mesh:GetBoundingBox(), math.rad(p.yaw)
    local cx, cy = (b.Min.X + b.Max.X) / 2 * p.scale, (b.Min.Y + b.Max.Y) / 2 * p.scale
    local at = {
        Rotation = { X = 0, Y = 0, Z = math.sin(turn / 2), W = math.cos(turn / 2) },
        Translation = {
            X = origin.x + p.x - (cx * math.cos(turn) - cy * math.sin(turn)),
            Y = origin.y + p.y - (cx * math.sin(turn) + cy * math.cos(turn)),
            Z = origin.z + p.top - b.Max.Z * p.scale,
        },
        Scale3D = { X = p.scale, Y = p.scale, Z = p.scale },
    }
    local actor = statics():BeginDeferredActorSpawnFromClass(world, StaticFindObject("/Script/Engine.StaticMeshActor"), at, 1, nil)
    if not valid(actor) then error("the game refused to create " .. p.mesh) end
    local part = actor.StaticMeshComponent
    part:SetMobility(MOVABLE)           -- otherwise the object can't be given its shape
    part:SetStaticMesh(mesh)
    statics():FinishSpawningActor(actor, at)
    -- Things far from every way are only to look at. A player who falls goes on down to the land.
    part:SetCollisionProfileName(FName(p.look and "NoCollision" or "BlockAll"), true)
    -- Players on a moving object are followed relative to it, which needs a name that other PCs know.
    part:SetMobility(STATIC)
end

local function findRide(name)
    for _, timer in ipairs(FindAllOf("TimelineComponent") or {}) do
        if valid(timer) and timer:GetFName():ToString() == "Timeline" then
            local actor = timer:GetOwner()
            if valid(actor) and actor:GetFName():ToString() == name then return actor, timer end
        end
    end
    error("the game has no ride " .. name)
end
local function placeRide(r)
    local actor, timer = findRide(r.name)
    local function point(p) return { X = origin.x + p[1], Y = origin.y + p[2], Z = origin.z + p[3] } end
    timer:Stop()
    timer:SetPlaybackPosition(0, false, false)
    actor:K2_SetActorLocationAndRotation(point(r.from), { Pitch = 0, Yaw = r.yaw, Roll = 0 }, false, {}, true)
    local path = actor.Spline
    path:ClearSplinePoints(true)
    path:AddSplinePoint(point(r.from), WORLD_SPACE, true)
    path:AddSplinePoint(point(r.to), WORLD_SPACE, true)
    path:SetSplinePointType(0, LINEAR, true)
    path:SetSplinePointType(1, LINEAR, true)
    timer:SetPlayRate(timer:GetTimelineLength() / r.seconds)
end

-- The game adds the speed a player arrives with to the throw, which would make every flight different.
-- On the beds of this map everyone is thrown the same way. Runs on every PC, right when a bed is touched.
local function sameThrow(model)
    local touched
    model:GetClass():ForEachFunction(function(f) if f:GetFName():ToString():find("BeginOverlap") then touched = f end end)
    if not touched then error("the jump beds work differently in this game version") end
    if hooked == touched:GetAddress() then return end
    RegisterHook(touched:GetFullName():match("%s(.+)$"), function(bed, _, other)
        net.try("jumping off a bed", function()
            local throw, pawn = throws[bed:get():GetAddress()], other:get()
            if throw and valid(pawn) and pawn.CharacterMovement then pawn:LaunchCharacter(throw, true, true) end
        end)
    end)
    hooked = touched:GetAddress()
end

-- One of the game's own jump beds, another one of the same kind, that throws players where the map wants.
local function placeBed(world, b)
    local model = FindFirstOf(b.class)
    if not valid(model) then error("the game has no " .. b.class) end
    sameThrow(model)
    local turn = math.rad(b.yaw) / 2
    local at = {
        Rotation = { X = 0, Y = 0, Z = math.sin(turn), W = math.cos(turn) },
        Translation = { X = origin.x + b.x, Y = origin.y + b.y, Z = origin.z + b.z },
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }
    local bed = statics():BeginDeferredActorSpawnFromClass(world, model:GetClass(), at, 1, nil)
    if not valid(bed) then error("the game refused to create " .. b.class) end
    statics():FinishSpawningActor(bed, at)
    bed["Launch Velocity"] = b.throw
    throws[bed:GetAddress()] = b.throw
end

-- Returns true once the map stands in the level this player is in.
function Course.build()
    local pc = net.controller()
    if not pc then return false end
    local world = pc:GetWorld()
    if builtIn == world:GetAddress() then return true end
    return net.try("building the test map", function()
        if #pieces == 0 then load() end
        throws = {}
        for _, p in ipairs(pieces) do placePiece(world, p) end
        for _, r in ipairs(rides) do placeRide(r) end
        for _, b in ipairs(beds) do placeBed(world, b) end
        net.ridesMoved()
        net.useMap({ milestones = milestones, startZ = start.z })
        builtIn = world:GetAddress()
        net.log("test map: " .. #pieces .. " objects and " .. #rides .. " moving, " .. #beds .. " beds")
        return true
    end) == true
end

function Course.start() return { x = start.x, y = start.y, z = start.z, yaw = start.yaw, vz = 0 } end
function Course.fellOff(pawn) return start ~= nil and pawn:K2_GetActorLocation().Z < start.z - TOO_LOW end
function Course.forget()
    if builtIn then net.useMap(nil) end
    builtIn, throws = nil, {}       -- the original climb's own beds stay as they are
end

function Course.setup(api) net = api end

return Course
