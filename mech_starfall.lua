--@name ACVD autonomous mech - experimental Starfall base
--@author E2 original: Naki; autonomous Starfall adaptation
--@shared

--[[
Автономная база меха; Wiremod + StarfallEx. Сначала СОХРАНИТЕ ДУБЛИКАТ.
https://thegrb93.github.io/StarfallEx/
https://github.com/thegrb93/StarfallEx/tree/master/lua/starfall

1. Создайте ОДИН Starfall-чип. Инструментом Wire выберите на нём вход Base,
   затем на отдельном физическом пропе выход Create Entity / entity. Отпустите
   проп физганом. Enable оставьте неподключённым для автозапуска; при подключении
   Enable=1 включает, Enable=0 выключает. Disable=1 всегда выключает меха.
2. Чип временно замораживает Base и плавно перемещает его физический объект:
   на плоской земле корпус скользит, ноги делают попеременные шаги. Это не
   свободная физическая симуляция: не приваривайте Base к карте или отдельным
   физически закреплённым пропам. Декор лучше присоединять через parenting.
   При штатном выключении исходное состояние заморозки Base восстанавливается.
3. Когда владелец далеко, мех ищет свободное место на земле рядом и телепортируется
   туда. Если свободного места нет, он ждёт и повторяет поиск; в игрока не телепортируется.
   Локальный обход препятствий ограничен, navmesh нет. Настройки находятся ниже.
4. При удержании F ОБЕ руки поднимаются и наводятся на взгляд владельца; только
   после подъёма на Wire-выходы FireLeft и FireRight подаётся 1. Fire = их ИЛИ.
   Подключите эти NORMAL-выходы к входам стрельбы вашего оружия вручную. Можно
   подавать FireCommand=1 вместо F. Чип не создаёт оружие и не подключает его сам.
   Для F разрешите владельцу клиентское permission input. Фонарик тоже может включаться.
5. Pelvis, LHip, LThigh, LFoot, RHip, RThigh, RFoot и GunLeft/GunRight -
   НЕОБЯЗАТЕЛЬНЫЕ ENTITY-входы для ваших пропов, как в E2. Настраивайте их при
   выключенном мехе. Если части нет, чип покажет простую голограмму. Оси и размеры
   реальных моделей могут потребовать настройки offset и размеров ниже. Все детали
   должны быть разными, принадлежащими вам и без мешающих физических связей.
   BonePelvis, BoneLHip, BoneLKnee, BoneLFoot, BoneRHip, BoneRKnee, BoneRFoot,
   BoneGunLeft/BoneGunRight - ENTITY-выходы шарниров. Все ноги визуальные.
6. При изменении входов, удалении или перекомпиляции сначала выключите чип.
   Исходные родители деталей восстанавливаются без bone/attachment привязок.
   При ошибке/потере прав восстановление может не выполниться.

Нужны права wire.setInputs, wire.setOutputs, wire.getInputs, hologram.create,
hologram.setRenderProperty, entities.setParent, entities.enableMotion,
entities.setPos, entities.setAngles и entities.setVelocity. Смотрите Status и чат.
Проверка от выстрела через владельца не учитывает смещённое дуло и не гарантирует
безопасность; перед подключением оружия тестируйте на пустой карте.
]]

local C = {
    offset = Vector(0, 0, -25),
    height = 100, standHeight = (100 + 4) * 1.1,
    legWidth = 45, stanceWidth = 70, kneeForward = 15,
    thigh = 60, shin = 50, footGroundOffset = 10,
    hipForward = 0, hipHeight = 0, hipSide = 0,
    kneeOffset = 0, footOffset = 0,
    armOffset = Vector(-5, 0, -20),
    armRight = Vector(-5, -80, 60), armLeft = Vector(-5, 80, 60),
    followStop = 260, followResume = 360, maxSpeed = 155, acceleration = 300,
    turnSpeed = 220, forwardYawOffset = 0, -- поворот модели, если +X не её перед
    avoidProbe = 90, avoidLock = 0.7,
    groundProbe = 450, maxStep = 22, maxSlope = 0.70,
    stepHeight = 25, stepDistance = 18, stepTime = 0.38, stepLead = 18,
    teleportDistance = 2200, teleportRadius = 340, teleportRetry = 2,
    armRaiseTime = 0.25, aimRange = 16000, muzzleOwnerSafety = true,
}

if CLIENT then
    if player() ~= owner() then return end
    setupPermissionRequest({"input"}, "Разрешить F для управления огнём меха", true)
    timer.create("mech_fire_key", 0.1, 0, function()
        local down = hasPermission("input") and input.isKeyDown(KEY.F)
        net.start("mech_fire")
        net.writeBool(down and true or false)
        net.send()
    end)
    return
end

wire.adjustInputs(
    {"Enable", "Disable", "FireCommand", "Base", "Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight"},
    {"NORMAL", "NORMAL", "NORMAL", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY"}
)
wire.adjustOutputs(
    {"Active", "Grounded", "Moving", "Fire", "FireLeft", "FireRight", "Aimed", "Teleported", "AimPos", "TargetPos", "Status",
     "BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot", "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight"},
    {"NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "VECTOR", "VECTOR", "STRING",
     "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY", "ENTITY"}
)

local keyDown, keyTime = false, -100
net.receive("mech_fire", function(_, sender)
    if sender ~= owner() then return end
    keyDown = net.readBool()
    keyTime = timer.curtime()
end)

local rig, failed, wasEnabled = nil, false, false
local clamp, deg = math.clamp, math.deg
local function valid(e) return e ~= nil and e:isValid() end
local function horiz(v) return Vector(v.x, v.y, 0) end
local function norm(v)
    if v:getLength() < 0.001 then return Vector(0, 0, 0) end
    return v:getNormalized()
end
local lastStatus, lastPrinted = nil, nil
local lastStatusPrint = -100
local function setStatus(s)
    if s ~= lastStatus then
        lastStatus = s
        wire.ports.Status = s
    end
end
local function reportStatus()
    if lastStatus ~= lastPrinted and timer.curtime() - lastStatusPrint >= 2 then
        lastStatusPrint, lastPrinted = timer.curtime(), lastStatus
        pcall(print, "[Mech] " .. lastStatus)
    end
end
local boneNames = {"BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot",
    "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight"}
local function clearBoneOutputs()
    for _, name in ipairs(boneNames) do wire.ports[name] = entity(-1) end
end
local function stopOutputs()
    wire.ports.Active = 0
    wire.ports.Grounded = 0
    wire.ports.Moving = 0
    wire.ports.Fire = 0
    wire.ports.FireLeft = 0
    wire.ports.FireRight = 0
    wire.ports.Aimed = 0
    wire.ports.Teleported = 0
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
    if not valid(h) then error("Не удалось создать hologram") end
    rig.holos[#rig.holos + 1] = h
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
    if not valid(b) then return nil, "Подключите физический проп к входу Base" end
    if b == chip() or b:isPlayer() or b:isNPC() or b:getClass() == "worldspawn" then return nil, "Base должен быть отдельным пропом" end
    if valid(b:getParent()) then return nil, "У Base не должно быть родителя" end
    if not b:isValidPhys() then return nil, "У Base нет физического объекта" end
    if b:isPlayerHolding() then return nil, "Отпустите Base физганом" end
    p.Base, seen[b] = b, true
    local optional = {"Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight"}
    for _, name in ipairs(optional) do
        local e = wire.ports[name]
        if valid(e) then
            if e == chip() or e:isPlayer() or e:isNPC() or e:getClass() == "worldspawn" or seen[e] then
                return nil, "Нужны разные пропы, не игроки и не карта: " .. name
            end
            seen[e] = true
            p[name] = e
        end
    end
    return p
end

-- The zero-scale holograms are the E2-style joints. They stay networked so
-- parented children can follow them; preview geometry is a separate hologram.
local function preview(parent, localPos, size)
    local h = makeHolo(parent:localToWorld(localPos), parent:getAngles(), parent)
    h:setSize(size)
    return h
end
local function requiredHolos(p)
    local n = 11 -- pelvis, 4 joints per leg, 2 gun mounts
    for _, name in ipairs({"Pelvis", "LHip", "LThigh", "LFoot", "RHip", "RThigh", "RFoot"}) do
        if not p[name] then n = n + 1 end
    end
    if not p.GunLeft then n = n + 1 end
    if not p.GunRight then n = n + 1 end
    return n
end
local function setup(p)
    local b = p.Base
    local body = partJoint(p.Pelvis, b, b:localToWorld(C.offset), b:getAngles())
    rig.body = body
    if not p.Pelvis then preview(body, Vector(0, 0, 0), Vector(30, C.legWidth*2, 18)) end
    local function leg(hip, thigh, foot, side)
        local root = joint(body, body:localToWorld(Vector(C.hipForward, side * (C.legWidth + C.hipSide), -C.hipHeight)), body:getAngles())
        local upper = partJoint(hip, root, root:getPos(), root:getAngles())
        local lower = partJoint(thigh, upper, upper:localToWorld(Vector(C.kneeOffset, 0, C.thigh)), upper:getAngles())
        local toe = partJoint(foot, lower, lower:localToWorld(Vector(C.footOffset, 0, C.shin)), lower:getAngles())
        if not hip then preview(upper, Vector(C.kneeOffset/2, 0, C.thigh/2), Vector(14, 14, C.thigh)) end
        if not thigh then preview(lower, Vector(C.footOffset/2, 0, C.shin/2), Vector(12, 12, C.shin)) end
        if not foot then preview(toe, Vector(7, 0, 0), Vector(28, 18, 8)) end
        return {root = root, upper = upper, lower = lower, toe = toe}
    end
    rig.left = leg(p.LHip, p.LThigh, p.LFoot, 1)
    rig.right = leg(p.RHip, p.RThigh, p.RFoot, -1)
    rig.gunLeft = partJoint(p.GunLeft, b, b:localToWorld(C.armLeft + C.armOffset), b:localToWorldAngles(Angle(35, 25, 25)))
    rig.gunRight = partJoint(p.GunRight, b, b:localToWorld(C.armRight + C.armOffset), b:localToWorldAngles(Angle(35, -25, -25)))
    if not p.GunLeft then preview(rig.gunLeft, Vector(20, 0, 0), Vector(40, 12, 12)) end
    if not p.GunRight then preview(rig.gunRight, Vector(20, 0, 0), Vector(40, 12, 12)) end

    wire.ports.BonePelvis = body
    wire.ports.BoneLHip, wire.ports.BoneLKnee, wire.ports.BoneLFoot = rig.left.upper, rig.left.lower, rig.left.toe
    wire.ports.BoneRHip, wire.ports.BoneRKnee, wire.ports.BoneRFoot = rig.right.upper, rig.right.lower, rig.right.toe
    wire.ports.BoneGunLeft, wire.ports.BoneGunRight = rig.gunLeft, rig.gunRight
end

-- Add only valid entities: Starfall trace filters reject removed entities.
local function buildFilter(includeOwner)
    local list, seen = {}, {}
    local function add(e, depth)
        if not valid(e) or seen[e] or (not includeOwner and e:isPlayer()) then return end
        seen[e] = true
        list[#list + 1] = e
        if depth > 0 then
            for _, child in ipairs(e:getChildren()) do add(child, depth - 1) end
        end
    end
    add(chip(), 0)
    for _, e in pairs(rig.parts) do add(e, 4) end
    -- Weld-connected props are part of the contraption, not terrain.
    -- Do not filter the world, or the owner in the weapon safety trace.
    for _, e in ipairs(rig.welded or {}) do
        if valid(e) and e:getClass() ~= "worldspawn" and e ~= owner() then add(e, 2) end
    end
    for _, e in ipairs(rig.holos) do add(e, 0) end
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
    if not phys:isValid() then error("У Base нет физического объекта") end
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

local function footHome(body, side, groundFilter)
    local p = body:localToWorld(Vector(C.kneeForward, side*C.stanceWidth, -C.height))
    local z = floorAt(p, groundFilter)
    if z then return Vector(p.x, p.y, z + C.footGroundOffset) end
    return p
end

-- One foot stays planted in world space while the other swings and replants.
local function updateLegs(body, now, velocity, groundFilter, reset)
    local left, right = rig.left, rig.right
    local lh = footHome(body, 1, groundFilter)
    local rh = footHome(body, -1, groundFilter)
    if reset or not left.footPos or not right.footPos then
        left.footPos, right.footPos, rig.step = lh, rh, nil
        rig.nextLeg = 1
    end
    local step = rig.step
    if step then
        local t = clamp((now - step.start) / C.stepTime, 0, 1)
        local blend = t*t*(3 - 2*t)
        step.leg.footPos = step.from + (step.to - step.from)*blend
            + Vector(0, 0, math.sin(t*math.pi)*C.stepHeight)
        if t >= 1 then
            step.leg.footPos = step.to
            rig.step = nil
            rig.nextLeg = step.side == 1 and -1 or 1
        end
    end
    if not rig.step then
        local eL = horiz(left.footPos - lh):getLength()
        local eR = horiz(right.footPos - rh):getLength()
        if math.max(eL, eR) > C.stepDistance then
            local side = rig.nextLeg
            if side == 1 and eL < C.stepDistance * 0.5 then side = -1 end
            if side == -1 and eR < C.stepDistance * 0.5 then side = 1 end
            local leg, home = side == 1 and left or right, side == 1 and lh or rh
            local lead = norm(horiz(velocity)) * math.min(C.stepLead, horiz(velocity):getLength()*C.stepTime*0.5)
            local target = home + lead
            local floorZ = floorAt(target, groundFilter)
            if floorZ then
                target = Vector(target.x, target.y, floorZ + C.footGroundOffset)
                rig.step = {leg = leg, side = side, from = leg.footPos, to = target, start = now}
            end
        end
    end
    ik(left, left.footPos)
    ik(right, right.footPos)
    local footAng = Angle(0, body:getAngles().y, 0)
    left.toe:setAngles(footAng)
    right.toe:setAngles(footAng)
end

-- Trace one candidate per update. Never blacklist the owner in the occupancy
-- hull; other players and props also block the destination.
local function teleportCandidate(b, ply, pos, groundFilter, collisionFilter, now)
    if now < (rig.nextTeleport or 0) then return nil end
    local away = norm(horiz(pos - ply:getPos()))
    if away:isZero() then away = Vector(1, 0, 0) end
    local heading = away:getAngle().y + rig.teleportIndex*45
    local direction = Angle(0, heading, 0):getForward()
    local point = ply:getPos() + direction*C.teleportRadius
    local dest = standingAt(point.x, point.y, ply:getPos().z + 100, groundFilter)
    rig.teleportIndex = rig.teleportIndex + 1
    if rig.teleportIndex >= 8 then
        rig.teleportIndex = 0
        rig.nextTeleport = now + C.teleportRetry
    end
    if dest and hullClear(dest, dest, collisionFilter) then return dest end
    return nil
end

local function updateArms(b, ply, dt, groundFilter, collisionFilter, blocked)
    local requested = (keyDown and timer.curtime() - keyTime < 0.35) or wire.ports.FireCommand ~= 0
    if blocked then requested = false end
    rig.armBlend = math.approach(rig.armBlend, requested and 1 or 0, dt / C.armRaiseTime)
    local eye = ply:getEyeAngles()
    local start = ply:getEyePos()
    local aimTrace = trace.line(start, start + eye:getForward()*C.aimRange, groundFilter)
    local aim = aimTrace.HitPos
    wire.ports.AimPos = aim
    local function aimGun(h, offset, stow)
        h:setPos(b:localToWorld(offset + C.armOffset))
        local rest = b:localToWorldAngles(stow)
        local dir = aim - h:getPos()
        local target = dir:getLength() > 1 and dir:getAngle() or rest
        h:setAngles(math.lerpAngle(rig.armBlend, rest, target))
    end
    aimGun(rig.gunLeft, C.armLeft, Angle(35, 25, 25))
    aimGun(rig.gunRight, C.armRight, Angle(35, -25, -25))
    local ready = requested and rig.armBlend >= 0.999
    local fl = ready and safeFireFrom(rig.gunLeft, aim, collisionFilter)
    local fr = ready and safeFireFrom(rig.gunRight, aim, collisionFilter)
    wire.ports.Aimed = ready and 1 or 0
    wire.ports.FireLeft = fl and 1 or 0
    wire.ports.FireRight = fr and 1 or 0
    wire.ports.Fire = (fl or fr) and 1 or 0
end

local function update()
    local now = timer.curtime()
    local okWire, connected = pcall(wire.isConnected, chip(), "Enable")
    if not okWire then
        if rig then cleanup() end
        stopOutputs()
        setStatus("Нет доступа wire.getInputs: " .. tostring(connected))
        return
    end
    local enabled = wire.ports.Disable == 0 and (not connected or wire.ports.Enable ~= 0)
    if not enabled then
        if rig then cleanup() end
        stopOutputs()
        setStatus("Выключен")
        wasEnabled, failed = false, false
        return
    end
    if not wasEnabled then failed = false end
    wasEnabled = true
    if failed then stopOutputs() return end
    if not rig then
        local p, why = collectInputs()
        if not p then stopOutputs() setStatus(why) return end
        if hologram.hologramsLeft() < requiredHolos(p) then
            stopOutputs() setStatus("Недостаточно квоты hologram: требуется " .. requiredHolos(p)) return
        end
        local b = p.Base
        local mins, maxs = b:obbMins(), b:obbMaxs()
        local halfX = math.max(math.abs(mins.x), math.abs(maxs.x))
        local halfY = math.max(math.abs(mins.y), math.abs(maxs.y))
        local radius = math.max(8, math.sqrt(halfX*halfX + halfY*halfY))
        rig = {parts = p, holos = {}, saved = {}, building = true, sampleTime = now,
            baseWasFrozen = b:isFrozen(), baseManaged = true, armBlend = 0, speed = 0,
            teleportIndex = 0, following = false, placed = false,
            hullMin = Vector(-radius, -radius, mins.z + 1),
            hullMax = Vector(radius, radius, maxs.z)}
        b:setFrozen(true)
        b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
        rig.builder = coroutine.create(function() setup(p) end)
        stopOutputs()
        setStatus("Создание костей...")
    end
    if rig.building then
        if valid(rig.parts.Base) and rig.parts.Base:isPlayerHolding() then
            stopOutputs()
            setStatus("Отпустите Base для создания костей")
            return
        end
        for _, part in pairs(rig.parts) do
            if not valid(part) then
                cleanup() failed = true stopOutputs()
                setStatus("Деталь удалена при создании костей; перезапустите меха")
                return
            end
        end
        local ok, err = pcall(coroutine.resume, rig.builder)
        if not ok then
            cleanup() failed = true stopOutputs()
            setStatus("Ошибка установки: " .. tostring(err))
            return
        end
        if coroutine.status(rig.builder) ~= "dead" then return end
        rig.builder, rig.building = nil, false
        rig.sampleTime = now
    end
    local p, b, ply = rig.parts, rig.parts.Base, owner()
    local bad = not valid(b)
    for _, part in pairs(p) do if not valid(part) then bad = true end end
    for _, h in ipairs(rig.holos) do if not valid(h) then bad = true end end
    if bad or not b:isValidPhys() then
        cleanup() failed = true stopOutputs()
        setStatus("Деталь удалена: переключите Enable или Disable для перезапуска")
        return
    end
    if not valid(ply) or not ply:isAlive() or b:isPlayerHolding() then
        rig.placed, rig.step, rig.armBlend, rig.speed = false, nil, 0, 0
        stopOutputs()
        setStatus("Ожидание: владелец мёртв или Base удерживается")
        return
    end
    if not b:isFrozen() then
        b:setFrozen(true)
        b:getPhysicsObject():setVelocity(Vector(0, 0, 0))
        rig.placed = false
    end
    local dt = clamp(now - rig.sampleTime, 0, 0.1)
    rig.sampleTime = now
    if not rig.nextWeldScan or now >= rig.nextWeldScan then
        rig.welded = b:getAllConstrained({Weld = true})
        rig.nextWeldScan = now + 1
    end
    local groundFilter, collisionFilter = buildFilter(true), buildFilter(false)
    local pos, yaw = b:getPos(), b:getAngles().y
    local playerPos = ply:getPos()
    local distance = horiz(playerPos - pos):getLength()
    wire.ports.TargetPos = playerPos
    wire.ports.Teleported = 0
    local resetFeet, teleported = false, false
    if distance > C.teleportDistance then
        local dest = teleportCandidate(b, ply, pos, groundFilter, collisionFilter, now)
        if dest then
            pos = dest
            local facing = horiz(playerPos - pos)
            if not facing:isZero() then yaw = facing:getAngle().y - C.forwardYawOffset end
            moveBase(pos, yaw)
            rig.placed, rig.speed, rig.step, rig.following = true, 0, nil, false
            rig.nextTeleport = now + C.teleportRetry
            rig.teleportIndex = 0
            wire.ports.Teleported = 1
            resetFeet, teleported = true, true
            distance = horiz(playerPos - pos):getLength()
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
    local groundZ = floorAt(pos, groundFilter)
    local grounded = rig.placed and groundZ ~= nil and math.abs(pos.z - (groundZ + C.standHeight - C.offset.z)) < C.maxStep + 2
    local moving = false
    if distance > C.followResume then rig.following = true end
    if distance < C.followStop then rig.following = false end
    local travel = Vector(0, 0, 0)
    if rig.following and grounded and not teleported and distance <= C.teleportDistance then
        local dir = norm(horiz(playerPos - pos))
        local function clearDirection(d)
            local point = pos + d*C.avoidProbe
            local candidate = standingAt(point.x, point.y, pos.z, groundFilter)
            return candidate and math.abs(candidate.z - pos.z) <= C.maxStep
                and hullClear(pos, candidate, collisionFilter)
        end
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
        local goalYaw = not dir:isZero() and dir:getAngle().y - C.forwardYawOffset or yaw
        yaw = math.approachAngle(yaw, goalYaw, C.turnSpeed*dt)
        local yawError = math.abs(math.angleDifference(goalYaw, yaw))
        -- Never translate backwards while turning to face the direction of travel.
        if yawError < 45 then
            rig.speed = math.approach(rig.speed, C.maxSpeed, C.acceleration*dt)
            local length = math.min(rig.speed*dt, math.max(0, distance - C.followStop))
            local nextXY = pos + dir*length
            local candidate = standingAt(nextXY.x, nextXY.y, pos.z, groundFilter)
            if candidate and math.abs(candidate.z - pos.z) <= C.maxStep
                and hullClear(pos, candidate, collisionFilter) then
                travel = candidate - pos
                pos, moving = candidate, horiz(travel):getLength() > 0.01
            else
                rig.speed = 0
            end
        else rig.speed = 0 end
        moveBase(pos, yaw)
    else
        rig.speed = 0
    end
    local body = rig.body
    body:setPos(b:localToWorld(C.offset))
    body:setAngles(Angle(0, yaw, 0))
    updateLegs(body, now, dt > 0 and travel*(1/dt) or Vector(0, 0, 0), groundFilter, resetFeet)
    updateArms(b, ply, dt, groundFilter, collisionFilter, teleported)
    wire.ports.Active = 1
    wire.ports.Grounded = grounded and 1 or 0
    wire.ports.Moving = moving and 1 or 0
    if distance > C.teleportDistance and not teleported then
        setStatus("Поиск безопасного места для телепорта")
    elseif not rig.placed then
        setStatus("Не удалось поставить Base над землёй: проверьте препятствия")
    elseif not grounded then
        setStatus("Нет подходящей поверхности под Base")
    elseif rig.following and not moving then
        setStatus("Поворот или путь к игроку закрыт")
    else
        setStatus("Работает")
    end
end

stopOutputs()
clearBoneOutputs()
setStatus("Подключите физический проп к входу Base")
timer.create("mech_update", 0.05, 0, function()
    local ok, err = pcall(update)
    if not ok then
        cleanup()
        failed = true
        pcall(stopOutputs)
        pcall(setStatus, "Ошибка обновления: " .. tostring(err))
    end
    pcall(reportStatus)
end)
hook.add("removed", "mech_cleanup", function() cleanup() pcall(stopOutputs) end)
