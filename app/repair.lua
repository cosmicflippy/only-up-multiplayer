-- ============================================================================
--  Repairs another player's character when it has come apart on this PC.
--
--  A character can go limp ("ragdoll"). Its own player gets it up again, but the copy on
--  another PC then stays limp for good: the body is left behind somewhere, so it can't be
--  seen or watched, and the invisible rest passes through rides without starting them.
--  Only the copy is touched here. The cause is written to the log.
-- ============================================================================
local Repair = {}

local LOOK_EVERY = 0.25     -- seconds
local LIMP       = 4        -- the game's MovementState for it
local APART      = 400      -- body this far from the character...
local APART_FOR  = 0.75     -- ...for this many seconds
local AGAIN      = 2        -- seconds between repairs
local GROUND, AIR, WALKING, FALLING = 1, 2, 1, 3
local SOLID, NOTHING = 3, 0
local BLUEPRINT, SINGLE = 0, 1      -- ways to animate; switching starts it afresh

local net
local copies = {}           -- pawn address -> { apart, at, times }
local lookedAt = 0

local function valid(o) return net.valid(o) end

-- Distance between the visible body and the character, or nil when it is not even a number.
local function gap(pawn)
    local a, b = pawn:K2_GetActorLocation(), pawn.Mesh:GetSocketLocation(FName("pelvis"))
    local d = math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
    return d == d and d < math.huge and d or nil
end

local function repair(pawn, limp)
    local mesh, move = pawn.Mesh, pawn.CharacterMovement
    if limp then
        pawn:RagdollEnd()
        mesh:SetAllBodiesSimulatePhysics(false)
    else
        -- The pose itself is broken, so the animation starts afresh.
        mesh:SetAnimationMode(SINGLE)
        mesh:SetAnimationMode(BLUEPRINT)
        pawn.MainAnimInstance = mesh:GetAnimInstance()
    end
    mesh:SetCollisionEnabled(NOTHING)
    pawn.CapsuleComponent:SetCollisionEnabled(SOLID)
    local walks = pawn.ReplicatedMovementMode == WALKING
    move:SetMovementMode(walks and WALKING or FALLING, 0)
    pawn.MovementState = walks and GROUND or AIR
end

-- For every new player list.
function Repair.tick(_, _, list)
    local clock = os.clock()
    if clock - lookedAt < LOOK_EVERY then return end
    lookedAt = clock
    local seen = {}
    for _, p in ipairs(list) do
        if not p.mine and valid(p.pawn.Mesh) then
            local key = p.pawn:GetAddress()
            local c = copies[key] or { at = -AGAIN, times = 0 }
            seen[key] = c
            local d = gap(p.pawn)
            local limp = p.pawn.MovementState == LIMP or p.pawn.Mesh:IsAnySimulatingPhysics()
            local apart = not d or d > APART
            c.apart = apart and (c.apart or clock) or nil
            if (limp or c.apart and clock - c.apart > APART_FOR) and clock - c.at > AGAIN then
                c.at, c.times, c.apart = clock, c.times + 1, nil
                net.log(string.format("another player's character came apart (%s, body %s away, state %s, factor %.4f), repair %d",
                    limp and "limp" or "pose", d and string.format("%.0f m", d / 100) or "nowhere", tostring(p.pawn.MovementState), p.pawn.CustomTimeDilation, c.times))
                repair(p.pawn, limp)
            end
        end
    end
    copies = seen
end

function Repair.reset() copies = {} end
function Repair.start(api) net = api end

return Repair
