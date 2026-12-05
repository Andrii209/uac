--@name ACVD autonomous mech - experimental Starfall base
--@author E2 original: Naki; autonomous Starfall adaptation
--@shared

--[[
АВТОНОМНЫЙ МЕХ, версия с автоматически созданными костями.
Перед тестом сохраните дубликат: подключённые детали временно перепривязываются.
Нужны Wiremod и StarfallEx: https://thegrb93.github.io/StarfallEx/
Исходники API: https://github.com/thegrb93/StarfallEx/tree/master/lua/starfall

БЫСТРЫЙ ТЕСТ (пустая карта, без оружия):
1. Поставьте ОДИН Starfall процессор с этим файлом. Base - физический проп,
   не сам процессор. Отпустите его физганом, разморозьте, включите гравитацию.
   Он должен свободно двигаться, не быть приварен к карте или замороженным пропам.
2. Инструментом Wire выберите на чипе вход Base, затем наведитесь на базовый
   проп и выберите на нём выход Create Entity (или entity). Оставьте Enable
   НЕПОДКЛЮЧЁННЫМ: чип запустится сам и создаст кости и простые ноги.
   Если Enable подключён, значение 1 запускает, 0 останавливает меха. Вход
   Disable=1 также всегда останавливает его. Это аварийный выключатель.
   Разрешение wire.getInputs необходимо для определения подключения Enable.
3. Встаньте примерно в 500 единицах от базы. Мех попробует подняться и следовать
   за владельцем. Выходы Status, Active и Grounded показывают причину ожидания.
   Основные смены Status также печатаются владельцу в чат.
4. Чип создаёт невидимые шарниры BonePelvis, BoneLHip, BoneLKnee, BoneLFoot,
   BoneRHip, BoneRKnee, BoneRFoot, BoneGunLeft, BoneGunRight, выданные как
   Wire ENTITY-выходы. Видимые простые ноги - демонстрация этих костей.
5. Необязательно: подключите ваши ENTITY-детали Pelvis, LHip, LThigh, LFoot,
   RHip, RThigh, RFoot, GunLeft и GunRight к входам чипа ПРИ ОТКЛЮЧЁННОМ
   мехе; чип перепривяжет их к костям при запуске, как E2. Каждый неуказанный
   сегмент заменяется простой голограммой. Визуальные пропы не должны иметь
   удерживающих их физических связей. Не подключайте один проп дважды и не
   прикрепляйте процессор к деталям, которые будут перепривязаны.
6. Оружие не создаётся: подключите FireLeft/FireRight к Wire-входам оружия.
   Удерживайте F или подайте FireCommand=1. Для F дайте владельцу клиентское
   разрешение input; клиентская часть чипа должна быть загружена. F также может
   включать фонарь. Потеря связи отпускает F по таймауту. Привязка реального
   дула и разрешения самого оружия зависят от вашего аддона.
7. Выключите меха до замены входов, удаления, перекомпиляции или снятия прав.
   Штатное выключение восстанавливает родителей деталей, но не bone/attachment
   привязки. При аварии или потере прав восстановление не гарантировано.

Скелет и подвеска приближены к E2, но не идентичны. Физические ноги - только
визуальные голограммы, они не имеют коллизии. Navmesh и overboost отсутствуют;
обход стен локальный, ямы и сложные маршруты не распознаются. Встроенная
проверка линии огня не гарантирует безопасность, особенно для смещённого дула.
Нужны права wire.setInputs, wire.setOutputs, wire.getInputs,
hologram.create, hologram.setRenderProperty, entities.setParent и
entities.applyForce. На разных серверах ограничения могут отличаться.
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
    followDistance = 300, followDeadzone = 70, keepAway = 175,
    maxSpeed = 130, acceleration = 3.0, maxHorizontalAccel = 400,
    hoverGain = 5, hoverDamping = 4, maxVerticalAccel = 1200,
    groundRange = 210, stepHeight = 25, stepLength = 35, stepPeriod = 0.8,
    obstacleRange = 115, aimRange = 16000,
    angularGain = 14, angularDamping = 5, maxAngularAccel = 350,
    muzzleOwnerSafety = true,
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
    {"Active", "Grounded", "Moving", "FireLeft", "FireRight", "AimPos", "TargetPos", "Status",
     "BonePelvis", "BoneLHip", "BoneLKnee", "BoneLFoot", "BoneRHip", "BoneRKnee", "BoneRFoot", "BoneGunLeft", "BoneGunRight"},
    {"NORMAL", "NORMAL", "NORMAL", "NORMAL", "NORMAL", "VECTOR", "VECTOR", "STRING",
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
local function limit(v, n)
    local length = v:getLength()
    if length > n then return v * (n / length) end
    return v
end
local lastStatus = nil
local function setStatus(s)
    if s == lastStatus then return end
    lastStatus = s
    wire.ports.Status = s
    -- Printing is diagnostic only: print quota must never stop the controller.
    pcall(print, "[Mech] " .. s)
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
    wire.ports.FireLeft = 0
    wire.ports.FireRight = 0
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
    if b == chip() or b:isPlayer() or b:getClass() == "worldspawn" then return nil, "Base должен быть отдельным пропом" end
    if not b:isValidPhys() then return nil, "У Base нет физического объекта" end
    if b:isFrozen() or b:isPlayerHolding() then return nil, "Разморозьте Base и отпустите физган" end
    p.Base, seen[b] = b, true
    local optional = {"Pelvis", "LHip", "RHip", "LThigh", "RThigh", "LFoot", "RFoot", "GunLeft", "GunRight"}
    for _, name in ipairs(optional) do
        local e = wire.ports[name]
        if valid(e) then
            if e == chip() or e:isPlayer() or e:getClass() == "worldspawn" or seen[e] then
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

    wire.ports.BonePelvis = body
    wire.ports.BoneLHip, wire.ports.BoneLKnee, wire.ports.BoneLFoot = rig.left.upper, rig.left.lower, rig.left.toe
    wire.ports.BoneRHip, wire.ports.BoneRKnee, wire.ports.BoneRFoot = rig.right.upper, rig.right.lower, rig.right.toe
    wire.ports.BoneGunLeft, wire.ports.BoneGunRight = rig.gunLeft, rig.gunRight
end

-- Add only valid entities: Starfall trace filters reject removed entities.
local function buildFilter(includeOwner)
    local list, seen = {}, {}
    local function add(e, depth)
        if not valid(e) or seen[e] or (not includeOwner and e == owner()) then return end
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

local function footTarget(body, side, phase, dir, moving, filter)
    local nominal = body:localToWorld(Vector(C.kneeForward, side*C.stanceWidth, -C.height))
    local lift, fore = 0, 0
    if moving then
        fore = math.cos(phase * math.pi * 2) * C.stepLength
        if phase > 0.5 then lift = math.sin((phase - 0.5) * math.pi * 2) * C.stepHeight end
    end
    local target = nominal + dir * fore
    local start = target + Vector(0, 0, C.height)
    local tr = trace.hull(start, start - Vector(0, 0, C.height * 2), Vector(-10, -10, 0), Vector(10, 10, 0), filter)
    if tr.Hit and not tr.StartSolid then
        target = Vector(target.x, target.y, math.max(tr.HitPos.z + C.footGroundOffset, nominal.z - C.stepHeight) + lift)
    else
        target = target + Vector(0, 0, lift)
    end
    return target
end

local function safeFireFrom(h, aim, filter)
    if not valid(h) then return false end
    if not C.muzzleOwnerSafety then return true end
    local origin = h:getPos()
    if (aim - origin):getLength() < 1 then return false end
    local hit = trace.line(origin, aim, filter)
    return not hit.StartSolid and hit.Entity ~= owner()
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
        rig = {parts = p, holos = {}, saved = {}, phase = 0, nextSample = 0,
            sampleTime = now, force = Vector(0, 0, 0), torque = Vector(0, 0, 0), building = true}
        rig.builder = coroutine.create(function() setup(p) end)
        stopOutputs()
        setStatus("Создание костей...")
    end
    if rig.building then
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
    if not valid(ply) or not ply:isAlive() or b:isFrozen() or b:isPlayerHolding() then
        rig.force, rig.torque = Vector(0, 0, 0), Vector(0, 0, 0)
        rig.nextSample = 0
        stopOutputs()
        setStatus("Ожидание: владелец мёртв, Base заморожен или удерживается")
        return
    end
    -- Apply the last calculated forces every physics tick; expensive traces,
    -- aiming and animation run at 20 Hz rather than every tick.
    if now < rig.nextSample then
        b:applyForceCenter(rig.force)
        b:applyTorque(rig.torque)
        return
    end
    local dt = clamp(now - rig.sampleTime, 0, 0.1)
    rig.sampleTime = now
    rig.nextSample = now + 0.05
    if not rig.nextWeldScan or now >= rig.nextWeldScan then
        rig.welded = b:getAllConstrained({Weld = true})
        rig.nextWeldScan = now + 1
    end
    local filter = buildFilter(true)
    local muzzleFilter = buildFilter(false)
    local pos, vel = b:getPos(), b:getVelocity()
    local ground = trace.hull(pos, pos - Vector(0, 0, C.groundRange), Vector(-C.legWidth/2, -C.legWidth/2, 0), Vector(C.legWidth/2, C.legWidth/2, 0), filter)
    -- E2 measures from the pelvis offset rather than the base origin.
    local distance = pos.z - ground.HitPos.z + C.offset.z
    local grounded = ground.Hit and not ground.StartSolid and distance < C.standHeight + 25

    local eyeAng = ply:getEyeAngles()
    local ownerForward = norm(horiz(eyeAng:getForward()))
    if ownerForward:isZero() then ownerForward = Vector(1, 0, 0) end
    local target = ply:getPos() - ownerForward * C.followDistance
    wire.ports.TargetPos = target
    local delta = horiz(target - pos)
    local ownerDelta = horiz(pos - ply:getPos())
    local desired = Vector(0, 0, 0)
    if ownerDelta:getLength() < C.keepAway and ownerDelta:getLength() > 1 then
        desired = norm(ownerDelta) * C.maxSpeed
    elseif delta:getLength() > C.followDeadzone then
        desired = norm(delta) * math.min(C.maxSpeed, (delta:getLength() - C.followDeadzone) * 1.5)
    end
    -- A short probe prevents driving straight into a wall. Try one side, then
    -- the other; this is local avoidance, not pathfinding or ledge detection.
    if desired:getLength() > 1 then
        local dir = norm(desired)
        local start = pos + Vector(0, 0, 10)
        local boxMin, boxMax = Vector(-25, -25, -20), Vector(25, 25, 45)
        local wall = trace.hull(start, start + dir*C.obstacleRange, boxMin, boxMax, filter)
        if wall.Hit or wall.StartSolid then
            local side = Vector(-dir.y, dir.x, 0)
            local l = trace.hull(start, start + side*C.obstacleRange, boxMin, boxMax, filter)
            local r = trace.hull(start, start - side*C.obstacleRange, boxMin, boxMax, filter)
            if not l.Hit and not l.StartSolid then desired = side*C.maxSpeed*0.5
            elseif not r.Hit and not r.StartSolid then desired = -side*C.maxSpeed*0.5
            else desired = Vector(0, 0, 0) end
        end
    end
    local moving = grounded and desired:getLength() > 1
    local accelXY = limit((desired - horiz(vel)) * C.acceleration, C.maxHorizontalAccel)
    local accelZ = 0
    if grounded then
        -- Gravity stays enabled. The spring counteracts the server's gravity.
        accelZ = clamp(-physenv.getGravity().z + (C.standHeight - distance)*C.hoverGain - vel.z*C.hoverDamping, 0, C.maxVerticalAccel)
    end
    local accel = grounded and Vector(accelXY.x, accelXY.y, accelZ) or Vector(0, 0, 0)
    local mass = 0
    for _, ent in ipairs(rig.welded) do
        if valid(ent) and ent:getClass() ~= "worldspawn" and ent:isValidPhys() then
            mass = mass + ent:getMass()
        end
    end
    rig.force = accel * math.max(mass, b:getMass())

    local firing = (keyDown and timer.curtime() - keyTime < 0.35) or wire.ports.FireCommand ~= 0
    local aimStart = ply:getEyePos()
    local aimTrace = trace.line(aimStart, aimStart + eyeAng:getForward()*C.aimRange, filter)
    local aim = aimTrace.HitPos
    wire.ports.AimPos = aim
    local facing = moving and norm(desired) or ownerForward
    if firing then facing = norm(horiz(aim - pos)) end
    if facing:isZero() then facing = ownerForward end
    local wanted = Angle(0, facing:getAngle().y, 0)
    local err = b:worldToLocalAngles(wanted)
    local av, inertia = b:getAngleVelocity(), b:getInertia()
    -- Physics angle velocity and inertia are in the local physics frame.
    local alpha = Vector(
        clamp(math.angleDifference(err.r, 0)*C.angularGain - av.x*C.angularDamping, -C.maxAngularAccel, C.maxAngularAccel),
        clamp(math.angleDifference(err.p, 0)*C.angularGain - av.y*C.angularDamping, -C.maxAngularAccel, C.maxAngularAccel),
        clamp(math.angleDifference(err.y, 0)*C.angularGain - av.z*C.angularDamping, -C.maxAngularAccel, C.maxAngularAccel)
    )
    rig.torque = b:localToWorldVector(Vector(alpha.x*inertia.x, alpha.y*inertia.y, alpha.z*inertia.z) * (math.pi/180))

    local body = rig.body
    body:setPos(b:localToWorld(C.offset))
    body:setAngles(Angle(0, b:getAngles().y, 0))
    if moving then rig.phase = (rig.phase + dt/C.stepPeriod) % 1 else rig.phase = 0 end
    local walkDir = norm(desired)
    local lt = footTarget(body, 1, rig.phase, walkDir, moving, filter)
    local rt = footTarget(body, -1, (rig.phase + 0.5) % 1, walkDir, moving, filter)
    ik(rig.left, lt)
    ik(rig.right, rt)
    rig.left.toe:setAngles(Angle(0, body:getAngles().y, 0))
    rig.right.toe:setAngles(Angle(0, body:getAngles().y, 0))

    local function aimGun(h, offset, stow)
        if not valid(h) then return end
        h:setPos(b:localToWorld(offset + C.armOffset))
        local direction = aim - h:getPos()
        if firing and direction:getLength() > 1 then h:setAngles(direction:getAngle())
        else h:setAngles(b:localToWorldAngles(stow)) end
    end
    aimGun(rig.gunLeft, C.armLeft, Angle(35, 25, 25))
    aimGun(rig.gunRight, C.armRight, Angle(35, -25, -25))
    wire.ports.FireLeft = firing and safeFireFrom(rig.gunLeft, aim, muzzleFilter) and 1 or 0
    wire.ports.FireRight = firing and safeFireFrom(rig.gunRight, aim, muzzleFilter) and 1 or 0
    wire.ports.Active = 1
    wire.ports.Grounded = grounded and 1 or 0
    wire.ports.Moving = moving and 1 or 0
    setStatus(grounded and "Работает" or "Работает: поверхность под мехом не найдена")
    b:applyForceCenter(rig.force)
    b:applyTorque(rig.torque)
end

stopOutputs()
clearBoneOutputs()
setStatus("Подключите физический проп к входу Base")
-- Forces must be applied on every server physics tick, not every 50 ms.
hook.add("tick", "mech_update", function()
    local ok, err = pcall(update)
    if not ok then
        cleanup()
        failed = true
        pcall(stopOutputs)
        pcall(setStatus, "Ошибка обновления: " .. tostring(err))
    end
end)
hook.add("removed", "mech_cleanup", function() cleanup() pcall(stopOutputs) end)
