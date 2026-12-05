--@name ACVD autonomous mech - experimental Starfall base
--@author E2 original: Naki; autonomous Starfall adaptation
--@shared

--[[
Autonomous mech base for StarfallEx + Wiremod. SAVE A DUPLICATE FIRST.
https://thegrb93.github.io/StarfallEx/
https://github.com/thegrb93/StarfallEx/tree/master/lua/starfall

1. Wire a separate physics prop to Base using Wire's Create Entity output.
   Leave Enable disconnected for autostart. Enable=0 or Disable=1 stops it.
   Base must not be parented or welded to the world. The controller freezes it
   and moves it kinematically; it is not a free physics simulation.
2. Set the NORMAL input EditMode=1 with a Wire toggle to pause movement,
   rotation, animation, recovery and firing. You can reposition Base with the
   physgun; releasing it freezes it in place. Set EditMode=0 to resume.
   Disable=1 completely shuts down and restores Base's original frozen state.
3. The mech follows at a flank, switches sides, avoids nearby obstacles, and
   attempts collision-checked recovery or teleportation when stuck or far away.
   If a nearby owner is on another level it can attempt a short, bounded flight;
   a blocked ceiling or missing landing surface can prevent reaching the owner.
   This is local avoidance, not navmesh; a blocked map may prevent recovery.
4. Hold X to raise the guns and aim at the owner's crosshair. Client input
   permission is required. FireCommand=1 is a Wire alternative. Connect Fire,
   FireLeft and/or FireRight to external weapons; the chip creates no bullets.
   The aim trace ignores props and vehicles, but still hits the map and actors.
   The separate owner-safety trace is approximate and does not guarantee safety.
5. Pelvis, Torso, LHip, RHip, LThigh, RThigh, LFoot, RFoot, GunLeft and
   GunRight are optional ENTITY inputs for separate props. Configure while
   disabled. Their original parents are restored on shutdown, without original
   bone/attachment bindings. Model offsets and orientation may need adjustment.
   Bone* ENTITY outputs expose joints; only separate markers are visible.
   HideBones=1 hides markers. The gun bone's forward direction is +X.
6. Requires 30 holograms and permissions wire.setInputs, wire.setOutputs,
   wire.getInputs, hologram.create, hologram.setRenderProperty,
   entities.setParent, entities.enableMotion, entities.setPos,
   entities.setAngles and entities.setVelocity. See the Status output for errors.
]]

local C = {
    offset = Vector(0, 0, -25),
    height = 100, standHeight = (100 + 4) * 1.1,
    legWidth = 45, stanceWidth = 70, kneeForward = 15,
    thigh = 60, shin = 50, footGroundOffset = 10,
    hipForward = 0, hipHeight = 8, hipSide = 0,
    kneeOffset = 0, footOffset = 0,
    armLength = 52, armReach = 100, armRestPitch = 25, armShoulderLiftForward = 14,
    torsoOffset = Vector(0, 0, 30),
    torsoPitchUp = 25, torsoPitchDown = 30, torsoYawLimit = 75, torsoTurnSpeed = 220,
    sideDistance = 300, sideBack = 65,
    positionStop = 28, positionResume = 48, keepAway = 185,
    sideSwitchMin = 11, sideSwitchMax = 16, sideSwitchRetry = 3,
    formationTurnSpeed = 55, formationStableDelay = 2.5, nearEnter = 500, nearExit = 700,
    maxSpeed = 250, acceleration = 170, deceleration = 500, directionSmooth = 7,
    turnSpeed = 240, forwardYawOffset = 0, -- change if model forward is not +X
    avoidProbe = 90, avoidLock = 0.7, navInterval = 0.12, sideSwitchBlocked = 3,
    recoveryDelay = 6, progressDistance = 20, progressGoalChange = 160,
    groundProbe = 450, maxStep = 22, maxSlope = 0.70,
    glideTrail = 7, glideSway = 2.5, legLean = 7,
    glideSmooth = 6, footDropSpeed = 140, footProbeInterval = 0.075,
    legPoseInterval = 0.04, armPoseInterval = 0.04,
    flightStartHeight = 65, flightMaxRise = 350, flightRadius = 700,
    flightVerticalSpeed = 100, flightHorizontalSpeed = 140,
    filterInterval = 0.75, stillTimeout = 3, stillDistance = 10,
    boneMarkerSize = 6,
    teleportDistance = 2200, teleportRadius = 340, teleportRetry = 2,
    armRaiseTime = 0.45, aimRange = 16000, muzzleOwnerSafety = true,
}

if CLIENT then
    if player() ~= owner() then return end
    setupPermissionRequest({"input"}, "Allow the X key to fire the mech", true)
    timer.create("mech_fire_key", 0.1, 0, function()
        local down = hasPermission("input") and input.isKeyDown(KEY.X)
        net.start("mech_fire")
        net.writeBool(down and true or false)
        net.send()
    end)
    return
end

wire.adjustInputs(
    {"Enable", "Disable", "FireCommand", "HideBones", "Base", "Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight", "Torso", "EditMode"},
    {"NORMAL", "NORMAL", "NORMAL", "NORMAL", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "NORMAL"}
)
wire.adjustOutputs(
    {"Active", "Grounded", "Moving", "Fire", "FireLeft", "FireRight", "Aimed", "Teleported", "AimPos", "TargetPos", "Status",
     "BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot", "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight",
     "BoneLShoulder", "BoneLElbow", "BoneRShoulder", "BoneRElbow", "BoneTorso", "Editing"},
    {"NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "VECTOR", "VECTOR", "STRING",
     "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY",
     "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "NORMAL"}
)

local keyDown, keyTime = false, -100
net.receive("mech_fire", function(_, sender)
    if sender ~= owner() then return end
    keyDown = net.readBool()
    keyTime = timer.curtime()
end)

local rig, failed, failedUntil, wasEnabled = nil, false, 0, false
local updateStage, nextUpdateAttempt = "startup", 0
local function errorText(err)
    -- Starfall pcall may return a sanitized SFError table rather than a string.
    if type(err) == "table" then
        err = err.message or err.msg or "unknown Starfall error"
    end
    return string.sub(string.gsub(tostring(err), "[^%w%p ]", "?"), 1, 220)
end
local clamp, deg = math.clamp, math.deg
local function valid(e) return e ~= nil and e:isValid() end
local function horiz(v) return Vector(v.x, v.y, 0) end
local function norm(v)
    if v:getLength() < 0.001 then return Vector(0, 0, 0) end
    return v:getNormalized()
end
local lastStatus = nil
local function setStatus(s)
    if s ~= lastStatus then
        lastStatus = s
        wire.ports.Status = s
    end
end
local boneNames = {"BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot",
    "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight",
    "BoneLShoulder", "BoneLElbow", "BoneRShoulder", "BoneRElbow", "BoneTorso"}
local function clearBoneOutputs()
    for _, name in ipairs(boneNames) do wire.ports[name] = entity(-1) end
end
-- Wire TriggerOutput checks CPU and can run other chips. Do not re-trigger
-- unchanged values at the higher animation tick rate.
local outputCache, vectorOutputCache = {}, {}
local function setNormal(name, value)
    if outputCache[name] == value then return end
    wire.ports[name] = value
    outputCache[name] = value
end
local function setVector(name, value)
    local old = vectorOutputCache[name]
    if old and math.abs(value.x - old.x) < 0.01 and math.abs(value.y - old.y) < 0.01
        and math.abs(value.z - old.z) < 0.01 then return end
    wire.ports[name] = value
    vectorOutputCache[name] = Vector(value.x, value.y, value.z)
end
local function stopOutputs(editing)
    setNormal("Active", editing and 1 or 0)
    setNormal("Grounded", 0)
    setNormal("Moving", 0)
    setNormal("Fire", 0)
    setNormal("FireLeft", 0)
    setNormal("FireRight", 0)
    setNormal("Aimed", 0)
    setNormal("Teleported", 0)
    setNormal("Editing", editing and 1 or 0)
end

-- Keep world position when detaching; original parent is restored if still valid.
local function cleanup()
    if not rig then return end
    clearBoneOutputs()
    for i = #rig.saved, 1, -1 do
        local entry = rig.saved[i]
        if valid(entry.ent) then
            local e = entry.ent
            local parent = valid(entry.parent) and entry.parent or nil
            -- A revoked permission should not prevent cleanup of the other parts.
            pcall(function()
                e:setParent(parent)
            end)
        end
    end
    for i = #rig.holos, 1, -1 do
        local h = rig.holos[i]
        if valid(h) then pcall(function() h:remove() end) end
    end
    local b = rig.parts.Base
    if rig.baseManaged and valid(b) and b:isValidPhys() and not b:isPlayerHolding() then
        pcall(function() b:setFrozen(rig.baseWasFrozen) end)
    end
    rig = nil
end

local function makeHolo(pos, ang, parent)
    local h = hologram.create(pos, ang, "models/hunter/blocks/cube025x025x025.mdl", Vector(0, 0, 0))
    if not valid(h) then error("Could not create hologram") end
    rig.holos[#rig.holos + 1] = h
    rig.holoLookup[h] = true
    if parent then h:setParent(parent) end
    -- Spread creation across ticks to avoid a large one-frame CPU spike.
    if rig.building then coroutine.yield() end
    return h
end
local function attach(ent, h)
    rig.saved[#rig.saved + 1] = {ent = ent, parent = ent:getParent()}
    ent:setParent(h)
end
local function joint(parent, pos, ang)
    local h = makeHolo(pos, ang, parent)
    return h
end
local function partJoint(part, parent, pos, ang)
    if not part then return joint(parent, pos, ang) end
    local h = makeHolo(part:getPos(), part:getAngles(), nil)
    attach(part, h)
    h:setParent(parent)
    h:setPos(pos)
    h:setAngles(ang)
    return h
end

local function collectInputs()
    local p, seen = {}, {}
    local b = wire.ports.Base
    if not valid(b) then return nil, "Connect a physics prop to Base" end
    if b == chip() or b:isPlayer() or b:isNPC() or b:getClass() == "worldspawn" then return nil, "Base must be a separate prop" end
    if valid(b:getParent()) then return nil, "Base must not have a parent" end
    if not b:isValidPhys() then return nil, "Base has no physics object" end
    if b:isPlayerHolding() then return nil, "Release Base from the physgun or gravity gun" end
    p.Base, seen[b] = b, true
    local optional = {"Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight", "Torso"}
    for _, name in ipairs(optional) do
        local e = wire.ports[name]
        if valid(e) then
            if e == chip() or e:isPlayer() or e:isNPC() or e:getClass() == "worldspawn" or seen[e] then
                return nil, "Each part must be a different prop: " .. name
            end
            seen[e] = true
            p[name] = e
        end
    end
    return p
end

-- Show only individual joint markers; no limb segments or connectors.
local function marker(parent)
    local h = makeHolo(parent:getPos(), parent:getAngles(), parent)
    local size = Vector(C.boneMarkerSize, C.boneMarkerSize, C.boneMarkerSize)
    h:setSize(size)
    rig.markers[#rig.markers + 1] = {h = h, size = size}
end
local function showMarkers()
    local hidden = wire.ports.HideBones ~= 0
    if rig.markersHidden == hidden then return end
    rig.markersHidden = hidden
    for _, entry in ipairs(rig.markers) do
        if valid(entry.h) then entry.h:setSize(hidden and Vector(0, 0, 0) or entry.size) end
    end
end
local function requiredHolos()
    return 30 -- 16 invisible joints + 14 independent joint markers
end
local function setup(p)
    local b = p.Base
    local body = partJoint(p.Pelvis, b, b:localToWorld(C.offset), b:getAngles())
    rig.body = body
    marker(body)
    local function leg(hip, thigh, foot, side)
        local root = joint(body, body:localToWorld(Vector(C.hipForward, side * (C.legWidth + C.hipSide), -C.hipHeight)), body:getAngles())
        local upper = partJoint(hip, root, root:getPos(), root:getAngles())
        local lower = partJoint(thigh, upper, upper:localToWorld(Vector(C.kneeOffset, 0, C.thigh)), upper:getAngles())
        local toe = partJoint(foot, lower, lower:localToWorld(Vector(C.footOffset, 0, C.shin)), lower:getAngles())
        marker(upper)
        marker(lower)
        marker(toe)
        return {root = root, upper = upper, lower = lower, toe = toe}
    end
    rig.left = leg(p.LHip, p.LThigh, p.LFoot, 1)
    rig.right = leg(p.RHip, p.RThigh, p.RFoot, -1)
    local torso = partJoint(p.Torso, b, b:localToWorld(C.torsoOffset), b:getAngles())
    rig.torso = torso
    marker(torso)
    rig.gunLeft = partJoint(p.GunLeft, torso, torso:localToWorld(Vector(40, 55, -45)), torso:getAngles())
    rig.gunRight = partJoint(p.GunRight, torso, torso:localToWorld(Vector(40, -55, -45)), torso:getAngles())
    marker(rig.gunLeft)
    marker(rig.gunRight)
    local function arm(side)
        local shoulder = joint(torso, torso:localToWorld(Vector(0, side*55, 20)), torso:getAngles())
        local elbow = joint(torso, torso:localToWorld(Vector(0, side*55, -32)), torso:getAngles())
        marker(shoulder)
        marker(elbow)
        return {shoulder = shoulder, elbow = elbow}
    end
    rig.armLeft, rig.armRight = arm(1), arm(-1)

    wire.ports.BonePelvis, wire.ports.BoneTorso = body, torso
    wire.ports.BoneLHip, wire.ports.BoneLKnee, wire.ports.BoneLFoot = rig.left.upper, rig.left.lower, rig.left.toe
    wire.ports.BoneRHip, wire.ports.BoneRKnee, wire.ports.BoneRFoot = rig.right.upper, rig.right.lower, rig.right.toe
    wire.ports.BoneGunLeft, wire.ports.BoneGunRight = rig.gunLeft, rig.gunRight
    wire.ports.BoneLShoulder, wire.ports.BoneLElbow = rig.armLeft.shoulder, rig.armLeft.elbow
    wire.ports.BoneRShoulder, wire.ports.BoneRElbow = rig.armRight.shoulder, rig.armRight.elbow
end

-- Add only valid entities: Starfall trace filters reject removed entities.
local function buildFilter(includeOwner)
    local list, seen = {}, {}
    local function add(e, depth)
        if not valid(e) or (not includeOwner and e:isPlayer()) then return end
        local prior = seen[e]
        if prior and prior >= depth then return end
        seen[e] = depth
        -- Starfall holograms are SOLID_NONE. Traverse their children to find
        -- attached props, but do not send non-solid bones to every trace.
        if not prior and not rig.holoLookup[e] then list[#list + 1] = e end
        if depth > 0 then
            for _, child in ipairs(e:getChildren()) do add(child, depth - 1) end
        end
    end
    add(chip(), 0)
    -- The full skeleton is parented beneath Base, at most a few levels deep.
    -- A single traversal also finds props parented to the exported bones.
    add(rig.parts.Base, 12)
    for _, e in pairs(rig.parts) do add(e, 4) end
    -- Weld-connected props are part of the contraption, not terrain.
    -- Do not filter the world, or the owner in the weapon safety trace.
    for _, e in ipairs(rig.welded or {}) do
        if valid(e) and e:getClass() ~= "worldspawn" and e ~= owner() then add(e, 2) end
    end
    if includeOwner then add(owner(), 0) end
    return list
end

-- Direct translation of the original two-segment rotation convention.
local function ik(leg, target)
    local hipA, hipB = leg.root, leg.upper
    -- On the server Entity:worldToLocalVector uses a physics object. Holograms
    -- do not have one, so convert positions and subtract instead.
    local axis = rig.body:worldToLocal(target) - rig.body:worldToLocal(hipA:getPos())
    hipA:setAngles(rig.body:localToWorldAngles(Angle(0, 0, deg(math.atan2(axis.z, axis.y)) + 90)))
    local axis2 = hipA:worldToLocal(target) - hipA:worldToLocal(hipB:getPos())
    local d = clamp(axis2:getLength(), math.abs(C.thigh - C.shin) + 0.01, C.thigh + C.shin - 0.01)
    local hipArg = clamp((d*d + C.thigh*C.thigh - C.shin*C.shin) / (2*d*C.thigh), -1, 1)
    local kneeArg = clamp((C.shin*C.shin + C.thigh*C.thigh - d*d) / (2*C.thigh*C.shin), -1, 1)
    hipB:setAngles(hipA:localToWorldAngles(Angle(deg(math.atan2(-axis2.x, axis2.z)) + deg(math.acos(hipArg)), 180, 0)))
    leg.lower:setAngles(hipB:localToWorldAngles(Angle(deg(math.acos(kneeArg)) + 180, 0, 0)))
end

-- The base stays frozen while controlled, so there is no hover spring or bounce.
-- PhysObj:setPos/setAngles interpolate clientside, unlike Entity:setPos.
local function moveBase(pos, yaw)
    local phys = rig.parts.Base:getPhysicsObject()
    if not phys:isValid() then error("Base has no physics object") end
    phys:setPos(pos)
    phys:setAngles(Angle(0, yaw, 0))
end

local function safeFireFrom(h, aim, filter)
    if not valid(h) then return false end
    if not C.muzzleOwnerSafety then return true end
    local origin = h:getPos()
    if (aim - origin):getLength() < 1 then return false end
    local hit = trace.line(origin, aim, filter)
    return not hit.StartSolid and hit.Entity ~= owner()
end

local function floorAt(point, filter)
    local start = point + Vector(0, 0, 100)
    local tr = trace.line(start, point - Vector(0, 0, C.groundProbe), filter)
    if not tr.Hit or tr.StartSolid or tr.HitNormal.z < C.maxSlope then return nil end
    if valid(tr.Entity) and tr.Entity:isPlayer() then return nil end
    return tr.HitPos.z
end

local function hullClear(start, finish, filter)
    local tr = trace.hull(start, finish, rig.hullMin, rig.hullMax, filter)
    return not tr.Hit and not tr.StartSolid
end

local function standingAt(x, y, referenceZ, groundFilter)
    local z = floorAt(Vector(x, y, referenceZ), groundFilter)
    if not z then return nil end
    return Vector(x, y, z + C.standHeight - C.offset.z)
end

-- Only the controlled Base is solid. Each flight step is swept with the same
-- collision hull as ground navigation, including the owner and other props.
local function flightStep(pos, target, playerPos, dt, now, groundFilter, collisionFilter)
    local f = rig.flight
    local floorTrace = trace.line(pos, pos - Vector(0, 0, C.groundProbe + C.flightMaxRise), groundFilter)
    local floorZ = floorTrace.Hit and not floorTrace.StartSolid and floorTrace.HitNormal.z >= C.maxSlope
        and (not valid(floorTrace.Entity) or not floorTrace.Entity:isPlayer()) and floorTrace.HitPos.z or nil
    local floorStand = floorZ and floorZ + C.standHeight - C.offset.z or nil
    local desiredZ = math.min(playerPos.z + C.standHeight - C.offset.z, f.maxZ)
    if f.aborting then desiredZ = floorStand or pos.z end
    if floorStand then desiredZ = math.max(desiredZ, floorStand)
    elseif desiredZ < pos.z then desiredZ = pos.z end
    local newPos, blocked = pos, false
    local z = math.approach(pos.z, desiredZ, C.flightVerticalSpeed*dt)
    if math.abs(z - pos.z) > 0.001 then
        local vertical = Vector(pos.x, pos.y, z)
        if hullClear(pos, vertical, collisionFilter) then newPos = vertical else blocked = true end
    end
    local delta = horiz(target - newPos)
    local ownerDist = horiz(newPos - playerPos):getLength()
    if not f.aborting and delta:getLength() > C.positionStop
        and (math.abs(desiredZ - newPos.z) < 8 or blocked) then
        local length = math.min(C.flightHorizontalSpeed*dt, delta:getLength() - C.positionStop)
        local nextPos = newPos + norm(delta)*length
        local nextOwnerDist = horiz(nextPos - playerPos):getLength()
        if nextOwnerDist >= math.min(ownerDist, C.keepAway) - 0.01
            and hullClear(newPos, nextPos, collisionFilter) then
            newPos = nextPos
        else
            blocked = true
        end
    end
    local moved = (newPos - pos):getLength() > 0.001
    if blocked and not moved then
        f.blockedSince = f.blockedSince or now
        if now - f.blockedSince >= 2 then f.aborting = true end
    else
        f.blockedSince = nil
    end
    -- Land only on a reachable surface at the owner's height (or while
    -- aborting). With no ground below, hover instead of blindly descending.
    local landed = floorStand and math.abs(newPos.z - floorStand) < 1
        and (f.aborting or math.abs(playerPos.z - floorZ) <= C.maxStep)
    return newPos, moved, landed, blocked
end

-- Fixed stance in the body frame: both feet rotate with the pelvis rather
-- than lagging in world space. Both legs maintain a consistent stance during gliding.
local function updateGlide(b, body, dt, velocity, groundFilter, reset, now)
    local blend = clamp(dt * C.glideSmooth, 0, 1)
    if reset then rig.glideVelocity = Vector(0, 0, 0) end
    rig.glideVelocity = math.lerpVector(blend, rig.glideVelocity, horiz(velocity))
    local localVel = b:worldToLocal(b:getPos() + rig.glideVelocity) - b:worldToLocal(b:getPos())
    local forward = clamp(localVel.x / C.maxSpeed, -1, 1)
    local side = clamp(localVel.y / C.maxSpeed, -1, 1)
    local amount = clamp(rig.glideVelocity:getLength() / C.maxSpeed, 0, 1)
    rig.glidePhase = (rig.glidePhase or 0) + dt*(1.8 + amount*2)
    local sway = math.sin(rig.glidePhase)*C.glideSway*amount
    -- Lean the pelvis and its legs into the actual direction of travel;
    -- the physical Base remains level, and foot IK still follows the ground.
    rig.legPitch = (rig.legPitch or 0) + (forward*C.legLean - (rig.legPitch or 0))*blend
    rig.legRoll = (rig.legRoll or 0) + (-side*C.legLean - (rig.legRoll or 0))*blend
    local crouch = 3*amount
    if reset or not rig.sentLegPitch or math.abs(rig.legPitch - rig.sentLegPitch) > 0.05
        or math.abs(rig.legRoll - rig.sentLegRoll) > 0.05
        or math.abs(crouch - rig.sentLegCrouch) > 0.05 then
        -- A slight crouch keeps the raised hip within foot reach on side lean.
        body:setPos(b:localToWorld(C.offset - Vector(0, 0, crouch)))
        body:setAngles(b:localToWorldAngles(Angle(rig.legPitch, 0, rig.legRoll)))
        rig.sentLegPitch, rig.sentLegRoll, rig.sentLegCrouch = rig.legPitch, rig.legRoll, crouch
    end
    -- Both feet stay near the ground. The small opposite fore/aft shifts
    -- animate the legs during skating without a walking or hopping cycle.
    rig.feetSettling = false
    local function slideFoot(leg, sign)
        -- Keep the skate targets in the level Base frame while the pelvis
        -- leans above them, so leaning does not slide the feet excessively.
        local p = b:localToWorld(C.offset + Vector(C.kneeForward - forward*C.glideTrail + sway*sign,
            sign*C.stanceWidth - side*C.glideTrail*0.5, -C.height))
        local hipPos = leg.upper:getPos()
        local probeMoved = leg.lastProbePos and horiz(p - leg.lastProbePos):getLength() > 0.1
        if not rig.flight and (reset or not leg.nextFloor or now + 0.0001 >= leg.nextFloor or probeMoved) then
            -- Start above reachable foot surfaces, including raised ledges.
            local sample = Vector(p.x, p.y, hipPos.z + C.thigh + C.shin + 2 - 100)
            leg.floorZ = floorAt(sample, groundFilter)
            leg.nextFloor, leg.lastProbePos = now + C.footProbeInterval, p
        end
        local floorZ = not rig.flight and leg.floorZ or nil
        local goalZ = floorZ and floorZ + C.footGroundOffset or p.z
        if reset or not leg.footZ then
            leg.footZ = goalZ
        elseif floorZ then
            -- Rise immediately to avoid penetrating a new step; lower smoothly
            -- after descending. Never pull the foot below a detected floor.
            leg.footZ = math.max(goalZ, math.approach(leg.footZ, goalZ, C.footDropSpeed*dt))
        else
            leg.footZ = math.approach(leg.footZ, goalZ, C.footDropSpeed*dt)
        end
        if math.abs(leg.footZ - goalZ) > 0.05 then rig.feetSettling = true end
        p = Vector(p.x, p.y, leg.footZ)
        local reach = p - hipPos
        local maxReach = C.thigh + C.shin - 0.5
        if reach:getLength() > maxReach then
            -- Keep XY and choose the closest reachable height. On a deep drop
            -- the foot can float, but must not be pushed below the floor.
            local horizontal = horiz(reach)
            if horizontal:getLength() >= maxReach then
                horizontal = norm(horizontal)*(maxReach - 0.1)
                p = Vector(hipPos.x + horizontal.x, hipPos.y + horizontal.y, p.z)
            end
            local vertical = math.sqrt(math.max(0, maxReach*maxReach - horizontal:dot(horizontal)))
            p = Vector(p.x, p.y, clamp(p.z, hipPos.z - vertical, hipPos.z + vertical))
        end
        -- A stationary mech still checks the terrain, but avoids redundant IK
        -- and networked joint writes when the local foot target is unchanged.
        local localTarget = body:worldToLocal(p)
        if reset or not leg.lastLocalTarget or (localTarget - leg.lastLocalTarget):getLength() > 0.03 then
            ik(leg, p)
            leg.toe:setAngles(Angle(0, b:getAngles().y, 0))
            leg.lastLocalTarget = localTarget
        end
    end
    slideFoot(rig.left, 1)
    slideFoot(rig.right, -1)
end

local function flankPoint(playerPos, forward, right, side)
    return playerPos + right*(side*C.sideDistance) - forward*C.sideBack
end

local function switchWaypoint(playerPos, forward, right, side, direction)
    local depth, lateral = C.keepAway + 120, C.keepAway + 45
    return playerPos + forward*(direction*depth) + right*(side*lateral)
end

-- Find a safe two-stage passage in front of or behind the owner. It stays
-- outside the keep-away circle and is collision-checked, not a direct crossing.
local function startSideSwitch(now, pos, playerPos, forward, right, groundFilter, collisionFilter)
    if rig.switch or rig.evading then return false end
    local oldSide, newSide = rig.side, -rig.side
    local dest = flankPoint(playerPos, forward, right, newSide)
    local stand = standingAt(dest.x, dest.y, playerPos.z + 100, groundFilter)
    if not stand or not hullClear(stand, stand, collisionFilter) then return false end
    local fallback = nil
    for _, sign in ipairs({-1, 1}) do
        local a = switchWaypoint(playerPos, forward, right, oldSide, sign)
        local z = switchWaypoint(playerPos, forward, right, newSide, sign)
        local aStand = standingAt(a.x, a.y, playerPos.z + 100, groundFilter)
        local zStand = standingAt(z.x, z.y, playerPos.z + 100, groundFilter)
        if aStand and zStand and hullClear(aStand, aStand, collisionFilter)
            and hullClear(zStand, zStand, collisionFilter)
            and hullClear(aStand, zStand, collisionFilter) then
            if hullClear(pos, aStand, collisionFilter) then fallback = sign break end
            if not fallback then fallback = sign end
        end
    end
    if not fallback then return false end
    rig.switch = {from = oldSide, to = newSide, direction = fallback, stage = 1, started = now}
    rig.side, rig.following = newSide, true
    rig.avoidDir, rig.avoidUntil, rig.progressGoal = nil, 0, nil
    return true
end

-- One destination per update, tested for ground, other actors and props.
-- Recovery also rejects the current position so it cannot "teleport" in place.
local function teleportCandidate(ply, current, recovering, groundFilter, collisionFilter, now)
    if now < (rig.nextTeleport or 0) then return nil end
    local right = Angle(0, rig.formationHeading, 0):getRight() * rig.side
    local offsets = {0, 45, -45, 90, -90, 135, -135, 180}
    local heading = right:getAngle().y + offsets[rig.teleportIndex + 1]
    local direction = Angle(0, heading, 0):getForward()
    local point = ply:getPos() + direction*C.teleportRadius
    local dest = standingAt(point.x, point.y, ply:getPos().z + 100, groundFilter)
    rig.teleportIndex = rig.teleportIndex + 1
    if rig.teleportIndex >= 8 then
        rig.teleportIndex = 0
        rig.nextTeleport = now + C.teleportRetry
    end
    if dest and (not recovering or horiz(dest - current):getLength() > 80)
        and hullClear(dest, dest, collisionFilter) then return dest end
    return nil
end

-- The sight ray ignores the owner, vehicles and props (including a seat
-- enclosing the eye). World geometry, map brushes and other actors still hit.
-- Navigation, foot probes and the owner-safety ray keep their own filters.
local function aimTraceFilter(e)
    if not valid(e) or e == owner() then return false end
    local class = e:getClass()
    return class == "worldspawn" or string.sub(class, 1, 5) == "func_"
        or e:isPlayer() or e:isNPC() or e:isNextBot()
end

-- Sample the owner's aim once for both body orientation and the guns.
local function sampleAim(ply, eye, requested, now)
    local viewChanged = requested and rig.aimEye and
        (math.abs(math.angleDifference(eye.y, rig.aimEye.y)) > 2 or
         math.abs(math.angleDifference(eye.p, rig.aimEye.p)) > 2)
    if not rig.nextAim or now >= rig.nextAim or requested ~= rig.aimRequested or viewChanged then
        local start = ply:getEyePos()
        local tr = trace.line(start, start + eye:getForward()*C.aimRange, aimTraceFilter)
        rig.aim, rig.aimRequested, rig.aimEye = tr.HitPos, requested, eye
        rig.nextAim = now + (requested and 0.05 or 0.2)
        setVector("AimPos", rig.aim)
    end
    return rig.aim
end

-- The upper body has its own joint; the pelvis and gliding legs remain upright.
-- Small idle/velocity motions add life without introducing a walking cycle.
local function updateTorso(b, aim, requested, realVelocity, now)
    if rig.nextTorsoPose and now + 0.0001 < rig.nextTorsoPose then return end
    local dt = clamp(now - (rig.lastTorsoPose or (now - 0.05)), 0, 0.2)
    rig.lastTorsoPose, rig.nextTorsoPose = now, now + C.armPoseInterval
    local baseAngles = b:getAngles()
    -- Physics samples can alternate between zero and a larger displacement;
    -- filter them before they influence the torso and attached arms.
    rig.torsoVelocity = math.lerpVector(clamp(dt*6, 0, 1),
        rig.torsoVelocity or Vector(0, 0, 0), horiz(realVelocity))
    local speedForward = clamp(rig.torsoVelocity:dot(baseAngles:getForward()) / C.maxSpeed, -1, 1)
    local speedSide = clamp(rig.torsoVelocity:dot(baseAngles:getRight()) / C.maxSpeed, -1, 1)
    local phase = now * 1.2
    local pitch = math.sin(phase) * 1.2 + speedForward*3
    local yaw = math.sin(phase*0.7) * 1.5
    local roll = math.sin(phase) * 0.7 - speedSide*3
    local weight = requested and math.max(rig.armBlend, 0.15) or rig.armBlend
    if aim and weight > 0 then
        local delta = aim - rig.torso:getPos()
        if delta:getLength() > 1 then
            local target = delta:getAngle()
            local relativeYaw = math.angleDifference(target.y, baseAngles.y)
            -- Keep the torso mostly upright even for a skyward target. A large
            -- backward tilt carries the attached shoulders behind the body;
            -- the guns have independent pitch and still aim at the target.
            pitch = pitch*(1-weight) + clamp(target.p, -C.torsoPitchUp, C.torsoPitchDown)*weight
            yaw = yaw*(1-weight) + clamp(relativeYaw, -C.torsoYawLimit, C.torsoYawLimit)*weight
            roll = roll*(1-weight)
        end
    end
    rig.torsoPitch = math.approachAngle(rig.torsoPitch or 0, pitch, C.torsoTurnSpeed*dt)
    rig.torsoYaw = math.approachAngle(rig.torsoYaw or 0, yaw, C.torsoTurnSpeed*dt)
    rig.torsoRoll = math.approachAngle(rig.torsoRoll or 0, roll, C.torsoTurnSpeed*dt)
    local sent = rig.sentTorso
    if not sent or math.abs(math.angleDifference(rig.torsoPitch, sent.p)) > 0.03
        or math.abs(math.angleDifference(rig.torsoYaw, sent.y)) > 0.03
        or math.abs(math.angleDifference(rig.torsoRoll, sent.r)) > 0.03 then
        sent = Angle(rig.torsoPitch, rig.torsoYaw, rig.torsoRoll)
        rig.torso:setAngles(b:localToWorldAngles(sent))
        rig.sentTorso = sent
    end
end

local function updateArms(b, requested, aim, collisionFilter, blocked, now)
    if blocked then requested = false end
    local switched = requested ~= rig.armRequested
    local doPose = not rig.nextArmPose or now + 0.0001 >= rig.nextArmPose or switched or blocked
    if doPose then
        local poseDt = clamp(now - (rig.lastArmPose or (now - 0.025)), 0, switched and 0.025 or 0.2)
        rig.lastArmPose, rig.armRequested = now, requested
        rig.armBlend = math.approach(rig.armBlend, requested and 1 or 0, poseDt / C.armRaiseTime)
        rig.nextArmPose = now + ((requested or rig.armBlend > 0) and C.armPoseInterval or 0.2)
        -- All arm servo state is torso-local. Parent movement then carries the
        -- arms coherently instead of the world-space filter fighting the base.
        local torso = rig.torso
        local localAim = torso:worldToLocal(aim)
        local aimDelta = aim - torso:getPos()
        local targetLift = aimDelta:getLength() > 1 and clamp(-aimDelta:getAngle().p / 75, 0, 1) or 0
        rig.shoulderLift = math.approach(rig.shoulderLift or 0, targetLift, 3*poseDt)
        local lift = rig.shoulderLift
        local function aimGun(h, arm, sign)
            -- Move raised shoulders slightly forward to compensate for torso
            -- tilt, so skyward arms do not end up behind the body.
            local shoulder = Vector((6 + C.armShoulderLiftForward*lift)*rig.armBlend,
                sign*(55 + 2*rig.armBlend), 20 + 6*rig.armBlend)
            local down = Vector(0, 0, -1)
            local rest = Angle(C.armRestPitch, 0, 0)
            local restSpan = (down + rest:getForward())*C.armLength
            local targetSpan = localAim - shoulder
            if targetSpan:getLength() < 1 then targetSpan = restSpan end
            -- Point the shoulder-to-hand axis at the same target as the gun,
            -- including steep vertical and side aims, instead of clamping the
            -- hand down while only rotating the barrel.
            local wanted = math.lerpAngle(rig.armBlend, restSpan:getAngle(), targetSpan:getAngle())
            if switched and requested and valid(arm.shoulder) then
                local current = torso:worldToLocal(h:getPos()) - torso:worldToLocal(arm.shoulder:getPos())
                if current:getLength() > 1 then arm.poseAngle = current:getAngle() end
                arm.gunAngle = torso:worldToLocalAngles(h:getAngles())
            elseif requested and arm.worldDirection then
                -- Account for torso rotation since the last pose before
                -- smoothing. Translations do not affect this direction.
                local current = torso:worldToLocal(torso:getPos() + arm.worldDirection)
                if current:getLength() > 0.5 then arm.poseAngle = current:getAngle() end
            end
            local alpha = clamp(poseDt*8, 0, 1)
            local function smoothAngle(current, target)
                if not current then return target end
                local filtered = math.lerpAngle(alpha, current, target)
                local step = 240*poseDt
                return Angle(math.approachAngle(current.p, filtered.p, step),
                    math.approachAngle(current.y, filtered.y, step),
                    math.approachAngle(current.r, filtered.r, step))
            end
            arm.poseAngle = smoothAngle(arm.poseAngle, wanted)
            local direction = arm.poseAngle:getForward()
            local distance = restSpan:getLength()*(1-rig.armBlend) + C.armReach*rig.armBlend
            distance = clamp(distance, 1, 2*C.armLength - 0.1)
            local bend = down - direction*down:dot(direction)
            local previous = arm.bend and (arm.bend - direction*arm.bend:dot(direction)) or nil
            if bend:getLength() < 0.15 then
                bend = previous and not previous:isZero() and previous or arm.poseAngle:getRight()*(-sign)
            end
            bend = norm(bend)
            if previous and not previous:isZero() then
                previous = norm(previous)
                if bend:dot(previous) < 0 then bend = -bend end
                bend = norm(math.lerpVector(alpha, previous, bend))
                bend = norm(bend - direction*bend:dot(direction))
            end
            if bend:isZero() then bend = arm.poseAngle:getRight()*(-sign) end
            arm.bend = bend
            local elbow = shoulder + direction*(distance*0.5)
                + bend*math.sqrt(math.max(0, C.armLength*C.armLength - distance*distance*0.25))
            local hand = shoulder + direction*distance
            local shoulderWorld, handWorld = torso:localToWorld(shoulder), torso:localToWorld(hand)
            arm.worldDirection = requested and norm(handWorld - shoulderWorld) or nil
            arm.shoulder:setPos(shoulderWorld)
            arm.shoulder:setAngles(torso:localToWorldAngles((elbow - shoulder):getAngle()))
            arm.elbow:setPos(torso:localToWorld(elbow))
            arm.elbow:setAngles(torso:localToWorldAngles((hand - elbow):getAngle()))
            h:setPos(handWorld)
            local gunDelta = localAim - hand
            local gunTarget = gunDelta:getLength() > 1 and gunDelta:getAngle() or rest
            local gunWanted = math.lerpAngle(rig.armBlend, rest, gunTarget)
            arm.gunAngle = smoothAngle(arm.gunAngle, gunWanted)
            h:setAngles(torso:localToWorldAngles(arm.gunAngle))
            return direction:dot(wanted:getForward()) > 0.9999
                and arm.gunAngle:getForward():dot(gunWanted:getForward()) > 0.9999
        end
        local torsoWorld = torso:getAngles()
        local lastTorso = rig.armPoseTorso
        local unchanged = requested and not switched and rig.armBlend >= 0.999 and rig.armSettled
            and rig.armPoseAim and lastTorso and math.abs(lift - rig.armPoseLift) < 0.005
            and math.abs(math.angleDifference(torsoWorld.p, lastTorso.p)) < 0.1
            and math.abs(math.angleDifference(torsoWorld.y, lastTorso.y)) < 0.1
            and math.abs(math.angleDifference(torsoWorld.r, lastTorso.r)) < 0.1
            and (localAim - rig.armPoseAim):getLength() < 0.25
        if not unchanged and (requested or rig.armBlend > 0 or not rig.armRestReady) then
            local leftSettled = aimGun(rig.gunLeft, rig.armLeft, 1)
            local rightSettled = aimGun(rig.gunRight, rig.armRight, -1)
            rig.armSettled, rig.armPoseAim, rig.armPoseLift, rig.armPoseTorso =
                requested and leftSettled and rightSettled, localAim, lift, torsoWorld
            rig.armRestReady = not requested and rig.armBlend <= 0 and leftSettled and rightSettled
        end
        rig.nextArmPose = now + ((requested or rig.armBlend > 0 or not rig.armRestReady)
            and C.armPoseInterval or 0.2)
    end
    local delta = aim - rig.torso:getPos()
    local aligned = horiz(delta):getLength() < 2 or
        math.abs(math.angleDifference(delta:getAngle().y, rig.torso:getAngles().y)) < 12
    local ready = requested and rig.armBlend >= 0.999 and aligned
    local function gunReady(h, arm)
        if not ready then return false end
        local shoulder, hand = arm.shoulder:getPos(), h:getPos()
        local shoulderAim = aim - shoulder
        if shoulderAim:getLength() <= C.armReach + 5 then return false end
        local armDirection = norm(hand - shoulder)
        local gunDirection = norm(aim - hand)
        return not armDirection:isZero() and not gunDirection:isZero()
            and armDirection:dot(norm(shoulderAim)) > 0.985
            and h:getAngles():getForward():dot(gunDirection) > 0.985
    end
    -- Arms update at a reduced rate. Do not fire between updates if the body
    -- has already turned away from the barrel's last computed direction.
    local leftReady = gunReady(rig.gunLeft, rig.armLeft)
    local rightReady = gunReady(rig.gunRight, rig.armRight)
    local fl = leftReady and safeFireFrom(rig.gunLeft, aim, collisionFilter)
    local fr = rightReady and safeFireFrom(rig.gunRight, aim, collisionFilter)
    setNormal("Aimed", (leftReady and rightReady) and 1 or 0)
    setNormal("FireLeft", fl and 1 or 0)
    setNormal("FireRight", fr and 1 or 0)
    setNormal("Fire", (fl or fr) and 1 or 0)
end

local function update()
    updateStage = "inputs"
    local now = timer.curtime()
    local okWire, connected = pcall(wire.isConnected, chip(), "Enable")
    if not okWire then
        if rig then cleanup() end
        stopOutputs()
        setStatus("No wire.getInputs access: " .. errorText(connected))
        return
    end
    local enabled = wire.ports.Disable == 0 and (not connected or wire.ports.Enable ~= 0)
    if not enabled then
        if rig then cleanup() end
        stopOutputs()
        setStatus("Disabled")
        wasEnabled, failed = false, false
        return
    end
    if not wasEnabled then failed = false end
    wasEnabled = true
    if failed then
        stopOutputs()
        if now < failedUntil then return end
        failed = false -- retry transient failures without a physgun click
    end
    if not rig then
        updateStage = "setup"
        local p, why = collectInputs()
        if not p then stopOutputs() setStatus(why) return end
        if hologram.hologramsLeft() < requiredHolos() then
            stopOutputs() setStatus("Not enough hologram quota; required: " .. requiredHolos()) return
        end
        local b = p.Base
        local mins, maxs = b:obbMins(), b:obbMaxs()
        local halfX = math.max(math.abs(mins.x), math.abs(maxs.x))
        local halfY = math.max(math.abs(mins.y), math.abs(maxs.y))
        local radius = math.max(8, math.sqrt(halfX*halfX + halfY*halfY))
        rig = {parts = p, holos = {}, holoLookup = {}, markers = {}, saved = {}, building = true, sampleTime = now,
            baseWasFrozen = b:isFrozen(), baseManaged = true, armBlend = 0, speed = 0,
            glideVelocity = Vector(0, 0, 0), side = nil,
            teleportIndex = 0, following = false, placed = false,
            hullMin = Vector(-radius, -radius, mins.z + 1),
            hullMax = Vector(radius, radius, maxs.z)}
        b:setFrozen(true)
        b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
        rig.builder = coroutine.create(function() setup(p) end)
        stopOutputs()
        setStatus("Creating bones...")
    end
    if rig.building then
        updateStage = "setup"
        if valid(rig.parts.Base) and rig.parts.Base:isPlayerHolding() then
            stopOutputs()
            setStatus("Release Base to finish creating bones")
            return
        end
        for _, part in pairs(rig.parts) do
            if not valid(part) then
                cleanup() failed, failedUntil = true, now + 10 stopOutputs()
                setStatus("Part removed while creating bones; retry in 10 seconds")
                return
            end
        end
        local ok, err = pcall(coroutine.resume, rig.builder)
        if not ok then
            cleanup() failed, failedUntil = true, now + 10 stopOutputs()
            setStatus("Setup error (retry in 10 seconds): " .. errorText(err))
            return
        end
        if coroutine.status(rig.builder) ~= "dead" then return end
        rig.builder, rig.building = nil, false
        rig.sampleTime = now
    end
    updateStage = "validate"
    local p, b, ply = rig.parts, rig.parts.Base, owner()
    local bad = not valid(b)
    if now >= (rig.nextValidation or 0) then
        rig.nextValidation = now + 0.2
        for _, part in pairs(p) do if not valid(part) then bad = true end end
        for _, h in ipairs(rig.holos) do if not valid(h) then bad = true end end
    end
    if bad or not b:isValidPhys() then
        cleanup() failed, failedUntil = true, now + 10 stopOutputs()
        setStatus("Part removed or physics invalid; retry in 10 seconds")
        return
    end
    if (wire.ports.EditMode or 0) ~= 0 then
        -- Keep the existing skeleton and pose; never follow, teleport, turn,
        -- animate, wake a held prop or fire while editing.
        rig.editing, rig.placed, rig.speed, rig.flight = true, false, 0, nil
        rig.sampleTime, rig.lastProgress, rig.previousPos = now, now, nil
        rig.switch, rig.recoverRequested, rig.progressGoal = nil, false, nil
        rig.stillAnchor, rig.stillSince, rig.stillWoken = nil, nil, false
        rig.moveDir, rig.avoidDir, rig.nextNavProbe = nil, nil, nil
        if not b:isPlayerHolding() and not b:isFrozen() then
            b:setFrozen(true)
            b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
        end
        showMarkers()
        stopOutputs(true)
        setStatus("Edit mode: movement and fire paused")
        return
    end
    if rig.editing then
        rig.editing, rig.armBlend, rig.armRestReady = false, 0, false
        rig.nextArmPose, rig.nextTorsoPose, rig.nextAim, rig.lastLegPose = nil, nil, nil, nil
        rig.glideVelocity, rig.torsoVelocity, rig.lastProgress, rig.sampleTime = Vector(0, 0, 0), nil, now, now
        rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
    end
    setNormal("Editing", 0)
    if not valid(ply) or not ply:isAlive() or b:isPlayerHolding() then
        rig.placed, rig.armBlend, rig.speed, rig.flight = false, 0, 0, nil
        rig.sampleTime, rig.lastProgress, rig.previousPos = now, now, nil
        rig.switch, rig.recoverRequested, rig.progressGoal = nil, false, nil
        rig.unplacedSince, rig.netProgress, rig.moveDir = nil, 0, nil
        rig.stillAnchor, rig.stillSince, rig.stillWoken = nil, nil, false
        stopOutputs()
        setStatus("Waiting: owner dead or Base held")
        return
    end
    if not b:isFrozen() then
        b:setFrozen(true)
        b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
        rig.placed = false
    end
    local dt = clamp(now - rig.sampleTime, 0, 0.1)
    rig.sampleTime = now
    updateStage = "collision filters"
    if not rig.nextWeldScan or now >= rig.nextWeldScan then
        rig.welded = b:getAllConstrained({Weld = true})
        rig.nextWeldScan = now + 1
    end
    -- Child/constraint discovery is expensive. Rebuild periodically, but
    -- prune removed entities every tick before using the arrays in a trace.
    if not rig.filterUntil or now >= rig.filterUntil then
        rig.groundFilter, rig.collisionFilter = buildFilter(true), buildFilter(false)
        rig.filterUntil = now + C.filterInterval
    end
    local groundFilter, collisionFilter = rig.groundFilter, rig.collisionFilter
    local function prune(filter)
        for i = #filter, 1, -1 do
            if not valid(filter[i]) then table.remove(filter, i) end
        end
    end
    prune(groundFilter)
    prune(collisionFilter)
    showMarkers()
    updateStage = "navigation"
    local pos, yaw = b:getPos(), b:getAngles().y
    local playerPos = ply:getPos()
    local relative = horiz(pos - playerPos)
    local distance = relative:getLength()
    local eyeAngles = ply:getEyeAngles()
    local eyeYaw = eyeAngles.y
    if not rig.formationHeading then rig.formationHeading = eyeYaw end
    -- Do not swap left/right on backwards movement or brief mouse flicks.
    -- A stationary player's sustained new view updates the flank only after a
    -- delay; the mech's own facing still tracks the view immediately nearby.
    if not rig.stableView or math.abs(math.angleDifference(eyeYaw, rig.stableView)) > 12 then
        rig.stableView, rig.stableViewSince = eyeYaw, now
    end
    local walking = horiz(ply:getVelocity()):getLength() > 30
    if walking or now - rig.stableViewSince >= C.formationStableDelay then
        rig.formationHeading = math.approachAngle(rig.formationHeading, eyeYaw, C.formationTurnSpeed*dt)
    end
    local frame = Angle(0, rig.formationHeading, 0)
    local forward, right = frame:getForward(), frame:getRight()
    if rig.nearOwner == nil then rig.nearOwner = distance < C.nearEnter end
    if rig.nearOwner and distance > C.nearExit then rig.nearOwner = false
    elseif not rig.nearOwner and distance < C.nearEnter then rig.nearOwner = true end
    if not rig.side then
        rig.side = relative:dot(right) >= 0 and 1 or -1
        rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
    end
    if distance < C.keepAway and not rig.evading then
        if relative:getLength() > 1 then rig.side = relative:dot(right) >= 0 and 1 or -1 end
        rig.evading, rig.following, rig.switch = true, true, nil
        rig.nextSideSwitch = now + C.sideSwitchRetry
        rig.avoidDir, rig.avoidUntil, rig.progressGoal = nil, 0, nil
    elseif rig.evading and distance >= C.keepAway + 34 then
        rig.evading = false
    end
    setNormal("Teleported", 0)
    local resetFeet, teleported = false, false
    local tooFar = distance > C.teleportDistance
    if rig.recoverRequested then rig.recoverSince = rig.recoverSince or now
    else rig.recoverSince = nil end
    if tooFar or rig.recoverRequested then
        local dest = teleportCandidate(ply, pos, not tooFar, groundFilter, collisionFilter, now)
        if dest then
            pos = dest
            yaw = eyeYaw - C.forwardYawOffset
            moveBase(pos, yaw)
            rig.placed, rig.speed, rig.following, rig.evading, rig.flight = true, 0, false, false, nil
            rig.switch, rig.recoverRequested, rig.progressGoal = nil, false, nil
            rig.lastProgress, rig.unplacedSince, rig.moveDir = now, nil, nil
            rig.nextTeleport = now + C.teleportRetry
            rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
            rig.teleportIndex = 0
            setNormal("Teleported", 1)
            resetFeet, teleported = true, true
            distance = horiz(playerPos - pos):getLength()
            rig.nearOwner = distance < C.nearEnter
        end
    else
        rig.teleportIndex = 0
    end

    -- Settle at E2's standing height only if the volume and upward sweep are clear.
    if not rig.placed then
        local stand = standingAt(pos.x, pos.y, pos.z, groundFilter)
        if stand and hullClear(stand, stand, collisionFilter) and hullClear(pos, stand, collisionFilter) then
            pos = stand
            moveBase(pos, yaw)
            rig.placed, resetFeet = true, true
        end
    end
    local realDelta = rig.previousPos and horiz(pos - rig.previousPos) or Vector(0, 0, 0)
    if resetFeet then realDelta = Vector(0, 0, 0) end
    rig.previousPos = pos
    -- Refresh the central ground trace less often while genuinely stationary;
    -- moving steps and teleports still validate their destination separately.
    if resetFeet or not rig.groundSamplePos or now >= (rig.nextGroundSample or 0)
        or (pos - rig.groundSamplePos):getLength() > 1 then
        rig.groundSample, rig.groundSamplePos = floorAt(pos, groundFilter), pos
        rig.nextGroundSample = now + 0.1
    end
    local groundZ = rig.groundSample
    local grounded = rig.placed and groundZ ~= nil and math.abs(pos.z - (groundZ + C.standHeight - C.offset.z)) < C.maxStep + 2
    if not grounded then
        rig.unplacedSince = rig.unplacedSince or now
        if now - rig.unplacedSince >= C.recoveryDelay then rig.recoverRequested = true end
    else
        rig.unplacedSince = nil
    end

    local home = flankPoint(playerPos, forward, right, rig.side)
    -- If the intended flank is inside a wall, change sides before reaching it.
    if grounded and not rig.flight and rig.nearOwner and not rig.evading and not rig.switch and not teleported
        and now >= (rig.nextFlankProbe or 0) then
        rig.nextFlankProbe = now + 0.5
        local stand = standingAt(home.x, home.y, playerPos.z + 100, groundFilter)
        if not stand or not hullClear(stand, stand, collisionFilter) then
            rig.slotBlockedSince = rig.slotBlockedSince or now
            if now - rig.slotBlockedSince >= 1 then
                if startSideSwitch(now, pos, playerPos, forward, right, groundFilter, collisionFilter) then
                    rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
                end
                rig.slotBlockedSince = now
            end
        else
            rig.slotBlockedSince = nil
        end
    end
    -- Only change sides once the mech has settled near its flank. Each switch
    -- has two waypoints around the player, not a line through their body.
    if grounded and not rig.flight and rig.nearOwner and not rig.evading and not rig.switch and not teleported
        and now >= rig.nextSideSwitch and horiz(home - pos):getLength() < C.positionResume then
        if startSideSwitch(now, pos, playerPos, forward, right, groundFilter, collisionFilter) then
            rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
        else
            rig.nextSideSwitch = now + C.sideSwitchRetry
        end
    end
    if rig.switch and now - rig.switch.started > 20 then
        rig.switch = nil
        rig.recoverRequested = true
    end
    local target = flankPoint(playerPos, forward, right, rig.side)
    if rig.switch then
        local sw = rig.switch
        local waypointSide = sw.stage == 1 and sw.from or sw.to
        target = switchWaypoint(playerPos, forward, right, waypointSide, sw.direction)
        if horiz(target - pos):getLength() < 55 then
            if sw.stage == 1 then
                sw.stage = 2
                target = switchWaypoint(playerPos, forward, right, sw.to, sw.direction)
                rig.progressGoal, rig.lastProgress = nil, now
            else
                rig.switch = nil
                target = flankPoint(playerPos, forward, right, rig.side)
                rig.progressGoal, rig.lastProgress = nil, now
            end
        end
    end
    if rig.evading then
        local away = norm(relative)
        if away:isZero() then away = right * rig.side end
        target = pos + away * math.max(0, C.keepAway + 35 - distance)
    end
    setVector("TargetPos", target)
    local goalDelta = horiz(target - pos)
    local goalDistance = goalDelta:getLength()
    -- Use normal ground navigation first. If a nearby owner is on another
    -- level and we cannot make horizontal progress, try a bounded flight.
    -- Descending to a lower owner uses the same swept-hull checks.
    local separatedLevel = not rig.flight and grounded and groundZ and not teleported
        and distance < C.flightRadius and math.abs(playerPos.z - groundZ) > C.flightStartHeight
        and now >= (rig.nextFlight or 0)
    if separatedLevel then
        rig.flightLevelSince = rig.flightLevelSince or now
        local homeDistance = horiz(home - pos):getLength()
        if not rig.flightWaitGoal or horiz(home - rig.flightWaitGoal):getLength() > 80 then
            rig.flightWaitGoal, rig.flightBestDistance, rig.flightWaitSince = home, homeDistance, now
        elseif rig.flightBestDistance - homeDistance > 25 then
            rig.flightBestDistance, rig.flightWaitSince = homeDistance, now
        end
        if now - rig.flightWaitSince >= 1.2 or now - rig.flightLevelSince >= 4 then
            rig.flight = {maxZ = pos.z + C.flightMaxRise}
            rig.switch, rig.recoverRequested, rig.progressGoal = nil, false, nil
            rig.speed, rig.lastProgress, rig.unplacedSince = 0, now, nil
            rig.flightWaitGoal, rig.flightWaitSince, rig.flightLevelSince = nil, nil, nil
        end
    else
        rig.flightWaitGoal, rig.flightWaitSince, rig.flightLevelSince = nil, nil, nil
    end
    if rig.flight then grounded, rig.unplacedSince = false, nil end
    -- A destination may be occupied for a long time. Do not latch recovery
    -- forever if the local path has opened again while looking for a teleport.
    if rig.recoverRequested and not tooFar and grounded and rig.recoverSince
        and now - rig.recoverSince >= 3 and goalDistance > C.positionResume then
        local probe = pos + norm(goalDelta)*math.min(C.avoidProbe, goalDistance)
        local candidate = standingAt(probe.x, probe.y, pos.z, groundFilter)
        local candidateDistance = candidate and horiz(candidate - playerPos):getLength() or 0
        if candidate and math.abs(candidate.z - pos.z) <= C.maxStep
            and candidateDistance >= math.min(distance, C.keepAway) - 0.01
            and hullClear(pos, candidate, collisionFilter) then
            rig.recoverRequested, rig.recoverSince = false, nil
            rig.lastProgress, rig.progressGoal, rig.netProgress = now, nil, 0
            rig.stillAnchor, rig.stillSince, rig.stillWoken = pos, now, false
        end
    end
    -- Independent stillness watchdog: do not rely on the path planner's
    -- 'moving' flag or its moving goal. Wake the frozen physics object first;
    -- if the base still does not move, use the existing collision-checked
    -- recovery search. Never wake or teleport a held Base or an idle mech.
    local needsMotion = rig.evading or rig.switch or goalDistance > C.positionResume or not grounded
    if not needsMotion or teleported or rig.flight then
        rig.stillAnchor, rig.stillSince, rig.stillWoken = pos, now, false
    elseif not rig.stillAnchor or horiz(pos - rig.stillAnchor):getLength() >= C.stillDistance then
        rig.stillAnchor, rig.stillSince, rig.stillWoken = pos, now, false
    elseif not rig.recoverRequested and not tooFar then
        local stillFor = now - (rig.stillSince or now)
        if stillFor >= C.stillTimeout and not rig.stillWoken then
            -- setFrozen(true) calls EnableMotion(false) AND Wake in Starfall.
            -- It never unfreezes the prop or bypasses the collision checks.
            b:setFrozen(true)
            b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
            rig.stillWoken, rig.avoidDir, rig.avoidUntil, rig.moveDir = true, nil, 0, nil
            rig.following, rig.lastProgress = true, now
        elseif stillFor >= C.stillTimeout*2 then
            rig.recoverRequested = true
        end
    end
    if rig.evading or rig.switch or goalDistance > C.positionResume then rig.following = true end
    -- The stop distance is an exact movement clamp: include it in the
    -- completion test or the watchdog mistakes a normal stop for a deadlock.
    if not rig.evading and not rig.switch and goalDistance <= C.positionStop + 0.5 then rig.following = false end
    local travel, moving = Vector(0, 0, 0), false
    if rig.flight and not teleported then
        local nextPos, didMove, landed, blocked = flightStep(pos, target, playerPos, dt, now, groundFilter, collisionFilter)
        travel, pos, moving = nextPos - pos, nextPos, didMove
        rig.flight.blocked = blocked
        rig.speed, rig.moveDir, rig.nextNavProbe = 0, nil, nil
        if landed then
            rig.flight, rig.nextFlight, rig.unplacedSince = nil, now + 3, nil
            rig.nextGroundSample, rig.lastProgress = nil, now
            rig.left.nextFloor, rig.right.nextFloor = nil, nil
            grounded, resetFeet = true, true
        end
    elseif rig.following and grounded and not teleported and not rig.recoverRequested
        and distance <= C.teleportDistance and goalDistance > 0.01 then
        local dir = norm(goalDelta)
        local function respectsOwner(point)
            local newDistance = horiz(point - playerPos):getLength()
            if distance < C.keepAway then return newDistance >= distance - 0.01 end
            return newDistance >= C.keepAway
        end
        local function clearDirection(d)
            local point = pos + d*C.avoidProbe
            local candidate = standingAt(point.x, point.y, pos.z, groundFilter)
            return candidate and math.abs(candidate.z - pos.z) <= C.maxStep
                and respectsOwner(candidate) and hullClear(pos, candidate, collisionFilter)
        end
        local goalDirection = dir
        local goalChanged = rig.navGoal and rig.navGoal:dot(goalDirection) < 0.97
        if not rig.nextNavProbe or now >= rig.nextNavProbe or goalChanged then
            if rig.avoidUntil and now < rig.avoidUntil and clearDirection(rig.avoidDir) then
                dir = rig.avoidDir
            elseif not clearDirection(dir) then
                local heading = dir:getAngle().y
                local found = false
                for _, angle in ipairs({45, -45, 90, -90}) do
                    local alternative = Angle(0, heading + angle, 0):getForward()
                    if clearDirection(alternative) then
                        dir, found = alternative, true
                        rig.avoidDir, rig.avoidUntil = alternative, now + C.avoidLock
                        break
                    end
                end
                if not found then dir = Vector(0, 0, 0) end
            else
                rig.avoidDir, rig.avoidUntil = nil, 0
            end
            rig.navDir, rig.navGoal, rig.nextNavProbe = dir, goalDirection, now + C.navInterval
        else
            dir = rig.navDir
        end
        -- The expensive long probe is cached, but every actual step still has
        -- its own ground, owner-distance and swept-hull collision checks.
        if not dir:isZero() then
            local blended = norm(math.lerpVector(clamp(dt*C.directionSmooth, 0, 1), rig.moveDir or dir, dir))
            if not blended:isZero() then dir = blended end
            rig.moveDir = dir
        else
            rig.moveDir = nil
        end
        local stop = (rig.evading or rig.switch) and 0 or C.positionStop
        local remaining = math.max(0, goalDistance - stop)
        local desiredSpeed = math.min(C.maxSpeed, math.sqrt(2*C.deceleration*remaining))
        rig.speed = math.approach(rig.speed, desiredSpeed,
            (desiredSpeed < rig.speed and C.deceleration or C.acceleration)*dt)
        local length = math.min(rig.speed*dt, remaining)
        local nextXY = pos + dir*length
        local candidate = not dir:isZero() and standingAt(nextXY.x, nextXY.y, pos.z, groundFilter) or nil
        if not dir:isZero() and candidate and math.abs(candidate.z - pos.z) <= C.maxStep
            and respectsOwner(candidate) and hullClear(pos, candidate, collisionFilter) then
            travel = candidate - pos
            pos, moving = candidate, horiz(travel):getLength() > 0.01
        else
            rig.speed = 0
            if not dir:isZero() then rig.nextNavProbe, rig.moveDir = nil, nil end
        end

        -- Detect lack of progress to the actual goal, even if local avoidance
        -- makes tiny oscillating movements. Switching goals does not reset the
        -- independent recovery clock; traversing a waypoint does.
        if not rig.lastProgress then rig.lastProgress = now end
        if not rig.progressGoal or horiz(target - rig.progressGoal):getLength() > C.progressGoalChange then
            rig.progressGoal, rig.netProgress = target, 0
        end
        -- Observe real displacement on the next tick, not just a requested
        -- physics position. Signed progress rejects back-and-forth dithering.
        rig.netProgress = clamp((rig.netProgress or 0) + realDelta:dot(norm(goalDelta)),
            -C.progressDistance, C.progressDistance)
        if rig.netProgress >= C.progressDistance then
            rig.lastProgress, rig.netProgress = now, 0
        end
        local stuck = now - rig.lastProgress
        if stuck >= C.sideSwitchBlocked and not rig.switch and not rig.evading then
            if startSideSwitch(now, pos, playerPos, forward, right, groundFilter, collisionFilter) then
                rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
            end
        end
        if stuck >= C.recoveryDelay then rig.recoverRequested = true end
    else
        rig.speed, rig.moveDir, rig.nextNavProbe = 0, nil, nil
        if not rig.following then rig.progressGoal, rig.lastProgress = nil, now end
    end
    -- During firing, face the AIM POINT from the mech (not just the owner's
    -- view yaw): looking at the ground or sideways needs a different heading.
    local requested = not teleported and ((keyDown and now - keyTime < 0.35) or wire.ports.FireCommand ~= 0)
    local aim = sampleAim(ply, eyeAngles, requested, now)
    local faceYaw = nil
    local aimDelta = horiz(aim - pos)
    if requested and aimDelta:getLength() > 2 then faceYaw = aimDelta:getAngle().y
    elseif rig.nearOwner then faceYaw = eyeYaw
    elseif not realDelta:isZero() then faceYaw = realDelta:getAngle().y end
    if faceYaw then yaw = math.approachAngle(yaw, faceYaw - C.forwardYawOffset, C.turnSpeed*dt) end
    if moving or (faceYaw and math.abs(math.angleDifference(yaw, b:getAngles().y)) > 0.01) then
        moveBase(pos, yaw)
    end
    updateStage = "leg pose"
    local body = rig.body
    local actualPos, actualYaw = b:getPos(), b:getAngles().y
    local poseChanged = not rig.legPosePos or (actualPos - rig.legPosePos):getLength() > 0.5
        or math.abs(math.angleDifference(actualYaw, rig.legPoseYaw)) > 0.5
        or rig.glideVelocity:getLength() > 0.5 or rig.feetSettling
    local terrainDue = not rig.nextLegTerrain or now + 0.0001 >= rig.nextLegTerrain
    if resetFeet or not rig.lastLegPose or terrainDue or (poseChanged and now + 0.0001 >= rig.lastLegPose + C.legPoseInterval) then
        local legDt = clamp(now - (rig.lastLegPose or (now - dt)), 0, 0.2)
        updateGlide(b, body, legDt, dt > 0 and realDelta*(1/dt) or Vector(0, 0, 0), groundFilter, resetFeet, now)
        rig.lastLegPose, rig.legPosePos, rig.legPoseYaw = now, actualPos, actualYaw
        if terrainDue or resetFeet then rig.nextLegTerrain = now + C.footProbeInterval end
    end
    updateStage = "torso and arms"
    updateTorso(b, aim, requested, dt > 0 and realDelta*(1/dt) or Vector(0, 0, 0), now)
    updateArms(b, requested, aim, collisionFilter, teleported, now)
    setNormal("Active", 1)
    setNormal("Grounded", grounded and 1 or 0)
    setNormal("Moving", moving and 1 or 0)
    if rig.flight then
        setStatus(rig.flight.aborting and "Flight blocked; attempting descent" or "Flying toward owner")
    elseif (distance > C.teleportDistance or rig.recoverRequested) and not teleported then
        setStatus("Searching for a safe recovery location")
    elseif not rig.placed then
        setStatus("Cannot place Base above ground; check obstacles")
    elseif not grounded then
        setStatus("No suitable ground below Base")
    elseif rig.stillWoken and needsMotion and not moving then
        setStatus("No motion; attempting recovery")
    elseif rig.following and not moving then
        setStatus("Path to flank is blocked")
    else
        setStatus("Running")
    end
end

stopOutputs()
clearBoneOutputs()
setStatus("Connect a physics prop to Base")
timer.create("mech_update", 0.04, 0, function()
    local now = timer.curtime()
    if now < nextUpdateAttempt then return end
    local ok, err = pcall(update)
    if not ok then
        -- Do not rebuild a complete rig on every transient update error.
        -- Stop firing immediately and retry the SAME rig after a short pause.
        -- Partial builds cannot safely resume, so only those are cleaned up.
        if rig and rig.building then
            pcall(cleanup)
            failed, failedUntil = true, now + 10
        end
        nextUpdateAttempt = now + 0.5
        pcall(stopOutputs)
        local message = "Controller error [" .. updateStage .. "]: " .. errorText(err)
        pcall(setStatus, message)
    else
        nextUpdateAttempt = 0
    end
end)
hook.add("removed", "mech_cleanup", function() cleanup() pcall(stopOutputs) end)
