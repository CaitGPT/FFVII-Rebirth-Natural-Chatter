-- A stand-in for the game and UE4SS, enough to run main.lua. W: a table the tests change.
W = {clock = 100, hooks = {}, binds = {}, notify = {}, addr = 0}
os.clock = function() return W.clock end
local function object(class, fields)
    W.addr = W.addr + 16
    local o, a = fields or {}, W.addr
    o.IsValid = function() return not o.gone end
    o.GetAddress = function() return a end
    o.GetClass = function() return {GetAddress = function() return "class " .. class end, GetFName = function() return {ToString = function() return class end} end} end
    o.GetFName = function() return {ToString = function() return o.name or class end} end
    o.GetFullName = function() return class .. " " .. (o.path or o.name or class) end
    return o
end
local base = "/Game/Sound/Config/Attenuation/"
W.objects = {}
function W.asset(path, inner, falloff)
    local name = path:match("([^/]+)$")
    W.objects[base .. path .. "." .. name] = object("SoundAttenuation", {name = name, Attenuation = {
        AttenuationShapeExtents = {X = inner}, FalloffDistance = falloff, bSpatialize = true, DistanceAlgorithm = 0,
        dBAttenuationAtMax = -60, FalloffMode = 0, bAttenuate = true}})
end
W.asset("Resident/Voice_Talk_Mob_Attenuation", 500, 2000)
W.asset("Character/Voice_Mob_Look_Attenuation", 200, 800)
local function attenuation(path) return W.objects[base .. path .. "." .. path:match("([^/]+)$")].Attenuation end
function W.distances(path) local a = attenuation(path) return a.AttenuationShapeExtents.X, a.FalloffDistance end
function W.panned(path) return attenuation(path).bSpatialize end
W.objects["/Script/EndGame.Default__EndMenuAPI"] = object("EndMenuAPI", {
    AddMessageLog_AnyThread = function(_, ...)
        assert(select("#", ...) == 5, "wrong argument count")   -- icon, text, effect, colour, option
        W.notice = select(2, ...)
    end,
    IsPauseMenuClosed = function() W.title_calls = W.title and (W.title_calls or 0) + 1 return not W.menu_open end})
-- People around: SphereOverlapActors hands out everyone within its radius.
W.people = {}
W.objects["/Script/Engine.Character"] = object("Class")
W.objects["/Script/SQEXSEAD.SQEXSEADAudioComponent"] = object("Class", {})
W.objects["/Script/SQEXSEAD.SQEXSEADAudioComponent"].GetAddress = function() return "class SQEXSEADAudioComponent" end
W.objects["/Script/Engine.Default__KismetSystemLibrary"] = object("KismetSystemLibrary",
    {SphereOverlapActors = function(_, _, at, radius, types, class, ignore, found)
        assert(type(at.X) == "number" and types[1] == 2 and class and type(ignore) == "table", "wrong arguments")
        W.searches = (W.searches or 0) + 1
        if radius >= 3000 then W.wide = (W.wide or 0) + 1 end
        for _, a in ipairs(W.people) do
            if math.abs(a.x - at.X) <= radius then found[#found + 1] = {get = function() return a end} end
        end
    end})
function W.speaker(line, x, attenuation, on_the_sound)
    local person = object("MW2703_00_C", {x = x})
    local voice = object("SQEXSEADAudioComponent", {gain = 1, playing = true, Sound = object("SQEXSEADSound", {name = line,
        AttenuationSettings = on_the_sound and object("SoundAttenuation", {name = on_the_sound}) or object("None", {gone = true})}),
        AttenuationSettings = attenuation and object("SoundAttenuation", {name = attenuation}) or object("None", {gone = true})})
    voice.IsPlaying = function() return voice.playing end
    voice.K2_GetComponentLocation = function() return {X = person.x, Y = 0, Z = 0} end
    voice.AdjustVolume = function(_, seconds, level, ...)
        assert(level > 0, "0 ends the line") assert(seconds == 0, "a long frame overshoots") assert(select("#", ...) == 1, "three arguments")
        voice.gain = level
    end
    local clothes = object("EndSyncPoseSkeletalMeshComponent")
    person.Mesh = object("EndSkeletalMeshComponent", {AttachChildren = on_the_sound and {clothes, voice} or {clothes}})   -- grunts: on the mesh
    person.CapsuleComponent = object("EndCharacterRootComponent", {AttachChildren = on_the_sound and {person.Mesh} or {person.Mesh, voice}})
    person.voice = voice
    W.people[#W.people + 1] = person
    return person
end
-- Every file the mod opens is counted, by name.
W.opened = {}
local io_open = io.open
io.open = function(path, how)
    local name = path:match("([^/\\]+)$")
    W.opened[name] = (W.opened[name] or 0) + 1
    if W.locked == name and how == "rb" then return nil, path .. ": Permission denied", 13 end
    return io_open(path, how)
end
W.asset_searches = 0
StaticFindObject = function(path)
    if path:find("Attenuation", 1, true) then W.asset_searches = W.asset_searches + 1 end
    return W.objects[path]
end
FindAllOf = function() return {} end
NotifyOnNewObject = function(_, f) W.notify[#W.notify + 1] = f end
RegisterHook = function(name, pre, post)
    W.hooks[name] = W.hooks[name] or {}
    table.insert(W.hooks[name], {pre, post})
    return 1, 2
end
ExecuteInGameThread = function(f) f() end
LoopAsync = function(ms, f) W.loop = f end
Key = setmetatable({}, {__index = function(_, k) return k end})
ModifierKey = {CONTROL = 1, SHIFT = 2, ALT = 3}
RegisterKeyBind = function(k, _, f) W.binds[k] = f end
print = function() end
function W.load(title)
    W.title = title
    local anim = object("AnimInstance")
    setmetatable(anim, {__index = function(_, k) if k == "bPlayingCutScene" then return W.cutscene == true end end})
    W.pawn = object(title and "TitlePawn_C" or "PC0000_00_Cloud_Standard_C", {
        Mesh = {GetAnimInstance = function() return anim end},
        K2_GetActorLocation = function() return {X = 0, Y = 0, Z = 0} end,
        RootComponent = object("CapsuleComponent", {K2_GetComponentRotation = function() return {Yaw = 30} end})})
    W.view = object("CameraActor")
    local manager = object("PlayerCameraManager", {GetCameraRotation = function() return {Yaw = 120} end,
        GetCameraLocation = function() return {X = 300, Y = 0, Z = 0} end,
        ViewTarget = setmetatable({}, {__index = function() return W.view end})})
    W.controller = object("PlayerController", {PlayerCameraManager = manager,
        SetAudioListenerOverride = function(_, root, at, rot) W.listener = {root = root, yaw = rot.Yaw, roll = rot.Roll} end,
        ClearAudioListenerOverride = function() W.listener, W.cleared = nil, (W.cleared or 0) + 1 end,
        ClearAudioListenerAttenuationOverride = function() end})
    setmetatable(W.controller, {__index = function(_, k) if k == "Pawn" then return not W.no_pawn and W.pawn or nil end end})
    for _, h in ipairs(W.hooks["/Script/Engine.PlayerController:ClientRestart"]) do
        local arg = {get = function() return W.controller end}
        h[1](arg)
        if h[2] then h[2](arg) end
    end
end
function W.run(seconds, step)
    step = step or 0.2
    for _ = 1, math.floor(seconds / step + 0.5) do W.clock = W.clock + step W.loop() end
end
