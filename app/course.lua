-- ============================================================================
--  Extra maps, built from things the game already has.
--
--  A map is only a list (racemap.txt): which object, where, turned how far, what size. Every
--  PC builds it by itself, far away from the original climb, which is not changed. All of it
--  is gone when the level is left.
--
--  A moving ride is one of the game's own, moved to the new map for this session. Every PC
--  knows it by the same name, so staying in step and calling it back work as they always do.
--  With the word swim at the end of its line, it is not that ride which is moved: a second one
--  is made that goes back and forth all the time (swim.lua). There can be one of these:
--    ride | BP_Turtle_C_1 | x | y | height | x | y | height | looks along | seconds one way | swim | size | rest
--  Both places are the middle of its shell. It rests at the first one; the rest may be left out.
--
--  solid is a piece one can walk into as one sees it, for large hollow objects. It costs more than a piece:
--    solid | object | x | y | height of its top | turned | size
--
--  A jump bed: | kind | x | y | height of its zero point | turned | throw x | y | z | size (1 when left out)
--  The zone that throws grows with it, the throw does not. It throws everybody the same way. With the word rawbed
--  instead of bed it throws as the game's own beds do: the player keeps the speed they arrive with, and the throw is added.
--
--  Lines that begin with effect belong to effects.lua, a line that begins with train to train.lua, dragon to pass.lua. They are explained there.
-- ============================================================================
local Course = {}
local Swim = require("swim")
local Train = require("train")
local Pass = require("pass")
local Effects = require("effects")
local Trophies = require("trophies")

local FILE     = "racemap.txt"
local STATIC, MOVABLE = 0, 2
local USE_TRIANGLES = 3
local WORLD_SPACE, LINEAR = 1, 0
local FEET     = 92         -- from the middle of a standing character down to the ground
local ASTRAY   = 10         -- a ride this far from where it was put did not move there
local ORBIT    = 25000      -- only things this near to the middle of an orbit circle around it
local KEEP_WORLD = 1        -- attaching: stays where it is
-- Rides whose body looks along their path while they move and along the way they were placed at its very end:
-- kind -> the part people stand on, by its own name or that of its object (see steady)
local TURNS    = { BP_HaronShip_C = "SM_MERGED_StaticMeshActor_11380", BP_RUKA_Lift_C = "JESUS_hand" }
local TOO_LOW  = 25000      -- this far below the start there is no ground left: a player left the land

local net
local origin, start = nil, nil
local pieces, rides, beds, milestones = {}, {}, {}, {}
local effects = {}
local trophies = {}
local swimmer = nil         -- the one that swims back and forth
local train = nil           -- the one that runs back and forth
local dragon = {}           -- lines about the dragon that comes once for every player
local solids = {}           -- objects of which a solid one stands in this level
local throws = {}           -- by bed: how it throws
local hooked = nil          -- the bed function that is being listened to
local held = {}             -- by ride: { body, box, how both stand }, for a ride whose body itself is what people stand on
local holding = nil         -- the function of such a ride that is being listened to
local builtIn = nil         -- the level the map was built in

local function valid(o) return net.valid(o) end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end

-- ---------------------------------------------------------------------- list
local function near(p, e) return (p.x - e.x) ^ 2 + (p.y - e.y) ^ 2 + (p.top - e.z) ^ 2 < ORBIT ^ 2 end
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
        elseif (words[1] == "piece" or words[1] == "view" or words[1] == "solid") and #n == 5 then
            pieces[#pieces + 1] = { mesh = words[2], x = n[1], y = n[2], top = n[3], yaw = n[4], scale = n[5], look = words[1] == "view", exact = words[1] == "solid" }
        elseif words[1] == "ride" and words[11] == "swim" and (#n == 9 or #n == 10) and #words == #n + 3 and not swimmer then
            swimmer = { name = words[2], from = { n[1], n[2], n[3] }, to = { n[4], n[5], n[6] }, yaw = n[7], seconds = n[8], size = n[9], rest = n[10] or 0 }
        elseif words[1] == "ride" and #n == 8 and words[11] ~= "swim" then
            rides[#rides + 1] = { name = words[2], from = { n[1], n[2], n[3] }, to = { n[4], n[5], n[6] }, yaw = n[7], seconds = n[8] }
        elseif (words[1] == "bed" or words[1] == "rawbed") and (#n == 7 or #n == 8 and n[8] > 0) and #words == #n + 2 then
            beds[#beds + 1] = { class = words[2], x = n[1], y = n[2], z = n[3], yaw = n[4], throw = { X = n[5], Y = n[6], Z = n[7] }, size = n[8] or 1, raw = words[1] == "rawbed" }
        elseif words[1] == "milestone" and #n == 4 then
            milestones[#milestones + 1] = { name = words[2], x = n[1], y = n[2], z = n[3], near = n[4] }
        elseif words[1] == "train" and not train and Train.read(words) then train = Train.read(words)
        elseif words[1] and words[1]:match("^dragon") and Pass.read(words) then dragon[#dragon + 1] = Pass.read(words)
        elseif words[1] == "effect" and Effects.read(words) then effects[#effects + 1] = Effects.read(words)
        elseif words[1] == "trophy" and Trophies.read(words) then trophies[#trophies + 1] = Trophies.read(words)
        else net.log("test map: can't read this line: " .. line) end
    end
    f:close()
    if not origin or #pieces == 0 or #milestones == 0 then error("nothing usable in " .. FILE) end
    start = { x = origin.x, y = origin.y, z = origin.z + FEET, yaw = origin.yaw }
    for _, m in ipairs(milestones) do m.x, m.y, m.z = origin.x + m.x, origin.y + m.y, start.z + m.z end
    for _, e in ipairs(effects) do
        if e.kind == "orbit" then e.around = { x = origin.x + e.x, y = origin.y + e.y } end
        if e.kind == "turn" or e.kind == "sway" or e.kind == "orbit" then
            local found = false
            for _, p in ipairs(pieces) do if p.look and p.mesh == e.mesh and (not e.around or near(p, e)) then p.turns, found = e, true end end
            if not found then net.log("test map: nothing to turn, no view of " .. e.mesh) end
        end
    end
end

-- ------------------------------------------------------------------ building
-- x and y are the middle of the object, "top" is the height of its highest point.
local function placePiece(world, p)
    if solids[p.mesh] and not p.exact then
        net.log("test map: left out, it would open the back of the solid one: " .. p.mesh)
        return
    end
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
    if p.turns and net.try("turning an object", function() Effects.turn(actor, b, p.scale, p.turns) return true end) then return end
    -- Players on a moving object are followed relative to it, which needs a name that other PCs know.
    part:SetMobility(STATIC)
    return actor
end

-- Something a player can take (trophies.lua). If one can't be made, the others keep their numbers.
local function placeTrophies(world)
    local list = {}
    for i, p in ipairs(trophies) do
        local t = { name = p.name }
        net.try("trophy " .. p.name, function()
            local actor = placePiece(world, p)
            local b = StaticFindObject(p.mesh):GetBoundingBox()
            t.x, t.y, t.up = origin.x + p.x, origin.y + p.y, (b.Max.Z - b.Min.Z) / 2 * p.scale
            t.z, t.side = origin.z + p.top - t.up, math.max(b.Max.X - b.Min.X, b.Max.Y - b.Min.Y) / 2 * p.scale
            t.actor = actor
        end)
        list[i] = t
    end
    Trophies.begin(list)
end

-- The body of a solid piece is made of the very triangles one sees, from both sides, instead of the rough one.
-- The object's own setting is only changed while our piece is made, and put back even if that fails. So the
-- original climb keeps its bodies. The triangles are shared: a plain piece of the same object made later would
-- make them one-sided again. That is why solid ones come last.
local function placeSolid(world, p)
    local mesh = StaticFindObject(p.mesh)
    if not valid(mesh) then error("the game has no " .. p.mesh) end
    local body = mesh.BodySetup
    if not valid(body) then error("no body to change: " .. p.mesh) end
    local flag, both = body.CollisionTraceFlag, body.bDoubleSidedGeometry
    local fine, err = pcall(function()
        body.CollisionTraceFlag, body.bDoubleSidedGeometry = USE_TRIANGLES, true
        placePiece(world, p)
    end)
    body.CollisionTraceFlag, body.bDoubleSidedGeometry = flag, both
    if not fine then error(err) end
    solids[p.mesh] = true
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
-- Some rides are fixed to their place in the original (the bus) and would stay there without a word.
local function setFree(actor)
    local root = actor.RootComponent
    if not valid(root) then error("a ride without a root") end
    if root.Mobility == MOVABLE then return end
    root:SetMobility(MOVABLE)
    net.log("test map: set free to be moved: " .. actor:GetFName():ToString())
end
local function point(p) return { X = origin.x + p[1], Y = origin.y + p[2], Z = origin.z + p[3] } end
-- The ship's body took the direction of its path as soon as it moved, and that of its place again at the end: a quarter
-- turn in one picture, each time it arrived or left. Whoever stood on it was thrown metres away with it. So the hull keeps the
-- direction it was placed in, and what else hangs on the body (box, lantern, light) goes with the hull. Every PC does this
-- for its own copy. Must come after the ride is in its place. The original climb never gets here.
-- The stone hand did the same as it left: it swung from under those who were just getting on.
local function nameOf(o) return o:GetFName():ToString() end
local function isHull(part, name)
    if nameOf(part) == name then return true end
    return nameOf(part:GetClass()) == "StaticMeshComponent" and valid(part.StaticMesh) and nameOf(part.StaticMesh) == name
end
-- What moves along the path: the part right on the root that the box hangs on
local function bodyOf(actor)
    local root, part = actor.RootComponent, actor.Box
    if not valid(root) then return nil end
    for _ = 1, 5 do
        if not valid(part) then return nil end
        local up = part:GetAttachParent()
        if valid(up) and up:GetAddress() == root:GetAddress() then return part end
        part = up
    end
end
-- The stone hand is itself what moves along the path, so no part of it can be left out of the turning. The game turns it
-- in every picture it moves; right after that, still before anything is drawn or walks on it, it is turned back.
-- Its box, which starts it and turns it around, does not follow it by itself but is put in its place once, after that. Else
-- it swung over the players and away again in every picture: somebody who only waited beside it held it up for the rider.
local function hold(actor, body)
    local key, box = actor:GetAddress(), actor.Box
    if held[key] then return end
    local move, names = nil, {}
    actor:GetClass():ForEachFunction(function(f)
        local name = nameOf(f)
        names[#names + 1] = name
        if name:find("__UpdateFunc$") then move = f end
    end)
    if not move then error("this ride is built differently in this game version, it will turn: it has only " .. table.concat(names, ", ")) end
    local r, b = body:K2_GetComponentRotation(), box:K2_GetComponentRotation()
    local l, m = body:K2_GetComponentLocation(), box:K2_GetComponentLocation()
    local place, x, y, z = { X = m.X, Y = m.Y, Z = m.Z }, m.X - l.X, m.Y - l.Y, m.Z - l.Z
    local rest, boxRest = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll }, { Pitch = b.Pitch, Yaw = b.Yaw, Roll = b.Roll }
    if holding ~= move:GetAddress() then
        RegisterHook(move:GetFullName():match("%s(.+)$"), function(ride)
            net.try("keeping a ride from turning", function()
                local h = held[ride:get():GetAddress()]
                if not h or not valid(h.body) or not valid(h.box) then return end
                if not h.told then
                    h.told = true
                    net.log(string.format("test map: %s turned to %.1f, held at %.1f", h.name, h.body:K2_GetComponentRotation().Yaw, h.rest.Yaw))
                end
                h.body:K2_SetWorldRotation(h.rest, false, {}, true)
                local now = h.body:K2_GetComponentLocation()
                h.box:K2_SetWorldLocationAndRotation({ X = now.X + h.x, Y = now.Y + h.y, Z = now.Z + h.z }, h.boxRest, false, {}, true)
            end)
        end)
        holding = move:GetAddress()
    end
    box:SetAbsolute(true, true, false)
    box:K2_SetWorldLocationAndRotation(place, boxRest, false, {}, true)     -- the numbers it had were seen from the body
    held[key] = { body = body, box = box, rest = rest, boxRest = boxRest, x = x, y = y, z = z, name = nameOf(actor) }
    net.log(string.format("test map: %s keeps its direction %.1f, it is turned back as it moves", nameOf(actor), rest.Yaw))
end
local function steady(actor)
    local name = TURNS[nameOf(actor:GetClass())]
    if not name then return end
    local body = bodyOf(actor)
    if not valid(body) then error("this ride is built differently in this game version, it will turn: its box hangs on nothing that moves") end
    if isHull(body, name) then return hold(actor, body) end
    local hull, others, seen = nil, {}, {}
    for i = 0, body:GetNumChildrenComponents() - 1 do
        local part = body:GetChildComponent(i)
        if valid(part) then
            seen[#seen + 1] = nameOf(part)
            if not hull and isHull(part, name) then hull = part else others[#others + 1] = part end
        end
    end
    if not hull then error("this ride is built differently in this game version, it will turn: " .. nameOf(body) .. " carries " .. table.concat(seen, ", ")) end
    if hull.bAbsoluteRotation then return end           -- done before in this level
    local r = hull:K2_GetComponentRotation()
    local rest = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll }
    hull:SetAbsolute(false, true, false)
    hull:K2_SetWorldRotation(rest, false, {}, true)     -- the number it had was seen from the body
    local left = 0
    for _, part in ipairs(others) do
        if not part:K2_AttachToComponent(hull, FName("None"), KEEP_WORLD, KEEP_WORLD, KEEP_WORLD, false) then left = left + 1 end
    end
    if left > 0 then error(left .. " parts of the ride did not go with its hull") end
    net.log(string.format("test map: %s keeps its direction, %d parts go with it", actor:GetFName():ToString(), #others))
end
local function placeRide(r)
    local actor, timer = findRide(r.name)
    local path = actor.Spline
    if not valid(path) then error(r.name .. " has no path, so it can't be moved to another place") end    -- before anything is changed
    timer:Stop()
    timer:SetPlaybackPosition(0, false, false)
    setFree(actor)
    actor:K2_SetActorLocationAndRotation(point(r.from), { Pitch = 0, Yaw = r.yaw, Roll = 0 }, false, {}, true)
    net.try("keeping a ride from turning", function() steady(actor) end)
    path:ClearSplinePoints(true)
    path:AddSplinePoint(point(r.from), WORLD_SPACE, true)
    path:AddSplinePoint(point(r.to), WORLD_SPACE, true)
    path:SetSplinePointType(0, LINEAR, true)
    path:SetSplinePointType(1, LINEAR, true)
    timer:SetPlayRate(timer:GetTimelineLength() / r.seconds)
    local is, want = actor:K2_GetActorLocation(), point(r.from)
    local off = math.sqrt((is.X - want.X) ^ 2 + (is.Y - want.Y) ^ 2 + (is.Z - want.Z) ^ 2)
    if off > ASTRAY then error(string.format("PROBLEM: %s stands %.1f m from its place", r.name, off / 100)) end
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
    if not b.raw then sameThrow(model) end
    local turn = math.rad(b.yaw) / 2
    local at = {
        Rotation = { X = 0, Y = 0, Z = math.sin(turn), W = math.cos(turn) },
        Translation = { X = origin.x + b.x, Y = origin.y + b.y, Z = origin.z + b.z },
        Scale3D = { X = b.size, Y = b.size, Z = b.size },
    }
    local bed = statics():BeginDeferredActorSpawnFromClass(world, model:GetClass(), at, 1, nil)
    if not valid(bed) then error("the game refused to create " .. b.class) end
    statics():FinishSpawningActor(bed, at)
    bed["Launch Velocity"] = b.throw
    throws[bed:GetAddress()] = not b.raw and b.throw or nil
end

-- Returns true once the map stands in the level this player is in.
function Course.build()
    local pc = net.controller()
    if not pc then return false end
    local world = pc:GetWorld()
    if builtIn == world:GetAddress() then return true end
    return net.try("building the test map", function()
        if #pieces == 0 then load() end
        throws, solids = {}, {}
        local clock, exact, failed = os.clock(), 0, 0
        -- What can't be made is left out, with an error in the log. The rest of the map stands.
        local function each(list, what, make)
            for _, e in ipairs(list) do
                if not net.try("the map, left out: " .. what .. " " .. (e.mesh or e.name or e.class), function() make(e) return true end) then failed = failed + 1 end
            end
        end
        each(pieces, "object", function(p) if not p.exact then placePiece(world, p) end end)
        each(pieces, "object", function(p) if p.exact then placeSolid(world, p) exact = exact + 1 end end)
        if exact > 0 then net.log(string.format("test map: %d solid ones, all objects made in %.0f ms", exact, (os.clock() - clock) * 1000)) end
        each(rides, "ride", placeRide)
        if swimmer then net.try("making the swimming turtle", function()
            Swim.begin({ model = findRide(swimmer.name), from = point(swimmer.from), to = point(swimmer.to), yaw = swimmer.yaw, seconds = swimmer.seconds, size = swimmer.size, rest = swimmer.rest })
        end) end
        if train then net.try("making the train", function() Train.begin(world, train, point(train.from), point(train.to)) end) end
        if #dragon > 0 then net.try("the dragon of the map", function() Pass.begin(dragon, point) end) end
        each(beds, "bed", function(b) placeBed(world, b) end)
        if failed > 0 then net.log("PROBLEM: the map is missing " .. failed .. " of its lines, see the errors above") end
        net.ridesMoved()
        net.useMap({ milestones = milestones, startZ = start.z })
        builtIn = world:GetAddress()
        net.try("effects", function() Effects.begin(world, origin, start.z, effects) end)
        net.try("trophies", function() placeTrophies(world) end)
        net.log("test map: " .. #pieces .. " objects and " .. #rides .. " moving, " .. #beds .. " beds" .. (swimmer and ", one swimming" or "") .. (train and ", one train" or ""))
        return true
    end) == true
end

function Course.start() return { x = start.x, y = start.y, z = start.z, yaw = start.yaw, vz = 0 } end
function Course.fellOff(pawn) return start ~= nil and pawn:K2_GetActorLocation().Z < start.z - TOO_LOW end
function Course.forget()
    if builtIn then net.useMap(nil) end
    builtIn, throws, solids, held = nil, {}, {}, {}       -- the original climb's own beds stay as they are
    Swim.begin(nil)
    Train.begin(nil, nil)
    Pass.begin(nil)
    Effects.finish()
    Trophies.finish()
end

function Course.setup(api) net = api end

return Course
