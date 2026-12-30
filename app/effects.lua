-- ============================================================================
--  What makes the ending of an extra map (course.lua) special. Only there: without effect lines
--  in racemap.txt nothing in this file does anything. Heights and places are seen from the start.
--
--    effect | turn      | object | seconds for one turn
--    effect | sway      | object | seconds there and back | degrees to each side
--    effect | orbit     | object | x | y | height of the middle | seconds for one round
--    effect | night     | height where it begins | height where it is complete | parts (may be left out)
--    effect | silence   | x | y | height | x | y | height | how far to each side | faded out after
--    effect | fireworks | x | y | height | width | effect of the game | size (the last two may be left out)
--
--  turn       every "view" of this object turns around its thinnest side, moved by the engine. Turn and orbit
--             follow the clock of the host, so they stand the same for everybody, no matter who joined when.
--  sway       the same, but only a little to the left and right around the upright axis.
--  orbit      every "view" of this object within 250 m of the middle circles around it, at its own height.
--  night      follows this player's own height, up and down. Parts: air, clouds, contrast.
--  silence    on the way from the first to the second place, everything but steps fades. All of it
--             returns when this player has the last milestone, or leaves the way.
--  fireworks  when anybody reaches the last milestone. Every PC sees that by itself. The lines go
--             off one after the other, in their order.
--
--  Each player's PC does this for its own picture and sound. What is changed belongs to the level
--  that is loaded, so it is gone with it. In the same level everything is put back.
-- ============================================================================
local Effects = {}

-- night
local AIR = 0.02                            -- what is left of the sky's light
local CLOUDS = { 0.035, 0.05, 0.07 }        -- and of the light on the clouds: moonlit blue-grey
local CLOUD_STEP = 0.05                     -- they are changed in larger steps, each one makes the light anew
local CONTRAST, COLOUR = 1.1, 0.9           -- of the whole picture
local NIGHT_PACE   = 0.7        -- largest change per second (1 = from day to night)
local NIGHT_STEP   = 0.01
-- sway
local AIM_AHEAD    = 0.5        -- seconds: the engine moves it there evenly, so it looks smooth
local LOOK_EVERY   = 0.5        -- seconds
-- turn, orbit
local CATCH_UP     = 0.9        -- of its own speed: so much faster or slower it may be to get in step. Below 1, or it would turn backwards
local SAME_RATE    = 0.02       -- smaller changes are not worth telling the engine
-- silence
local NEARLY_NONE  = 0.003      -- at none at all the engine may end a sound for good
local FADE_PACE    = 2          -- largest change per second when leaving the way
local FADER_TIME   = 0.1        -- seconds
local BELOW, ABOVE = 1500, 1000 -- still on the way this far under and over its floor
local STEPS        = "/AdvancedLocomotionV4/Audio/"
-- fireworks
local SPARKS, SPARKS_SIZE = "/Game/Realistic_Starter_VFX_Pack_Vol2/Particles/Sparks/P_Sparks_B.P_Sparks_B", 80
local AROUND       = { { 0, 0, 0 }, { 1, 0.1, 0.2 }, { -0.5, 0.8, 0.4 }, { -0.7, -0.7, 0 }, { 0.5, -0.8, 0.4 } }   -- shares of half the width; up: of the width
local UP           = 0.5
local WAVES, WAVE_EVERY = 2, 1            -- seconds
local BALL         = "/Engine/BasicShapes/Sphere.Sphere"
local GLOW, GLOW_COLOUR = "/Engine/EngineMaterials/Widget3DPassThrough_Opaque.Widget3DPassThrough_Opaque", "TintColorAndOpacity"
local BRIGHT       = { { 9, 0.4, 0.3 }, { 8, 4, 0.4 }, { 0.4, 7, 1 }, { 0.4, 1.4, 10 }, { 5, 0.5, 9 }, { 6, 6, 7 } }
local POOL, RAYS, LAMPS = 16, 12, 3         -- bursts at the same time; rays of each; lights that shine on the finish
local RISE, OPEN, CLIMB = 0.7, 1.9, 4000    -- seconds up, seconds open, how far up
local FINALE, SHOW = 6, 9.8              -- seconds after the finish: begin of the finale, end of everything
local LAMP, LAMP_FAR = 60000, 20000         -- candela, how far it shines
local LAMP_FROM    = 5500                   -- cm from the finish, towards the burst: so it lights those who stand there
local FRAME        = 16                     -- milliseconds, only while something flies
local LINE_AFTER, SHOT_AFTER, BURNS = 0.5, 0.15, 1.2
local NOT_BEFORE   = 3          -- seconds somebody must have been below the last milestone

local net
local plan = nil                -- { world, z = height of a standing player at the start, night, silence, fireworks }
local dark, knobs, volume, lookedAt, applied = 0, nil, nil, 0, 0
local share, muted, listenedAt, slowest = 1, {}, 0, 0
local swaying = {}              -- { actor, mover, yaw, seconds, degrees }
local turning = {}              -- { actor, mover, axis, rate, told, forward, right, up (as it was placed) }
local shots, below = {}, {}     -- what still has to go off; player id -> since when below the last milestone

local function valid(o) return net.valid(o) end
local function statics() return StaticFindObject("/Script/Engine.Default__GameplayStatics") end
local function nameOf(o) return o:GetFName():ToString() end
local function here(o) local w = o:GetWorld() return valid(w) and w:GetAddress() == plan.world end      -- not a leftover of another level
local function limit(v, low, high) return math.max(low, math.min(high, v)) end
local function spawn(world, class, at, before)
    local actor = statics():BeginDeferredActorSpawnFromClass(world, StaticFindObject(class), at, 1, nil)
    if not valid(actor) then error("the game refused to create " .. class) end
    before(actor)
    statics():FinishSpawningActor(actor, at)
    return actor
end
local function transform(x, y, z, size)
    return { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = x, Y = y, Z = z }, Scale3D = { X = size, Y = size, Z = size } }
end

-- ---------------------------------------------------------------------- list
-- One line of the map. Returns nil if it can't be read.
function Effects.read(words)
    local n = {}
    for i = 3, #words do n[#n + 1] = tonumber(words[i]) end
    local kind = words[2]
    if kind == "turn" and #words == 4 and #n == 1 and n[1] ~= 0 then return { kind = kind, mesh = words[3], seconds = n[1] }
    elseif kind == "sway" and #words == 5 and #n == 2 and n[1] > 0 then return { kind = kind, mesh = words[3], seconds = n[1], degrees = n[2] }
    elseif kind == "orbit" and #words == 7 and #n == 4 and n[4] ~= 0 then return { kind = kind, mesh = words[3], x = n[1], y = n[2], z = n[3], seconds = n[4] }
    elseif kind == "night" and (#words == 4 or #words == 5) and #n == 2 and n[2] > n[1] then return { kind = kind, from = n[1], full = n[2], parts = words[5] or "air,clouds,contrast" }
    elseif kind == "silence" and #words == 10 and #n == 8 then
        return { kind = kind, x = n[1], y = n[2], z = n[3], toX = n[4], toY = n[5], toZ = n[6], side = n[7], fade = math.max(n[8], 1) }
    elseif kind == "fireworks" and (#words == 6 and #n == 4 or #words == 8 and #n == 5) then
        return { kind = kind, x = n[1], y = n[2], z = n[3], width = n[4], effect = words[7] or SPARKS, size = n[5] or SPARKS_SIZE }
    end
end

-- --------------------------------------------------------------------- turn
local function vector(v) return { v.X, v.Y, v.Z } end
local function dot(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] end
-- How far it has turned since it was placed, in degrees, in the direction the engine counts
local function turned(t)
    if t.axis == "Roll" then local r = vector(t.actor:GetActorRightVector()) return math.deg(math.atan(-dot(r, t.up), dot(r, t.right))) end
    local f = vector(t.actor:GetActorForwardVector())
    return math.deg(math.atan(dot(f, t.axis == "Pitch" and t.up or t.right), dot(f, t.forward)))
end
-- course.lua, for an object that was just placed and can still move. For an orbit e.around is its middle in the world.
function Effects.turn(actor, bounds, size, e)
    local low, high, rate = bounds.Min, bounds.Max, { Pitch = 0, Yaw = 0, Roll = 0 }
    local x, y, z = high.X - low.X, high.Y - low.Y, high.Z - low.Z
    local axis = "Yaw"
    if e.kind == "turn" then
        if x < y and x < z then axis = "Roll" elseif y < z then axis = "Pitch" end
        rate[axis] = 360 / e.seconds
    end
    if e.kind == "orbit" then rate.Yaw = 360 / e.seconds end
    local mover = actor:AddComponentByClass(StaticFindObject("/Script/Engine.RotatingMovementComponent"), false, transform(0, 0, 0, 1), false)
    if not valid(mover) then error("the game refused to make it turn") end
    mover:SetUpdatedComponent(actor.StaticMeshComponent)
    mover.bRotationInLocalSpace = true
    mover.PivotTranslation = { X = (low.X + high.X) / 2 * size, Y = (low.Y + high.Y) / 2 * size, Z = (low.Z + high.Z) / 2 * size }
    if e.kind == "orbit" then
        -- seen from the object, which is already turned itself
        local l, turned = actor:K2_GetActorLocation(), math.rad(actor:K2_GetActorRotation().Yaw)
        local dx, dy = e.around.x - l.X, e.around.y - l.Y
        mover.PivotTranslation = { X = dx * math.cos(turned) + dy * math.sin(turned), Y = dy * math.cos(turned) - dx * math.sin(turned), Z = 0 }
    end
    mover.RotationRate = rate
    if e.kind ~= "sway" then
        turning[#turning + 1] = { actor = actor, mover = mover, axis = axis, rate = rate[axis], told = rate[axis],
            forward = vector(actor:GetActorForwardVector()), right = vector(actor:GetActorRightVector()), up = vector(actor:GetActorUpVector()) }
    end
    if e.kind == "sway" then swaying[#swaying + 1] = { actor = actor, mover = mover, yaw = actor:K2_GetActorRotation().Yaw, seconds = e.seconds, degrees = e.degrees } end
    net.log(string.format("effects: %s %ss (%s), once in %.0f s, sides %.0f %.0f %.0f", nameOf(actor), e.kind, axis, e.seconds, x * size, y * size, z * size))
end

-- Each PC built the map at another moment, so its objects would stay as far apart as the players joined. The engine
-- goes on turning them evenly, this only makes them a little faster or slower until they stand where the clock says.
local function turnTick()
    local pc = net.controller()
    local state = pc and pc:GetWorld().GameState
    if not state or not valid(state) then return end        -- not here yet right after joining
    local clock = state:GetServerWorldTimeSeconds()
    local all, fits, angle = 0, 0, 0
    for _, t in ipairs(plan.turn) do
        if valid(t.actor) and valid(t.mover) then
            local behind = (t.rate * clock - turned(t) + 180) % 360 - 180
            local most = CATCH_UP * math.abs(t.rate)
            local rate = t.rate + limit(behind / AIM_AHEAD, -most, most)
            if math.abs(rate - t.told) > SAME_RATE then
                local rates = { Pitch = 0, Yaw = 0, Roll = 0 }
                rates[t.axis], t.told = rate, rate
                t.mover.RotationRate = rates
            end
            all = all + 1
            if math.abs(behind) < 1 then fits, angle = fits + 1, turned(t) % 360 end
        end
    end
    if not plan.inStep and all > 0 and fits == all then
        plan.inStep = true
        net.log(string.format("effects: %d objects in step with the host, the last one turned %.1f at second %.1f", all, angle, clock))
    end
end

local function swayTick()
    for _, s in ipairs(plan.sway) do
        if valid(s.actor) and valid(s.mover) then
            local wanted = s.degrees * math.sin((os.clock() - plan.since + AIM_AHEAD) / s.seconds * 2 * math.pi)
            local now = (s.actor:K2_GetActorRotation().Yaw - s.yaw + 180) % 360 - 180
            s.mover.RotationRate = { Pitch = 0, Yaw = (wanted - now) / AIM_AHEAD, Roll = 0 }
        end
    end
end

-- -------------------------------------------------------------------- night
-- A knob is one value of the sky that can be turned down and back: what, object, read, write, factor.
local function rgb(c) return { c.R, c.G, c.B } end
local function colour(v) return { R = v[1], G = v[2], B = v[3], A = 1 } end

local function findAir(list)
    for _, part in ipairs(FindAllOf("SkyAtmosphereComponent") or {}) do
        if valid(part) and here(part) then
            list[#list + 1] = { what = "air", object = part, factor = AIR,
                read = function(o) return rgb(o.SkyLuminanceFactor) end,
                write = function(o, v) o:SetSkyLuminanceFactor(colour(v)) end }
        end
    end
end

-- How bright the sun makes the clouds, and nothing else. The engine only reads it when the light is made anew.
local function findClouds(list)
    for _, part in ipairs(FindAllOf("DirectionalLightComponent") or {}) do
        if valid(part) and here(part) and valid(part:GetOwner()) and nameOf(part:GetOwner()):find("Ultra_Dynamic_Sky", 1, true) and part:IsVisible() then
            list[#list + 1] = { what = "clouds", object = part, factor = CLOUDS, step = CLOUD_STEP,
                read = function(o) return rgb(o.CloudScatteredLuminanceScale) end,
                write = function(o, v)
                    o.CloudScatteredLuminanceScale = colour(v)
                    if o:IsVisible() then o:SetVisibility(false, false) o:SetVisibility(true, false) end
                end }
        end
    end
end

-- The colours of the sky's own material can't be used: the game sets them anew all the time.
local function findKnobs()
    local clock, list, names = os.clock(), {}, {}
    if plan.night.parts:find("air", 1, true) then net.try("night: air", function() findAir(list) end) end
    if plan.night.parts:find("clouds", 1, true) then net.try("night: clouds", function() findClouds(list) end) end
    for _, k in ipairs(list) do names[#names + 1] = k.what end
    net.log(string.format("night: found in %.0f ms: %s", (os.clock() - clock) * 1000, #names > 0 and table.concat(names, ", ") or "nothing"))
    return list
end

local function makeVolume(world)
    volume = spawn(world, "/Script/Engine.PostProcessVolume", transform(0, 0, 0, 1), function(v)
        v.bUnbound, v.BlendWeight, v.Priority = true, 0, 100
        local s = v.Settings
        s.bOverride_ColorContrast, s.bOverride_ColorSaturation = true, true
        s.ColorContrast = { X = CONTRAST, Y = CONTRAST, Z = CONTRAST, W = 1 }
        s.ColorSaturation = { X = COLOUR, Y = COLOUR, Z = COLOUR, W = 1 }
    end)
end

-- Turns everything: 0 = exactly as the game had it, 1 = night. What fails once is left alone.
local function setDark(amount)
    for i = #knobs, 1, -1 do
        local k = knobs[i]
        local done = valid(k.object) and net.try("night: " .. k.what, function()
            if k.step and k.at and amount > 0 and amount < 1 and math.abs(amount - k.at) < k.step then return true end
            k.at = amount
            k.was = k.was or k.read(k.object)
            k.wrote = {}
            for j, v in ipairs(k.was) do k.wrote[j] = v * (1 + ((type(k.factor) == "table" and k.factor[j] or k.factor) - 1) * amount) end
            k.write(k.object, k.wrote)
            if amount == 0 then k.was, k.wrote = nil, nil end
            return true
        end)
        if not done then table.remove(knobs, i) end
    end
    if volume and valid(volume) then volume.BlendWeight = amount end
    applied = amount
end

-- If the game sets a value itself all the time, both would take turns and the sky would flicker.
local function dropContested()
    for i = #knobs, 1, -1 do
        local k = knobs[i]
        local same = valid(k.object) and net.try("night: " .. k.what, function()
            if not k.wrote then return true end
            for j, v in ipairs(k.read(k.object)) do if math.abs(v - k.wrote[j]) > 0.001 + math.abs(k.wrote[j]) * 0.01 then return false end end
            return true
        end)
        if not same then
            net.log("night: the game sets this itself, left alone: " .. k.what)
            table.remove(knobs, i)
        end
    end
end

local function nightTick(z, dt)
    local n, clock = plan.night, os.clock()
    local t = limit((z - n.from) / (n.full - n.from), 0, 1)
    local wanted = t * t * (3 - 2 * t)
    if wanted == dark and applied == dark and dark == 0 then return end
    if not knobs then knobs = findKnobs() end
    if applied > 0 and clock - lookedAt > LOOK_EVERY then
        lookedAt = clock
        dropContested()
    end
    local before = dark
    dark = dark + limit(wanted - dark, -NIGHT_PACE * dt, NIGHT_PACE * dt)
    if before == 0 and dark > 0 then net.log("night: begins") end
    if math.abs(dark - applied) >= NIGHT_STEP or dark ~= applied and (dark == 0 or dark == 1) then
        setDark(dark)
        if dark == 0 then net.log("night: over, the sky is as before") elseif dark == 1 then net.log("night: complete") end
    end
end

-- ------------------------------------------------------------------ silence
local function listen()
    local clock, names = os.clock(), {}
    for _, part in ipairs(FindAllOf("AudioComponent") or {}) do
        if valid(part) and not muted[part:GetAddress()] and here(part) and part:IsActive() and valid(part.Sound)
           and not part.Sound:GetFullName():find(STEPS, 1, true) then
            muted[part:GetAddress()] = { part = part, was = part.VolumeMultiplier }
            names[#names + 1] = nameOf(part.Sound)
        end
    end
    slowest = math.max(slowest, (os.clock() - clock) * 1000)
    if #names > 0 then net.log("silence: fades " .. table.concat(names, ", ")) end
end

local function setVolume(to)
    for key, m in pairs(muted) do
        local done = valid(m.part) and net.try("silence", function()
            local now = m.part.VolumeMultiplier
            -- The weather sets its wind and rain anew all the time. Those have a second fader, which only we use.
            if m.wrote and math.abs(now - m.wrote) > 0.0001 then m.fader = true end
            if m.fader then
                m.part:AdjustVolume(FADER_TIME, math.max(to, NEARLY_NONE), 0)
                return true
            end
            m.wrote = to == 1 and m.was or m.was * math.max(to, NEARLY_NONE)
            m.part:SetVolumeMultiplier(m.wrote)
            m.wrote = m.part.VolumeMultiplier
            return true
        end)
        if not done then muted[key] = nil end
    end
    if to == 1 then muted = {} end
    share = to
end

-- How loud it should be at this place: 1 beside the way, 0 on it.
local function loudness(l)
    local s = plan.silence
    local dx, dy = s.toX - s.x, s.toY - s.y
    local long = math.sqrt(dx * dx + dy * dy)
    local x, y = l.X - s.x, l.Y - s.y
    local along, aside = (x * dx + y * dy) / long, math.abs(x * dy - y * dx) / long
    if along < 0 or along > long + s.side or aside > s.side then return 1 end
    local up = l.Z - (s.z + (s.toZ - s.z) * limit(along / long, 0, 1))
    if up < -BELOW or up > ABOVE then return 1 end
    return 1 - limit(along / s.fade, 0, 1)
end

local function silenceTick(me, finished, dt)
    local wanted = finished and 1 or loudness(me.pawn:K2_GetActorLocation())
    if wanted == 1 and share == 1 then return end
    local clock = os.clock()
    if share == 1 then net.log("silence: begins") listenedAt, slowest = 0, 0 end
    if wanted < 1 and clock - listenedAt > LOOK_EVERY then
        listenedAt = clock
        listen()
        if share < 1 then setVolume(share) end      -- at 1 the list would be emptied again
    end
    local to = finished and 1 or share + limit(wanted - share, -FADE_PACE * dt, FADE_PACE * dt)
    if to ~= share then
        setVolume(to)
        if to == 1 then net.log(string.format("silence: over, %s. Longest look for sounds %.1f ms", finished and "the finish" or "left the way", slowest)) end
    end
end

-- ---------------------------------------------------------------- fireworks
-- Everything is made when the map is built, so nothing has to load when somebody arrives.
local function prepare(world, f)
    local effect = StaticFindObject(f.effect)
    if not valid(effect) then effect = LoadAsset(f.effect) end
    if not valid(effect) then error("the game has no " .. f.effect) end
    if nameOf(effect:GetClass()) ~= "ParticleSystem" then error("can't be used for fireworks: " .. f.effect .. " is a " .. nameOf(effect:GetClass())) end
    f.parts = {}
    for i, a in ipairs(AROUND) do
        local at = transform(f.x + a[1] * f.width / 2, f.y + a[2] * f.width / 2, f.z + a[3] * UP * f.width, f.size)
        local actor = spawn(world, "/Script/Engine.Emitter", at, function(e)
            e:SetReplicates(false)              -- every PC has its own
            e.ParticleSystemComponent.bAutoActivate = false
            e.ParticleSystemComponent:SetTemplate(effect)
        end)
        f.parts[i] = actor.ParticleSystemComponent
        f.parts[i]:Deactivate()
    end
end

-- A burst: glowing rays around an empty middle. Made small it is the rocket, growing it flies apart. So there is
-- one object to move for each burst, not one for each ray. All are made with the map and hidden until needed.
local bursts, lamps, queue, flying = {}, {}, {}, false
local function load(path)
    local o = StaticFindObject(path)
    if not valid(o) then o = LoadAsset(path) end
    if not valid(o) then error("the game has no " .. path) end
    return o
end
local function makeBursts(world, f)
    local clock, ball, glow = os.clock(), load(BALL), load(GLOW)
    local class = StaticFindObject("/Script/Engine.StaticMeshComponent")
    for i = 1, POOL do
        local actor = spawn(world, "/Script/Engine.StaticMeshActor", transform(f.x, f.y, f.z, 1), function(a)
            a:SetReplicates(false)
            a.StaticMeshComponent:SetMobility(2)
        end)
        actor:SetActorHiddenInGame(true)
        local own
        for r = 1, RAYS do
            -- evenly over a ball
            local z = 1 - (r - 0.5) * 2 / RAYS
            local x, y = math.sqrt(1 - z * z) * math.cos(r * 2.4), math.sqrt(1 - z * z) * math.sin(r * 2.4)
            local long = math.sqrt(z * z + y * y + (1 + x) ^ 2)
            local ray = actor:AddComponentByClass(class, false, { Rotation = { X = 0, Y = -z / long, Z = y / long, W = (1 + x) / long },
                Translation = { X = x * 100, Y = y * 100, Z = z * 100 }, Scale3D = { X = 0.6, Y = 0.04, Z = 0.04 } }, false)
            if not valid(ray) then error("the game refused to create a ray") end
            ray:SetCollisionProfileName(FName("NoCollision"), true)
            ray:SetCastShadow(false)
            ray:SetStaticMesh(ball)
            if own then ray:SetMaterial(0, own) else own = ray:CreateDynamicMaterialInstance(0, glow, FName("None")) end
            if not valid(own) then error("the game refused to create a colour") end
        end
        bursts[i] = { actor = actor, colour = own }
    end
    for i = 1, LAMPS do
        local actor = spawn(world, "/Script/Engine.PointLight", transform(f.x, f.y, f.z, 1), function(a)
            a:SetReplicates(false)
            a.PointLightComponent:SetMobility(2)
        end)
        local lamp = actor.PointLightComponent
        lamp:SetCastShadows(false)
        lamp:SetIntensityUnits(1)
        lamp:SetAttenuationRadius(LAMP_FAR)
        lamp:SetVisibility(false, false)
        lamps[i] = { actor = actor, lamp = lamp }
    end
    net.log(string.format("fireworks: %d bursts made in %.0f ms", POOL, (os.clock() - clock) * 1000))
end

local function rest(b) b.show = nil b.actor:SetActorHiddenInGame(true) if b.lamp then b.lamp.lamp:SetVisibility(false, false) b.lamp = nil end end

local function start(q, now)
    for _, b in ipairs(bursts) do
        if not b.show and valid(b.actor) and valid(b.colour) then
            b.show, b.from = q, now
            b.actor:SetActorHiddenInGame(false)
            return
        end
    end
    net.log("fireworks: a burst is missing, all are in use")
end

local function fly(b, now)
    local q, t = b.show, now - b.from
    if not valid(b.actor) or not valid(b.colour) then b.show = nil return end
    if t > RISE + OPEN then rest(b) return end
    local size, z, light = q.radius / 130, q.z, 1
    if t < RISE then
        local left = 1 - t / RISE
        size, z = size * 0.04, z - CLIMB * left * left
    else
        local o = (t - RISE) / OPEN
        if q.first and not b.lamp then
            b.lamp = lamps[q.number % LAMPS + 1]
            for _, other in ipairs(bursts) do if other ~= b and other.lamp == b.lamp then other.lamp = nil end end
            local list = net.milestones()
            local goal = list[#list]
            local dx, dy, dz = q.x - goal.x, q.y - goal.y, q.z - goal.z
            local near = math.min(1, LAMP_FROM / math.max(math.sqrt(dx * dx + dy * dy + dz * dz), 1))
            b.lamp.actor:K2_SetActorLocation({ X = goal.x + dx * near, Y = goal.y + dy * near, Z = goal.z + dz * near }, false, {}, true)
            local c = q.colour
            local most = math.max(c[1], c[2], c[3])
            b.lamp.lamp:SetLightColor({ R = c[1] / most, G = c[2] / most, B = c[3] / most, A = 1 }, false)
            b.lamp.lamp:SetVisibility(true, false)
            q.first = false
        end
        size, z, light = size * math.max(1 - (1 - o) ^ 3, 0.04), z - q.radius * 0.25 * o * o, (1 - o) ^ 1.5
        if b.lamp then b.lamp.lamp:SetIntensity(LAMP * (1 - o) ^ 3) end
    end
    local turn = q.number * 0.7
    b.actor:K2_SetActorTransform({ Rotation = { X = 0, Y = 0, Z = math.sin(turn), W = math.cos(turn) }, Translation = { X = q.x, Y = q.y, Z = z }, Scale3D = { X = size, Y = size, Z = size } }, false, {}, true)
    b.colour:SetVectorParameterValue(FName(GLOW_COLOUR), { R = q.colour[1] * light, G = q.colour[2] * light, B = q.colour[3] * light, A = 1 })
end

local function frame(mine)
    -- back in the menu everything it was made of is gone
    if plan ~= mine or net.state() == "idle" then flying, queue = false, {} return end
    local more = net.try("fireworks", function()
        local now, any = os.clock(), #queue > 0
        while queue[1] and queue[1].at <= now do start(table.remove(queue, 1), now) end
        for _, b in ipairs(bursts) do if b.show then any = true fly(b, now) end end
        return any
    end)
    if more then ExecuteInGameThreadWithDelay(FRAME, function() frame(mine) end) return end
    flying = false
    net.try("fireworks", function() for _, b in ipairs(bursts) do if b.show and valid(b.actor) then rest(b) end end end)
    net.log("fireworks: over")
end

-- One after the other, then faster, then all at once. The lower lines, for those still climbing, get a part of them.
local function program(now)
    queue = {}
    local function add(number, at, size, others)
        for line, f in ipairs(plan.fireworks) do
            -- of the lower lines one at a time, in turns: each burst costs
            if line == 1 or others and number // 2 % (#plan.fireworks - 1) == line - 2 then
                local way, far = number * 2.4 + line, f.width / 2 * (0.35 + 0.65 * (number * 0.618 % 1))
                local radius = size * f.width / 2
                queue[#queue + 1] = { at = now + at + (line - 1) * 0.2, number = number, colour = BRIGHT[(number + line) % #BRIGHT + 1], radius = radius, first = line == 1,
                    x = f.x + far * math.cos(way), y = f.y + far * math.sin(way), z = f.z + radius * 0.5 + f.width * 0.4 * (number * 0.382 % 1) }
            end
        end
    end
    for i = 0, 3 do add(i, i * 0.7, 0.5, i % 2 == 0) end
    for i = 0, 4 do add(4 + i, 2.9 + i * 0.4, 0.6, i % 2 == 0) end
    for i = 0, 6 do add(10 + i, FINALE + i * 0.13, 0.9, i % 2 == 0) end
    table.sort(queue, function(a, b) return a.at < b.at end)
    if not flying and #bursts > 0 then flying = true local mine = plan ExecuteInGameThreadWithDelay(FRAME, function() frame(mine) end) end
end

local function launch()
    local now = os.clock() + FINALE
    program(os.clock())
    shots = {}
    for wave = 0, WAVES - 1 do
        for line, f in ipairs(plan.fireworks) do
            for i, part in ipairs(f.parts or {}) do
                local at = now + wave * WAVE_EVERY + (line - 1) * LINE_AFTER + (i - 1) * SHOT_AFTER
                shots[#shots + 1] = { at = at, part = part, on = true }
                shots[#shots + 1] = { at = at + BURNS, part = part, on = false }
            end
        end
    end
    table.sort(shots, function(a, b) return a.at < b.at end)
    net.log("fireworks: " .. #queue .. " bursts and " .. #shots // 2 .. " sparks")
end

local function fireworksTick(list, last)
    local clock = os.clock()
    for _, p in ipairs(list) do
        if p.milestone ~= last then below[p.id] = below[p.id] or clock
        else
            local since = below[p.id]
            below[p.id] = nil
            if since and clock - since > NOT_BEFORE then launch() end
        end
    end
    while shots[1] and shots[1].at <= clock do
        local s = table.remove(shots, 1)
        if valid(s.part) then if s.on then s.part:Activate(true) else s.part:Deactivate() end end
    end
end

-- A new race begins during the show: it belongs to the one before. frame() ends by itself when nothing is left.
local function stopShow()
    for _, s in ipairs(shots) do if valid(s.part) then s.part:Deactivate() end end
    for _, b in ipairs(bursts) do if b.show and valid(b.actor) then rest(b) end end
    shots, queue = {}, {}
end

-- ------------------------------------------------------------- used by the others
-- course.lua, when the map stands: the level, its zero point, height of a standing player at the start, the lines
function Effects.begin(world, origin, startZ, list)
    Effects.finish()
    if #list == 0 then swaying, turning = {}, {} return end
    local p = { world = world:GetAddress(), z = startZ, fireworks = {}, sway = swaying, turn = turning, since = os.clock() }
    swaying, turning = {}, {}
    plan, bursts, lamps, queue = p, {}, {}, {}
    for _, e in ipairs(list) do
        net.try("effect " .. e.kind, function()
            if e.kind == "night" then
                p.night = e
                if e.parts:find("contrast", 1, true) then makeVolume(world) end
            elseif e.kind == "silence" then
                p.silence = { x = origin.x + e.x, y = origin.y + e.y, z = startZ + e.z, toX = origin.x + e.toX, toY = origin.y + e.toY, toZ = startZ + e.toZ, side = e.side, fade = e.fade }
            elseif e.kind == "fireworks" then
                local f = { x = origin.x + e.x, y = origin.y + e.y, z = origin.z + e.z, width = e.width, effect = e.effect, size = e.size }
                p.fireworks[#p.fireworks + 1] = f
                if #p.fireworks == 1 then net.try("fireworks: bursts", function() makeBursts(world, f) end) end
                prepare(world, f)
            end
        end)
    end
    net.log(string.format("effects: night %s, silence %s, fireworks %d", p.night and "yes" or "no", p.silence and "yes" or "no", #p.fireworks))
end

-- Seconds from a finish until the last light is out, 0 without fireworks.
function Effects.fireworksLast()
    if not plan or #plan.fireworks == 0 then return 0 end
    return SHOW
end

-- race.lua on every PC, when a countdown begins. Night and silence need nothing: they follow the player.
function Effects.endShow()
    if plan then below = {} net.try("ending the fireworks", stopShow) end
end

-- Puts everything back, if the level is still the same one. In another level the old things are gone.
function Effects.finish()
    if not plan then return end
    net.try("ending the effects", function()
        local pc = net.controller()
        if not pc or pc:GetWorld():GetAddress() ~= plan.world then return end
        if knobs then setDark(0) end
        setVolume(1)
        stopShow()
    end)
    plan, knobs, volume, dark, applied, share, muted, shots, below = nil, nil, nil, 0, 0, 1, {}, {}, {}
    bursts, lamps, queue = {}, {}, {}
end

-- For every new player list.
function Effects.tick(_, _, list, me, dt)
    if not plan then return end
    local last = #net.milestones()
    if #plan.sway > 0 then net.try("sway", swayTick) end
    if #plan.turn > 0 then net.try("turning in step", turnTick) end
    if plan.night then net.try("night", function() nightTick(me.z - plan.z, dt) end) end
    if plan.silence then net.try("silence", function() silenceTick(me, me.milestone == last, dt) end) end
    if #plan.fireworks > 0 then net.try("fireworks", function() fireworksTick(list, last) end) end
end

Effects.reset = Effects.finish
function Effects.start(api) net = api end

return Effects
