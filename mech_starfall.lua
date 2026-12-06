--@name ACVD autonomous mech - experimental Starfall base
--@author E2 original: Naki; autonomous Starfall adaptation
--@shared
--@owneronly

--[[
Save a dupe first. https://thegrb93.github.io/StarfallEx/
Wire a physics prop to Base via Create Entity; it must not be parented or welded to world.
Optionally wire IgnoreEntity (ENTITY) to the mech's hitbox using Create Entity.
It is ignored by ground and movement checks but not by strict teleport landing checks.
Never connect the world, a player, or an NPC to IgnoreEntity.
The chip may be parented to a Wire Explosive attached to Base; its hitbox is ignored by navigation.
Enable is optional; Disable=1 stops. EditMode=1 pauses control and fire; set 0 to resume.
Hold X or use FireCommand; connect Fire/FireLeft/FireRight to weapons.
Approve client input and render.renderscene for X and the actual camera view.
Without camera permission, aim falls back to the server player eye view.
Sight and individual foot probes ignore entities, including props. Base ground traces
ignore processor chips and Wire Explosives but still detect other props and terrain.
Weapons can still hit props; safety is approximate.
Optional ENTITY parts attach to invisible Bone* outputs; gun and arm parts face +X.
HideBones is retained for Wire compatibility; bones are always invisible.
Shoulders stay attached to the torso; arm bones pitch only, while guns track the target.
Original parents are restored on shutdown, but bone/attachment bindings are not.
The frozen Base moves kinematically; it does not fall. Local avoidance can fail.
Movement sweeps and nearby initial placement ignore Starfall processors; teleport landings and other entities remain collision-checked.
Requires 20 holograms and permissions: wire.setInputs, wire.setOutputs, wire.getInputs,
hologram.create, hologram.setRenderProperty, entities.setRenderProperty, entities.setParent,
entities.enableMotion, entities.setPos, entities.setAngles, entities.setVelocity. Errors are on Status.
]]

local C = {
    offset = Vector(0, 0, -25),
    height = 100, standHeight = (100 + 4) * 1.1,
    legWidth = 45, stanceWidth = 70, kneeForward = 15,
    thigh = 60, shin = 50, footGroundOffset = 10,
    hipForward = 0, hipHeight = 8, hipSide = 0,
    kneeOffset = 0, footOffset = 0,
    armLength = 52, armReach = 100, armRestPitch = 25,
    torsoOffset = Vector(0, 0, 30),
    torsoPitchUp = 12, torsoPitchDown = 15, torsoYawLimit = 25, torsoTurnSpeed = 220,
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
    filterInterval = 0.75, stillTimeout = 3, stillDistance = 10,
    teleportDistance = 2200, teleportRadius = 340, teleportRetry = 2,
    armRaiseTime = 0.45, aimRange = 16000, muzzleOwnerSafety = true,
}

if CLIENT then
    if player() ~= owner() then return end
    setupPermissionRequest({"input", "render.renderscene"}, "Allow X fire and camera-based aim", true)
    local viewPos, viewAng, viewTime = nil, nil, -100
    hook.add("renderscene", "mech_camera", function(pos, ang)
        if not render.isInRenderView() then viewPos, viewAng, viewTime = pos, ang, timer.curtime() end
    end)
    timer.create("mech_fire_key", 0.05, 0, function()
        local down = hasPermission("input") and input.isKeyDown(KEY.X)
        local viewReady = hasPermission("render.renderscene") and viewPos and viewAng
            and timer.curtime() - viewTime < 0.25
        net.start("mech_fire")
        net.writeBool(down and true or false)
        net.writeBool(viewReady and true or false)
        if viewReady then net.writeVector(viewPos) net.writeAngle(viewAng) end
        net.send()
    end)
    return
end

wire.adjustInputs(
    {"Enable", "Disable", "FireCommand", "HideBones", "Base", "Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight", "Torso", "EditMode", "LUpperArm", "RUpperArm", "LForearm", "RForearm", "IgnoreEntity"},
    {"NORMAL", "NORMAL", "NORMAL", "NORMAL", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "NORMAL", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY"}
)
wire.adjustOutputs(
    {"Active", "Grounded", "Moving", "Fire", "FireLeft", "FireRight", "Aimed", "Teleported", "AimPos", "TargetPos", "Status",
     "BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot", "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight",
     "BoneLShoulder", "BoneLElbow", "BoneRShoulder", "BoneRElbow", "BoneTorso", "Editing",
     "BoneLUpperArm", "BoneRUpperArm", "BoneLForearm", "BoneRForearm"},
    {"NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "VECTOR", "VECTOR", "STRING",
     "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY",
     "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "NORMAL", "ENTITY", "ENTITY", "ENTITY", "ENTITY"}
)

local keyDown, keyTime = false, -100
local cameraPos, cameraAng, cameraTime = nil, nil, -100
local function finite(n) return n == n and math.abs(n) < 1000000 end
-- Only the owner may send a fresh, nearby render-camera view.
net.receive("mech_fire", function(_, sender)
    if sender ~= owner() then return end
    keyDown, keyTime = net.readBool(), timer.curtime()
    cameraTime = -100
    if net.readBool() then
        local pos, ang = net.readVector(), net.readAngle()
        if finite(pos.x) and finite(pos.y) and finite(pos.z) and finite(ang.p) and finite(ang.y) and finite(ang.r)
            and (pos - sender:getEyePos()):getLength() <= 2048 then
            cameraPos, cameraAng, cameraTime = pos, ang, keyTime
        end
    end
end)

local rig, failed, failedUntil, wasEnabled = nil, false, 0, false
local updateStage, nextUpdateAttempt = "startup", 0
local function errorText(err)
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
    s = "Nav5: " .. s
    if s ~= lastStatus then
        lastStatus = s
        wire.ports.Status = s
    end
end
local boneNames = {"BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot",
    "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight",
    "BoneLShoulder", "BoneLElbow", "BoneRShoulder", "BoneRElbow", "BoneTorso",
    "BoneLUpperArm", "BoneRUpperArm", "BoneLForearm", "BoneRForearm"}
local function clearBoneOutputs()
    for _, name in ipairs(boneNames) do wire.ports[name] = entity(-1) end
end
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

local function cleanup()
    if not rig then return end
    clearBoneOutputs()
    for i = #rig.saved, 1, -1 do
        local entry = rig.saved[i]
        if valid(entry.ent) then
            local e = entry.ent
            local parent = valid(entry.parent) and entry.parent or nil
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
    local h = hologram.create(pos, ang, "models/hunter/blocks/cube025x025x025.mdl", Vector(1, 1, 1))
    if not valid(h) then error("Could not create hologram") end
    rig.holos[#rig.holos + 1] = h
    rig.holoLookup[h] = true
    -- Avoid a singular scale matrix on parents; hide the model, not its children.
    h:setRenderGroup(RENDERGROUP.TRANSLUCENT)
    h:setColor4Part(255, 255, 255, 0)
    if parent then h:setParent(parent) end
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
    local optional = {"Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight", "Torso",
        "LUpperArm", "RUpperArm", "LForearm", "RForearm"}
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

local function requiredHolos()
    return 20 -- invisible joints only
end
local function setup(p)
    local b = p.Base
    local body = partJoint(p.Pelvis, b, b:localToWorld(C.offset), b:getAngles())
    rig.body = body
    local function leg(hip, thigh, foot, side)
        local root = joint(body, body:localToWorld(Vector(C.hipForward, side * (C.legWidth + C.hipSide), -C.hipHeight)), body:getAngles())
        local upper = partJoint(hip, root, root:getPos(), root:getAngles())
        local lower = partJoint(thigh, upper, upper:localToWorld(Vector(C.kneeOffset, 0, C.thigh)), upper:getAngles())
        local toe = partJoint(foot, lower, lower:localToWorld(Vector(C.footOffset, 0, C.shin)), lower:getAngles())
        return {root = root, upper = upper, lower = lower, toe = toe}
    end
    rig.left = leg(p.LHip, p.LThigh, p.LFoot, 1)
    rig.right = leg(p.RHip, p.RThigh, p.RFoot, -1)
    local torso = partJoint(p.Torso, b, b:localToWorld(C.torsoOffset), b:getAngles())
    rig.torso = torso
    rig.gunLeft = partJoint(p.GunLeft, torso, torso:localToWorld(Vector(40, 55, -45)), torso:getAngles())
    rig.gunRight = partJoint(p.GunRight, torso, torso:localToWorld(Vector(40, -55, -45)), torso:getAngles())
    local function arm(side, upperPart, forearmPart)
        local shoulder = joint(torso, torso:localToWorld(Vector(0, side*55, 20)), torso:getAngles())
        local elbow = joint(torso, torso:localToWorld(Vector(0, side*55, -32)), torso:getAngles())
        local upper = partJoint(upperPart, shoulder, shoulder:localToWorld(Vector(C.armLength*0.5, 0, 0)), shoulder:getAngles())
        local forearm = partJoint(forearmPart, elbow, elbow:localToWorld(Vector(C.armLength*0.5, 0, 0)), elbow:getAngles())
        return {shoulder = shoulder, elbow = elbow, upper = upper, forearm = forearm}
    end
    rig.armLeft, rig.armRight = arm(1, p.LUpperArm, p.LForearm), arm(-1, p.RUpperArm, p.RForearm)

    wire.ports.BonePelvis, wire.ports.BoneTorso = body, torso
    wire.ports.BoneLHip, wire.ports.BoneLKnee, wire.ports.BoneLFoot = rig.left.upper, rig.left.lower, rig.left.toe
    wire.ports.BoneRHip, wire.ports.BoneRKnee, wire.ports.BoneRFoot = rig.right.upper, rig.right.lower, rig.right.toe
    wire.ports.BoneGunLeft, wire.ports.BoneGunRight = rig.gunLeft, rig.gunRight
    wire.ports.BoneLShoulder, wire.ports.BoneLElbow = rig.armLeft.shoulder, rig.armLeft.elbow
    wire.ports.BoneRShoulder, wire.ports.BoneRElbow = rig.armRight.shoulder, rig.armRight.elbow
    wire.ports.BoneLUpperArm, wire.ports.BoneLForearm = rig.armLeft.upper, rig.armLeft.forearm
    wire.ports.BoneRUpperArm, wire.ports.BoneRForearm = rig.armRight.upper, rig.armRight.forearm
end

-- Collect explosives carrying this processor without modifying their parenting.
local function chipExplosives()
    local found, ancestor = {}, chip():getParent()
    for _ = 1, 16 do
        if not valid(ancestor) or ancestor:isPlayer() then break end
        local class = ancestor:getClass()
        if class == "worldspawn" then break end
        if class == "gmod_wire_explosive" or class == "gmod_wire_simple_explosive" then
            found[#found + 1] = ancestor
        end
        if ancestor == rig.parts.Base then break end
        ancestor = ancestor:getParent()
    end
    return found
end

-- Welds connected through a parented explosive may not be reachable from Base.
local function scanWelds(base)
    local welded, seen = base:getAllConstrained({Weld = true}), {}
    for _, e in ipairs(welded) do seen[e] = true end
    for _, explosive in ipairs(chipExplosives()) do
        if not seen[explosive] then
            for _, e in ipairs(explosive:getAllConstrained({Weld = true})) do
                if not seen[e] then
                    seen[e] = true
                    welded[#welded + 1] = e
                end
            end
        end
    end
    return welded
end

-- Trace filters must contain only valid entities.
local function buildFilter(includeOwner, includeSelection)
    local list, seen = {}, {}
    local function add(e, depth)
        if not valid(e) or (not includeOwner and e:isPlayer()) then return end
        local prior = seen[e]
        if prior and prior >= depth then return end
        seen[e] = depth
        if not prior and not rig.holoLookup[e] then list[#list + 1] = e end
        if depth > 0 then
            for _, child in ipairs(e:getChildren()) do add(child, depth - 1) end
        end
    end
    add(chip(), 0)
    -- Include the chip's explosive ancestors even if Base's child scan misses them.
    for _, explosive in ipairs(chipExplosives()) do add(explosive, 12) end
    add(rig.parts.Base, 12)
    for _, e in pairs(rig.parts) do add(e, 4) end
    for _, e in ipairs(rig.welded or {}) do
        if valid(e) and e:getClass() ~= "worldspawn" and e ~= owner() then add(e, 2) end
    end
    if includeOwner then add(owner(), 0) end
    -- Ignore exactly the connected entity, without adopting its children or
    -- changing its parent. Teleport landing filters omit this extra exclusion.
    if includeSelection then add(rig.ignoreEntity, 0) end
    return list
end

-- Holograms have no physics object: transform positions, not vectors.
local function ik(leg, target)
    local hipA, hipB = leg.root, leg.upper
    local axis = rig.body:worldToLocal(target) - rig.body:worldToLocal(hipA:getPos())
    hipA:setAngles(rig.body:localToWorldAngles(Angle(0, 0, deg(math.atan2(axis.z, axis.y)) + 90)))
    local axis2 = hipA:worldToLocal(target) - hipA:worldToLocal(hipB:getPos())
    local d = clamp(axis2:getLength(), math.abs(C.thigh - C.shin) + 0.01, C.thigh + C.shin - 0.01)
    local hipArg = clamp((d*d + C.thigh*C.thigh - C.shin*C.shin) / (2*d*C.thigh), -1, 1)
    local kneeArg = clamp((C.shin*C.shin + C.thigh*C.thigh - d*d) / (2*C.thigh*C.shin), -1, 1)
    hipB:setAngles(hipA:localToWorldAngles(Angle(deg(math.atan2(-axis2.x, axis2.z)) + deg(math.acos(hipArg)), 180, 0)))
    leg.lower:setAngles(hipB:localToWorldAngles(Angle(deg(math.acos(kneeArg)) + 180, 0, 0)))
end

local function moveBase(pos, yaw)
    local phys = rig.parts.Base:getPhysicsObject()
    if not phys:isValid() then error("Base has no physics object") end
    phys:setPos(pos)
    phys:setAngles(Angle(0, yaw, 0))
end

-- Sight ignores entities; the separate safety ray must still detect the owner.
local function ownerSafetyFilter(e)
    return valid(e) and (e == owner() or e:getClass() == "worldspawn")
end
local function safeFireFrom(h, aim)
    if not valid(h) then return false end
    if not C.muzzleOwnerSafety then return true end
    local origin = h:getPos()
    if (aim - origin):getLength() < 1 then return false end
    local hit = trace.line(origin, aim, ownerSafetyFilter)
    return not hit.StartSolid and hit.Entity ~= owner()
end

-- Foot and sight traces ignore all entities, including the mech's hitbox.
local function worldTraceFilter(e) return valid(e) and e:getClass() == "worldspawn" end

local function traceEntity(tr)
    local e = tr.Entity
    if not valid(e) then return "world or unknown" end
    return e:getClass() .. " #" .. e:entIndex()
end

local function floorAt(point, filter)
    local start = point + Vector(0, 0, 100)
    local tr = trace.line(start, point - Vector(0, 0, C.groundProbe), filter)
    if tr.StartSolid then return nil, "ground trace inside " .. traceEntity(tr) end
    if not tr.Hit then return nil, "no ground at probe" end
    if tr.HitNormal.z < C.maxSlope then return nil, "slope too steep" end
    if valid(tr.Entity) and tr.Entity:isPlayer() then return nil, "player under ground probe" end
    return tr.HitPos.z, nil, traceEntity(tr)
end

local function hullClear(start, finish, filter)
    local tr = trace.hull(start, finish, rig.hullMin, rig.hullMax, filter)
    return not tr.Hit and not tr.StartSolid, tr
end

-- Some processors or hitboxes can overlap the mech without being in its
-- constraint/parent tree. Preserve the existing exclusions and ignore them
-- for ground probes only; unrelated props remain valid ground.
local function traceFilterWithout(filter, ignoreExplosives)
    local excluded = {}
    for _, e in ipairs(filter) do if valid(e) then excluded[e] = true end end
    return function(e)
        if not valid(e) then return true end
        if excluded[e] then return false end
        local class = e:getClass()
        if class == "starfall_processor" then return false end
        if ignoreExplosives and (class == "gmod_wire_explosive" or class == "gmod_wire_simple_explosive") then return false end
        return true
    end
end

-- Only movement and nearby initial placement ignore chips. Teleport destination
-- hull checks stay strict; other entities, including players, remain solid.
local function movementHullClear(start, finish, filter)
    return hullClear(start, finish, traceFilterWithout(filter, false))
end

local function hullReason(tr)
    return (tr.StartSolid and "inside " or "obstacle ") .. traceEntity(tr)
end

local function standingAt(x, y, referenceZ, groundFilter)
    local z, reason = floorAt(Vector(x, y, referenceZ), groundFilter)
    if not z then return nil, reason end
    return Vector(x, y, z + C.standHeight - C.offset.z)
end

-- Lean the pelvis while keeping independently probed foot targets level.
local function updateGlide(b, body, dt, velocity, reset, now)
    local blend = clamp(dt * C.glideSmooth, 0, 1)
    if reset then rig.glideVelocity = Vector(0, 0, 0) end
    rig.glideVelocity = math.lerpVector(blend, rig.glideVelocity, horiz(velocity))
    local localVel = b:worldToLocal(b:getPos() + rig.glideVelocity) - b:worldToLocal(b:getPos())
    local forward = clamp(localVel.x / C.maxSpeed, -1, 1)
    local side = clamp(localVel.y / C.maxSpeed, -1, 1)
    local amount = clamp(rig.glideVelocity:getLength() / C.maxSpeed, 0, 1)
    rig.glidePhase = (rig.glidePhase or 0) + dt*(1.8 + amount*2)
    local sway = math.sin(rig.glidePhase)*C.glideSway*amount
    rig.legPitch = (rig.legPitch or 0) + (forward*C.legLean - (rig.legPitch or 0))*blend
    rig.legRoll = (rig.legRoll or 0) + (-side*C.legLean - (rig.legRoll or 0))*blend
    local crouch = 3*amount
    if reset or not rig.sentLegPitch or math.abs(rig.legPitch - rig.sentLegPitch) > 0.05
        or math.abs(rig.legRoll - rig.sentLegRoll) > 0.05
        or math.abs(crouch - rig.sentLegCrouch) > 0.05 then
        body:setPos(b:localToWorld(C.offset - Vector(0, 0, crouch)))
        body:setAngles(b:localToWorldAngles(Angle(rig.legPitch, 0, rig.legRoll)))
        rig.sentLegPitch, rig.sentLegRoll, rig.sentLegCrouch = rig.legPitch, rig.legRoll, crouch
    end
    rig.feetSettling = false
    local function slideFoot(leg, sign)
        local p = b:localToWorld(C.offset + Vector(C.kneeForward - forward*C.glideTrail + sway*sign,
            sign*C.stanceWidth - side*C.glideTrail*0.5, -C.height))
        local hipPos = leg.upper:getPos()
        local probeMoved = leg.lastProbePos and horiz(p - leg.lastProbePos):getLength() > 0.1
        if reset or not leg.nextFloor or now + 0.0001 >= leg.nextFloor or probeMoved then
            local sample = Vector(p.x, p.y, hipPos.z + C.thigh + C.shin + 2 - 100)
            leg.floorZ = floorAt(sample, worldTraceFilter)
            leg.nextFloor, leg.lastProbePos = now + C.footProbeInterval, p
        end
        local floorZ = leg.floorZ
        local goalZ = floorZ and floorZ + C.footGroundOffset or p.z
        if reset or not leg.footZ then
            leg.footZ = goalZ
        elseif floorZ then
            leg.footZ = math.max(goalZ, math.approach(leg.footZ, goalZ, C.footDropSpeed*dt))
        else
            leg.footZ = math.approach(leg.footZ, goalZ, C.footDropSpeed*dt)
        end
        if math.abs(leg.footZ - goalZ) > 0.05 then rig.feetSettling = true end
        p = Vector(p.x, p.y, leg.footZ)
        local reach = p - hipPos
        local maxReach = C.thigh + C.shin - 0.5
        if reach:getLength() > maxReach then
            local horizontal = horiz(reach)
            if horizontal:getLength() >= maxReach then
                horizontal = norm(horizontal)*(maxReach - 0.1)
                p = Vector(hipPos.x + horizontal.x, hipPos.y + horizontal.y, p.z)
            end
            local vertical = math.sqrt(math.max(0, maxReach*maxReach - horizontal:dot(horizontal)))
            p = Vector(p.x, p.y, clamp(p.z, hipPos.z - vertical, hipPos.z + vertical))
        end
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
            if movementHullClear(pos, aStand, collisionFilter) then fallback = sign break end
            if not fallback then fallback = sign end
        end
    end
    if not fallback then return false end
    rig.switch = {from = oldSide, to = newSide, direction = fallback, stage = 1, started = now}
    rig.side, rig.following = newSide, true
    rig.avoidDir, rig.avoidUntil, rig.progressGoal = nil, 0, nil
    return true
end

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

local function sampleAim(start, eye, requested, now)
    local viewChanged = requested and rig.aimEye and
        (math.abs(math.angleDifference(eye.y, rig.aimEye.y)) > 2 or
         math.abs(math.angleDifference(eye.p, rig.aimEye.p)) > 2)
    if not rig.nextAim or now >= rig.nextAim or requested ~= rig.aimRequested or viewChanged then
        local tr = trace.line(start, start + eye:getForward()*C.aimRange, worldTraceFilter)
        rig.aim, rig.aimRequested, rig.aimEye = tr.HitPos, requested, eye
        rig.nextAim = now + (requested and 0.05 or 0.2)
        setVector("AimPos", rig.aim)
    end
    return rig.aim
end

local function updateTorso(b, aim, requested, realVelocity, now)
    if rig.nextTorsoPose and now + 0.0001 < rig.nextTorsoPose then return end
    local dt = clamp(now - (rig.lastTorsoPose or (now - 0.05)), 0, 0.2)
    rig.lastTorsoPose, rig.nextTorsoPose = now, now + C.armPoseInterval
    local baseAngles = b:getAngles()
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

-- Keep the shoulder fixed on the torso and solve each arm in its local X/Z
-- plane. Explicit pitch-only angles avoid yaw/roll flips at vertical poses.
local function updateArms(b, requested, aim, blocked, now)
    if blocked then requested = false end
    local switched = requested ~= rig.armRequested
    if not rig.nextArmPose or now + 0.0001 >= rig.nextArmPose or switched or blocked then
        local poseDt = clamp(now - (rig.lastArmPose or (now - 0.025)), 0, switched and 0.025 or 0.2)
        rig.lastArmPose, rig.armRequested = now, requested
        rig.armBlend = math.approach(rig.armBlend, requested and 1 or 0, poseDt / C.armRaiseTime)
        local torso = rig.torso
        local localAim = torso:worldToLocal(aim)
        local alpha, step = clamp(poseDt*8, 0, 1), 240*poseDt
        local function planarPitch(v)
            return deg(math.atan2(-v.z, v.x))
        end
        local function smoothAngle(current, target)
            if not current then return target end
            local filtered = math.lerpAngle(alpha, current, target)
            return Angle(math.approachAngle(current.p, filtered.p, step),
                math.approachAngle(current.y, filtered.y, step),
                math.approachAngle(current.r, filtered.r, step))
        end
        local function aimGun(h, arm, sign)
            local shoulder = Vector(0, sign*55, 20)
            local rest = Angle(C.armRestPitch, 0, 0)
            local restSpan = (Vector(0, 0, -1) + rest:getForward())*C.armLength
            local target = localAim - shoulder
            local targetPitch = clamp(deg(math.atan2(-target.z, math.max(0.001, target.x))), -89, 89)
            local restPitch = planarPitch(restSpan)
            local wantedPitch = restPitch + math.angleDifference(targetPitch, restPitch)*rig.armBlend
            if switched and requested then
                local current = torso:worldToLocal(h:getPos()) - torso:worldToLocal(arm.shoulder:getPos())
                if current:getLength() > 1 then arm.posePitch = planarPitch(current) end
                arm.gunAngle = torso:worldToLocalAngles(h:getAngles())
            elseif requested and arm.worldDirection then
                local current = torso:worldToLocal(torso:getPos() + arm.worldDirection)
                if current:getLength() > 0.5 then arm.posePitch = planarPitch(current) end
            end
            arm.posePitch = arm.posePitch or wantedPitch
            local pitchDelta = math.angleDifference(wantedPitch, arm.posePitch)
            arm.posePitch = math.approachAngle(arm.posePitch, arm.posePitch + pitchDelta*alpha, step)
            local direction = Angle(arm.posePitch, 0, 0):getForward()
            local distance = clamp(restSpan:getLength()*(1-rig.armBlend) + C.armReach*rig.armBlend,
                1, 2*C.armLength - 0.1)
            local bend = Vector(direction.z, 0, -direction.x)
            local elbow = shoulder + direction*(distance*0.5)
                + bend*math.sqrt(math.max(0, C.armLength*C.armLength - distance*distance*0.25))
            local hand = shoulder + direction*distance
            local shoulderWorld, handWorld = torso:localToWorld(shoulder), torso:localToWorld(hand)
            arm.worldDirection = requested and norm(handWorld - shoulderWorld) or nil
            arm.shoulder:setPos(shoulderWorld)
            arm.shoulder:setAngles(torso:localToWorldAngles(Angle(planarPitch(elbow - shoulder), 0, 0)))
            arm.elbow:setPos(torso:localToWorld(elbow))
            arm.elbow:setAngles(torso:localToWorldAngles(Angle(planarPitch(hand - elbow), 0, 0)))
            h:setPos(handWorld)
            local gunDelta = localAim - hand
            local gunTarget = gunDelta:getLength() > 1 and gunDelta:getAngle() or rest
            local gunWanted = math.lerpAngle(rig.armBlend, rest, gunTarget)
            arm.gunAngle = smoothAngle(arm.gunAngle, gunWanted)
            h:setAngles(torso:localToWorldAngles(arm.gunAngle))
            return math.abs(math.angleDifference(wantedPitch, arm.posePitch)) < 0.8
                and arm.gunAngle:getForward():dot(gunWanted:getForward()) > 0.9999
        end
        local torsoWorld = torso:getAngles()
        local lastTorso = rig.armPoseTorso
        local unchanged = requested and not switched and rig.armBlend >= 0.999 and rig.armSettled
            and rig.armPoseAim and lastTorso
            and math.abs(math.angleDifference(torsoWorld.p, lastTorso.p)) < 0.1
            and math.abs(math.angleDifference(torsoWorld.y, lastTorso.y)) < 0.1
            and math.abs(math.angleDifference(torsoWorld.r, lastTorso.r)) < 0.1
            and (localAim - rig.armPoseAim):getLength() < 0.25
        if not unchanged and (requested or rig.armBlend > 0 or not rig.armRestReady) then
            local leftSettled = aimGun(rig.gunLeft, rig.armLeft, 1)
            local rightSettled = aimGun(rig.gunRight, rig.armRight, -1)
            rig.armSettled, rig.armPoseAim, rig.armPoseTorso =
                requested and leftSettled and rightSettled, localAim, torsoWorld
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
        local torso = rig.torso
        local shoulder, hand = torso:worldToLocal(arm.shoulder:getPos()), torso:worldToLocal(h:getPos())
        local target = torso:worldToLocal(aim) - shoulder
        if target:getLength() <= C.armReach + 5 then return false end
        local armPlane = norm(Vector(hand.x - shoulder.x, 0, hand.z - shoulder.z))
        local aimPlane = norm(Vector(target.x, 0, target.z))
        local gunDirection = norm(aim - h:getPos())
        return not armPlane:isZero() and not aimPlane:isZero() and not gunDirection:isZero()
            and armPlane:dot(aimPlane) > 0.985
            and h:getAngles():getForward():dot(gunDirection) > 0.985
    end
    local leftReady = gunReady(rig.gunLeft, rig.armLeft)
    local rightReady = gunReady(rig.gunRight, rig.armRight)
    local fl = leftReady and safeFireFrom(rig.gunLeft, aim)
    local fr = rightReady and safeFireFrom(rig.gunRight, aim)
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
        rig = {parts = p, holos = {}, holoLookup = {}, saved = {}, building = true, sampleTime = now,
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
        rig.editing, rig.placed, rig.speed = true, false, 0
        rig.sampleTime, rig.lastProgress, rig.previousPos = now, now, nil
        rig.switch, rig.recoverRequested, rig.progressGoal = nil, false, nil
        rig.stillAnchor, rig.stillSince, rig.stillWoken = nil, nil, false
        rig.moveDir, rig.avoidDir, rig.nextNavProbe = nil, nil, nil
        if not b:isPlayerHolding() and not b:isFrozen() then
            b:setFrozen(true)
            b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
        end
        stopOutputs(true)
        setStatus("Edit mode: movement and fire paused")
        return
    end
    if rig.editing then
        rig.editing, rig.armRestReady = false, false
        rig.nextArmPose, rig.nextTorsoPose, rig.nextAim, rig.lastLegPose = nil, nil, nil, nil
        rig.lastArmPose = now
        rig.glideVelocity, rig.torsoVelocity, rig.lastProgress, rig.sampleTime = Vector(0, 0, 0), nil, now, now
        rig.nextSideSwitch = now + math.random(C.sideSwitchMin, C.sideSwitchMax)
    end
    setNormal("Editing", 0)
    if not valid(ply) or not ply:isAlive() or b:isPlayerHolding() then
        rig.placed, rig.armBlend, rig.speed = false, 0, 0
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
    local chipParent = chip():getParent()
    if not valid(chipParent) then chipParent = nil end
    local carrierParent = chipParent and chipParent:getParent() or nil
    if not valid(carrierParent) then carrierParent = nil end
    local ignored = wire.ports.IgnoreEntity
    if not valid(ignored) or ignored:isPlayer() or ignored:isNPC() or ignored:getClass() == "worldspawn" then
        ignored = nil
    end
    if ignored ~= rig.ignoreEntity then
        rig.ignoreEntity = ignored
        rig.filterUntil, rig.nextNavProbe, rig.groundSamplePos = nil, nil, nil
        rig.avoidDir, rig.avoidUntil, rig.navReason = nil, nil, nil
        rig.recoverRequested, rig.recoverSince, rig.lastProgress = false, nil, now
        rig.stillAnchor, rig.stillSince, rig.stillWoken = nil, nil, false
    end
    if chipParent ~= rig.filterChipParent or carrierParent ~= rig.filterCarrierParent then
        rig.filterChipParent, rig.filterCarrierParent = chipParent, carrierParent
        rig.filterUntil, rig.nextWeldScan, rig.nextNavProbe = nil, nil, nil
        rig.avoidDir, rig.avoidUntil, rig.navReason = nil, nil, nil
    end
    if not rig.nextWeldScan or now >= rig.nextWeldScan then
        rig.welded = scanWelds(b)
        rig.nextWeldScan = now + 1
    end
    if not rig.filterUntil or now >= rig.filterUntil then
        rig.groundFilter = buildFilter(true, true)
        rig.collisionFilter = buildFilter(false, true)
        rig.landingFilter = buildFilter(false, false)
        rig.filterUntil = now + C.filterInterval
    end
    local groundFilter, collisionFilter, landingFilter = rig.groundFilter, rig.collisionFilter, rig.landingFilter
    local function prune(filter)
        for i = #filter, 1, -1 do
            if not valid(filter[i]) then table.remove(filter, i) end
        end
    end
    prune(groundFilter)
    prune(collisionFilter)
    prune(landingFilter)
    -- Probe through processor and explosive hitboxes to the surface below.
    -- Keep this separate from the collision filter and strict teleport checks.
    groundFilter = traceFilterWithout(groundFilter, true)
    updateStage = "navigation"
    local pos, yaw = b:getPos(), b:getAngles().y
    local playerPos = ply:getPos()
    local relative = horiz(pos - playerPos)
    local distance = relative:getLength()
    local eyePos, eyeAngles = ply:getEyePos(), ply:getEyeAngles()
    local usingCamera = now - cameraTime < 0.3 and cameraPos and cameraAng
        and (cameraPos - eyePos):getLength() <= 2048 and true or false
    if rig.usingCamera ~= usingCamera then rig.nextAim = nil end
    rig.usingCamera = usingCamera
    if usingCamera then eyePos, eyeAngles = cameraPos, cameraAng end
    local eyeYaw = eyeAngles.y
    if not rig.formationHeading then rig.formationHeading = eyeYaw end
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
        local dest = teleportCandidate(ply, pos, not tooFar, groundFilter, landingFilter, now)
        if dest then
            pos = dest
            yaw = eyeYaw - C.forwardYawOffset
            moveBase(pos, yaw)
            rig.placed, rig.speed, rig.following, rig.evading = true, 0, false, false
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

    if not rig.placed then
        local stand, reason = standingAt(pos.x, pos.y, pos.z, groundFilter)
        rig.placeReason = reason
        local clear = stand and hullClear(stand, stand, collisionFilter) and hullClear(pos, stand, collisionFilter)
        if stand and not clear then rig.placeReason = "placement hull blocked" end
        -- A reload may start already standing inside another processor. Permit
        -- only a small local placement in that case; never relax teleport checks.
        if stand and not clear and (stand - pos):getLength() <= C.maxStep then
            clear = movementHullClear(stand, stand, collisionFilter) and movementHullClear(pos, stand, collisionFilter)
        end
        if clear then
            pos = stand
            moveBase(pos, yaw)
            rig.placed, resetFeet = true, true
        end
    end
    local realDelta = rig.previousPos and horiz(pos - rig.previousPos) or Vector(0, 0, 0)
    if resetFeet then realDelta = Vector(0, 0, 0) end
    rig.previousPos = pos
    if resetFeet or not rig.groundSamplePos or now >= (rig.nextGroundSample or 0)
        or (pos - rig.groundSamplePos):getLength() > 1 then
        rig.groundSample, rig.groundReason, rig.groundEntity = floorAt(pos, groundFilter)
        rig.groundSamplePos = pos
        rig.nextGroundSample = now + 0.1
    end
    local groundZ = rig.groundSample
    local heightError = groundZ and pos.z - (groundZ + C.standHeight - C.offset.z) or nil
    local grounded = rig.placed and heightError ~= nil and math.abs(heightError) < C.maxStep + 2
    local groundDiagnostic = rig.groundReason or (heightError and string.format("height delta %.1f, ground %s", heightError, rig.groundEntity or "unknown")) or "no sample"
    if not grounded then
        rig.unplacedSince = rig.unplacedSince or now
        if now - rig.unplacedSince >= C.recoveryDelay then rig.recoverRequested = true end
    else
        rig.unplacedSince = nil
    end

    local home = flankPoint(playerPos, forward, right, rig.side)
    if grounded and rig.nearOwner and not rig.evading and not rig.switch and not teleported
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
    if grounded and rig.nearOwner and not rig.evading and not rig.switch and not teleported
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
    if rig.recoverRequested and not tooFar and grounded and rig.recoverSince
        and now - rig.recoverSince >= 3 and goalDistance > C.positionResume then
        local probe = pos + norm(goalDelta)*math.min(C.avoidProbe, goalDistance)
        local candidate = standingAt(probe.x, probe.y, pos.z, groundFilter)
        local candidateDistance = candidate and horiz(candidate - playerPos):getLength() or 0
        if candidate and math.abs(candidate.z - pos.z) <= C.maxStep
            and candidateDistance >= math.min(distance, C.keepAway) - 0.01
            and movementHullClear(pos, candidate, collisionFilter) then
            rig.recoverRequested, rig.recoverSince = false, nil
            rig.lastProgress, rig.progressGoal, rig.netProgress = now, nil, 0
            rig.stillAnchor, rig.stillSince, rig.stillWoken = pos, now, false
        end
    end
    -- Independent watchdog recovers a stuck Base even if navigation stalls.
    local needsMotion = rig.evading or rig.switch or goalDistance > C.positionResume or not grounded
    if not needsMotion or teleported then
        rig.stillAnchor, rig.stillSince, rig.stillWoken = pos, now, false
    elseif not rig.stillAnchor or horiz(pos - rig.stillAnchor):getLength() >= C.stillDistance then
        rig.stillAnchor, rig.stillSince, rig.stillWoken = pos, now, false
    elseif not rig.recoverRequested and not tooFar then
        local stillFor = now - (rig.stillSince or now)
        if stillFor >= C.stillTimeout and not rig.stillWoken then
            b:setFrozen(true)
            b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
            rig.stillWoken, rig.avoidDir, rig.avoidUntil, rig.moveDir = true, nil, 0, nil
            rig.following, rig.lastProgress = true, now
        elseif stillFor >= C.stillTimeout*2 then
            rig.recoverRequested = true
        end
    end
    if rig.evading or rig.switch or goalDistance > C.positionResume then rig.following = true end
    if not rig.evading and not rig.switch and goalDistance <= C.positionStop + 0.5 then rig.following = false end
    local travel, moving = Vector(0, 0, 0), false
    if rig.following and grounded and not teleported and not rig.recoverRequested
        and distance <= C.teleportDistance and goalDistance > 0.01 then
        local dir = norm(goalDelta)
        local function respectsOwner(point)
            local newDistance = horiz(point - playerPos):getLength()
            if distance < C.keepAway then return newDistance >= distance - 0.01 end
            return newDistance >= C.keepAway
        end
        local function clearDirection(d, report)
            local point = pos + d*C.avoidProbe
            local candidate, reason = standingAt(point.x, point.y, pos.z, groundFilter)
            if not candidate then
                if report then rig.navReason = reason or "no ground at probe" end
                return false
            end
            if math.abs(candidate.z - pos.z) > C.maxStep then
                if report then rig.navReason = "step too high" end
                return false
            end
            if not respectsOwner(candidate) then
                if report then rig.navReason = "player too close" end
                return false
            end
            local clear, tr = movementHullClear(pos, candidate, collisionFilter)
            if report and not clear then rig.navReason = hullReason(tr) end
            return clear
        end
        local goalDirection = dir
        local goalChanged = rig.navGoal and rig.navGoal:dot(goalDirection) < 0.97
        if not rig.nextNavProbe or now >= rig.nextNavProbe or goalChanged then
            rig.navReason = nil
            if rig.avoidUntil and now < rig.avoidUntil and clearDirection(rig.avoidDir) then
                dir = rig.avoidDir
            elseif not clearDirection(dir, true) then
                local heading = dir:getAngle().y
                local found = false
                for _, angle in ipairs({45, -45, 90, -90, 135, -135, 180}) do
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
        local candidate, reason
        if not dir:isZero() then candidate, reason = standingAt(nextXY.x, nextXY.y, pos.z, groundFilter) end
        local clear = false
        if candidate and math.abs(candidate.z - pos.z) <= C.maxStep and respectsOwner(candidate) then
            local tr
            clear, tr = movementHullClear(pos, candidate, collisionFilter)
            if not clear then rig.navReason = hullReason(tr) end
        elseif not dir:isZero() then
            rig.navReason = reason or (not candidate and "no ground at step"
                or math.abs(candidate.z - pos.z) > C.maxStep and "step too high" or "player too close")
        end
        if clear then
            travel = candidate - pos
            pos, moving = candidate, horiz(travel):getLength() > 0.01
        else
            rig.speed = 0
            if not dir:isZero() then rig.nextNavProbe, rig.moveDir = nil, nil end
        end

        if not rig.lastProgress then rig.lastProgress = now end
        if not rig.progressGoal or horiz(target - rig.progressGoal):getLength() > C.progressGoalChange then
            rig.progressGoal, rig.netProgress = target, 0
        end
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
    local requested = not teleported and ((keyDown and now - keyTime < 0.35) or wire.ports.FireCommand ~= 0)
    local aim = sampleAim(eyePos, eyeAngles, requested, now)
    local faceYaw = nil
    local aimDelta = horiz(aim - pos)
    if requested and aimDelta:getLength() > 2 then faceYaw = aimDelta:getAngle().y
    elseif rig.nearOwner then faceYaw = eyeYaw
    elseif realDelta:getLength() > math.max(0.02, dt*5) then faceYaw = realDelta:getAngle().y
    else faceYaw = eyeYaw end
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
        updateGlide(b, body, legDt, dt > 0 and realDelta*(1/dt) or Vector(0, 0, 0), resetFeet, now)
        rig.lastLegPose, rig.legPosePos, rig.legPoseYaw = now, actualPos, actualYaw
        if terrainDue or resetFeet then rig.nextLegTerrain = now + C.footProbeInterval end
    end
    updateStage = "torso and arms"
    updateTorso(b, aim, requested, dt > 0 and realDelta*(1/dt) or Vector(0, 0, 0), now)
    updateArms(b, requested, aim, teleported, now)
    setNormal("Active", 1)
    setNormal("Grounded", grounded and 1 or 0)
    setNormal("Moving", moving and 1 or 0)
    if distance > C.teleportDistance and not teleported then
        setStatus("Owner far; searching for a safe teleport")
    elseif not rig.placed then
        setStatus("Cannot place Base: " .. (rig.placeReason or "unknown") .. "; " .. groundDiagnostic)
    elseif not grounded then
        setStatus("Ground: " .. groundDiagnostic .. (rig.recoverRequested and "; recovering" or ""))
    elseif rig.recoverRequested and not teleported then
        setStatus("Recovery: " .. (rig.navReason or "no motion"))
    elseif rig.stillWoken and needsMotion and not moving then
        setStatus("No motion: " .. (rig.navReason or "unknown") .. "; attempting recovery")
    elseif rig.following and not moving then
        setStatus("Path blocked: " .. (rig.navReason or "unknown"))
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
