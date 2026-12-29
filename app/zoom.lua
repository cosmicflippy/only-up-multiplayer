-- ============================================================================
--  Zooming in and out with the mouse wheel, and a camera that trails less.
--
--  The game's camera keeps a distance for every way of moving (running, crouching,
--  climbing, falling...) and blends between them. This scales those distances, so the
--  camera still moves smoothly and still stays in front of walls. It only concerns this
--  player's own camera. The chosen zoom is remembered.
--
--  The camera also keeps a speed for following the character and the mouse. Those are
--  raised, because the original ones feel sluggish. How the character moves is untouched.
-- ============================================================================
local Zoom = {}

local TICK_MS  = 16
local STEP     = 1.12       -- one notch of the wheel
local CLOSEST, FARTHEST = -8, 8     -- notches from the game's own distance: 0.4x to 2.5x
local SMOOTH   = 0.12       -- seconds
local SAVE_AFTER = 1        -- seconds after the last notch
local NODES    = 35         -- AnimGraphNode_ModifyCurve, _1 ... _35 hold the distances
local BACK, SIDE = "CameraOffset_X", "CameraOffset_Y"
local TURNING, FOLLOWING = "RotationLagSpeed", "^PivotLagSpeed_"
local LOOK_EVERY = 1        -- seconds
local FASTER = 2.5          -- times the original speed, for both

local CONTROLLER = "/Game/AdvancedLocomotionV4/Blueprints/CharacterLogic/ALS_Player_Controller.ALS_Player_Controller_C"
local WHEEL = {
    { event = CONTROLLER .. ":InpActEvt_CycleOverlayUp_K2Node_InputActionEvent_3", by = -1 },
    { event = CONTROLLER .. ":InpActEvt_CycleOverlayDown_K2Node_InputActionEvent_2", by = 1 },
}

local net
local level = 0             -- chosen, in notches
local scale = 1             -- what the camera has now
local places = nil          -- the game's own values: { node, index, value, side }
local speeds = {}           -- the same for the following speeds
local applied = nil         -- { camera address, scale }
local listening = {}        -- event -> address of the function that is watched
local mapped = false
local changedAt, last = nil, nil
local lookedAt = -LOOK_EVERY

local function turn(by)
    if net.stopped() then return end
    local new = math.max(CLOSEST, math.min(FARTHEST, level + by))
    if new ~= level then level, changedAt = new, os.clock() end
end

-- The game has functions for both directions, but only connected scrolling up.
local function connectScrollDown()
    if mapped then return end
    mapped = true
    StaticFindObject("/Script/Engine.Default__InputSettings"):AddActionMapping({
        ActionName = FName("CycleOverlayDown"), bShift = false, bCtrl = false, bAlt = false, bCmd = false,
        Key = { KeyName = FName("MouseScrollDown") },
    }, true)
end

-- The functions can be loaded anew with a level.
local function listen()
    for _, w in ipairs(WHEEL) do
        local f = StaticFindObject(w.event)
        if net.valid(f) and listening[w.event] ~= f:GetAddress() then
            listening[w.event] = f:GetAddress()
            RegisterHook(w.event, function() net.try("mouse wheel", function() turn(w.by) end) end)
        end
    end
end

local function nodeName(i) return "AnimGraphNode_ModifyCurve" .. (i == 0 and "" or "_" .. i) end

local function readPlaces(camera)
    local found = {}
    for i = 0, NODES do
        local node = camera[nodeName(i)]
        local names, values = node.CurveNames, node.CurveValues
        for k = 1, #values do
            local name = names[k]:ToString()
            -- Values of 1 and -1 are not distances: they choose the shoulder.
            if name == TURNING or name:find(FOLLOWING) then speeds[#speeds + 1] = { node = nodeName(i), index = k, value = values[k] } end
            if (name == BACK or name == SIDE) and math.abs(values[k]) > 1 then
                found[#found + 1] = { node = nodeName(i), index = k, value = values[k], side = name == SIDE }
            end
        end
    end
    if #found == 0 then error("the camera's distances were not found") end
    places = found
    net.log("camera ready: " .. #found .. " distances, " .. #speeds .. " speeds")
end

local function apply(camera)
    if not applied or applied.camera ~= camera:GetAddress() then
        for _, s in ipairs(speeds) do camera[s.node].CurveValues[s.index] = s.value * FASTER end
    end
    for _, p in ipairs(places) do
        local by = p.side and math.min(scale, 1) or scale    -- close up, the character moves to the middle
        camera[p.node].CurveValues[p.index] = p.value * by
    end
    applied = { camera = camera:GetAddress(), scale = scale }
end

local function tick()
    local pc = net.controller()
    if not pc or not net.valid(pc.Pawn) or not pc:GetFullName():find("^ALS_Player_Controller_C") then last = nil return end
    local manager = pc.PlayerCameraManager
    if not net.valid(manager) or not net.valid(manager.CameraBehavior) then return end
    local camera = manager.CameraBehavior:GetAnimInstance()
    if not net.valid(camera) then return end
    if not places then
        net.try("camera distances", function() readPlaces(camera) end)
        places = places or {}           -- reported once; the camera then stays as it is
    end
    local now = os.clock()
    if now - lookedAt > LOOK_EVERY then
        lookedAt = now
        net.try("scrolling down", connectScrollDown)
        listen()
    end
    local passed = last and math.min(now - last, 0.1) or 0
    last = now
    local goal = STEP ^ level
    scale = scale + (goal - scale) * (1 - math.exp(-passed / SMOOTH))
    if math.abs(goal - scale) < 0.001 then scale = goal end
    if not applied or applied.camera ~= camera:GetAddress() or applied.scale ~= scale then apply(camera) end
    if changedAt and now - changedAt > SAVE_AFTER then changedAt = nil net.keep(level) end
end

function Zoom.start(api)
    net = api
    level = math.max(CLOSEST, math.min(FARTHEST, math.floor(net.saved() or 0)))
    scale = STEP ^ level
    LoopInGameThreadWithDelay(TICK_MS, function() net.try("zoom", tick) end)
end

return Zoom
