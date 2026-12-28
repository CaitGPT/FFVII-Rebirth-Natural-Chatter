-- Natural Chatter: passers-by talk as the game has them, but at a natural level and distance (issue 764).
--
-- - The game measures a voice's distance from the camera. The mod puts that distance point on Cloud (the party leader),
--   so turning the camera no longer makes a passer-by louder.
-- - Passer-by voices get a shorter range (NaturalChatter.ini, which is also the page in reLink).
-- - The longer cooldown between lines is in the data pak, not here (docs/HOW-IT-WORKS.md).
--
-- Main-cast and cutscene voices are never touched: only sounds from the game's passer-by voice folders are.
--
-- Pacing: audio components are noted as the game creates them (no searches). A tick runs every tick_ms while a
-- passer-by voice plays and every 500 ms otherwise; each is one queued game-thread call.
local MOD_DIR = package.path:match("([^;]*[\\/]NaturalChatter[\\/])[Ss]cripts[\\/]%?%.lua")
    or (debug.getinfo(1, "S").source:match("^@(.*[\\/])[Ss]cripts[\\/]")) or ""
package.path = MOD_DIR .. "Scripts/?.lua;" .. package.path

local gate = require("game_thread_gate")
local logic = require("logic")

local function read_file(path)
    local file, _, code = io.open(path, "rb")
    if not file then return nil, code end
    local text = file:read("*a")
    file:close()
    return text
end
local function write_file(path, text)
    local file = io.open(path, "wb")
    if not file then return false end
    local ok = file:write(text)
    return file:close() and ok ~= nil
end

-- The settings are in End/Mods/NaturalChatter, beside reLink's page: reLink looks for pages there, and wants the file to
-- be there when the game starts. So it is in the download, and an update puts a new one down; the mod keeps a copy of the
-- player's here and fills the new one in from it (logic.first_ini).
local GAME = MOD_DIR:match("^(.*[\\/])[Bb]inaries[\\/]")
local INI, COPY = (GAME or "") .. "Mods/NaturalChatter/NaturalChatter.ini", MOD_DIR .. "settings-copy.ini"
local ini_text, copy_text = nil, read_file(COPY)
local function fill(text)
    return logic.first_ini(text, require("default_ini"), copy_text, not copy_text and read_file(MOD_DIR .. "settings.txt") or nil)
end
do
    local note = nil
    for _, path in ipairs({GAME and INI or MOD_DIR .. "NaturalChatter.ini", MOD_DIR .. "NaturalChatter.ini"}) do
        local text, code = read_file(path)
        local there = text and text:find("%S")
        INI = path
        if not text and code ~= 2 then   -- 2: no such file. One that can't be read stays as it is.
            note = "NaturalChatter.ini can't be read"
            break
        end
        local filled = fill(there and text or (require("default_ini"):gsub("\n", "\r\n")))
        if filled == text or write_file(path, filled) then
            if filled ~= text then note = "NaturalChatter.ini " .. (there and "filled in" or "written") end
            ini_text = filled
            break
        end
        ini_text, note = filled, "NaturalChatter.ini can't be written"
        if there then break end   -- write-protected. Otherwise there is no folder for it: beside the scripts then.
    end
    if note then print("[NaturalChatter] " .. note .. "\n") end
end

local settings = logic.parse_settings(ini_text or copy_text)
local log_file = nil
local function log(line)
    if not settings.log and not settings.probe and not settings.cost then return end
    log_file = log_file or io.open(MOD_DIR .. "natural-chatter-log.txt", "a")
    if log_file then
        log_file:write(os.date("!%Y-%m-%dT%H:%M:%SZ "), string.format("%.2f ", os.clock()), line, "\n")
        log_file:flush()
    end
end

print(string.format("[NaturalChatter] loaded from %s; enabled=%s hear_from=%s range_m=%s crowd_range_m=%s probe=%s\n",
    MOD_DIR, tostring(settings.enabled), settings.hear_from, tostring(settings.range_m), tostring(settings.crowd_range_m),
    tostring(settings.probe)))

local function safe(f, ...)
    local ok, value = pcall(f, ...)
    if ok then return value end
    return nil
end
local function valid(object)
    return object ~= nil and safe(function() return object:IsValid() end) == true
end
local function vec(v)
    if v == nil then return nil end
    local x, y, z = safe(function() return v.X end), safe(function() return v.Y end), safe(function() return v.Z end)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    return {x = x, y = y, z = z}
end
-- Names only of objects that are there: GetFName on an empty object (a sound with no owner hands one back from
-- GetOwner) reads address 0x18 inside UE4SS and closes the game; pcall cannot catch it (turn 1, two crashes).
local function full_name(object)
    if not valid(object) then return "?" end
    return safe(function() return object:GetFullName() end) or "?"
end
local function short_name(object)
    if not valid(object) then return "-" end
    return safe(function() return object:GetFName():ToString() end) or "?"
end

-- Runtime state. listener: "camera" (the game's), "player" (the whole listener on Cloud, facing the camera's way);
-- probe only: "distance_only" (the engine's distance-point override), "far_full" (1 km up). curve: "off", "on", "mute" (probe only). asset: "settings", "vanilla", "tight", "mute".
local state = {
    controller = nil, pawn = nil, pawn_seen = false,
    listener = logic.listener(settings), listener_applied = nil,
    curve = settings.own_curve and "on" or "off",
    asset = "settings", asset_applied = nil, asset_object = nil, asset_vanilla = nil, asset_next_try = 0,
    crowd = "settings", crowd_applied = nil, crowd_address = nil, crowd_vanilla = nil, crowd_next_try = 0,
    comps = {}, comp_count = 0, sound_kind = {},
    playing = 0, dirty = true,
}

local ASSET_PATH = "/Game/Sound/Config/Attenuation/Resident/Voice_Talk_Mob_Attenuation.Voice_Talk_Mob_Attenuation"
-- The crowd's reactions (VO_M*0000_00_*_Standard_voice_*: the "look" and "hit" grunts) carry this one on the sound itself.
local CROWD_PATH = "/Game/Sound/Config/Attenuation/Character/Voice_Mob_Look_Attenuation.Voice_Mob_Look_Attenuation"
local MAX_COMPS = 1024

-- Audio components as the game creates them: kept by address, looked at on the next tick (never during creation).
local function note_component(object)
    local address = safe(function() return object:GetAddress() end)
    if not address or state.comps[address] then return end
    if state.comp_count >= MAX_COMPS then
        -- logging only: say so once, or a full list looks like silence (compat run, 2026-12-10)
        if not state.comps_full_said then state.comps_full_said = true; log("voice log: " .. MAX_COMPS .. " components noted, no room for more") end
        return
    end
    state.comps[address] = {object = object}
    state.comp_count = state.comp_count + 1
end
-- Only when voices are followed one by one (own_curve, probe, log): the release default doesn't need it.
local follow_voices = settings.own_curve or settings.probe or settings.log
if follow_voices then
    pcall(NotifyOnNewObject, "/Script/Engine.AudioComponent", note_component)
    pcall(NotifyOnNewObject, "/Script/SQEXSEAD.SQEXSEADAudioComponent", note_component)
end

-- The controller from the game's own ClientRestart (title screen and every load).
gate.start(log)
pcall(RegisterHook, "/Script/Engine.PlayerController:ClientRestart", function() end, function(self)
    local controller = safe(function() return self:get() end)
    if valid(controller) then state.controller = controller end
    state.listener_applied = nil
    state.asset_applied = nil
    state.asset_next_try = 0
    state.pawn_seen, state.look, state.look_next = false, true, 0   -- Options at the title screen: look at the file again
    state.crowd_applied = nil
    state.crowd_next_try = 0
    state.dirty = true
    state.fast = nil   -- objects from before the load may be freed: full check first
    if settings.probe then state.scan_at = os.clock() + 8 end
end)

local function current_pawn()
    local controller = state.controller
    if not valid(controller) then return nil end
    local pawn = safe(function() return controller.Pawn end)
    if not valid(pawn) then return nil end
    -- Only a party character or what they ride: the title screen has a pawn too, and game calls there have crashed
    -- the game (cookbook).
    local class = safe(function() return pawn:GetClass():GetFName():ToString() end) or ""
    if class:match("^PC%d%d%d%d") or class:match("^VE%d%d%d%d") then return pawn end
    return nil
end

local function pawn_location(pawn)
    return vec(safe(function() return pawn:K2_GetActorLocation() end))
end
local function camera_location()
    local manager = safe(function() return state.controller.PlayerCameraManager end)
    if not valid(manager) then return nil end
    return vec(safe(function() return manager:GetCameraLocation() end))
end

-- The listener. The game's voices (SEAD) take their distance and panning from the whole listener; the engine's
-- distance-only override does nothing for them (turn 1: moved 1 km up, lines played on). So "player" puts the whole
-- listener on Cloud and turns it with the camera, refreshed every tick (200 ms), so sounds still pan with the screen.
-- Only while the camera views Cloud and he is not in a cutscene; otherwise the game's own listener (the camera).
local function clear_listener(why)
    if not state.listener_on then return end
    safe(function() state.controller:ClearAudioListenerOverride() end)
    state.listener_on, state.listener_yaw, state.fast = nil, nil, nil
    log("listener back on the camera (" .. why .. ")")
end

-- What the camera views. In the field it is a plain "CameraActor" (the game's follow camera; exporter cutscene.state,
-- turn 2), or Cloud himself; a scene's camera is another class. Returns the camera manager, or nil and the class seen.
local function camera_views(pawn)
    local manager = safe(function() return state.controller.PlayerCameraManager end)
    if not valid(manager) then return nil, "no camera manager" end
    -- PlayerCameraManager.ViewTarget.Target: there is no GetViewTarget UFunction (exporter cutscene.lua)
    local target = safe(function() return manager.ViewTarget.Target end)
    if not valid(target) then return nil, "no view target" end
    if safe(function() return target:GetAddress() end) == safe(function() return pawn:GetAddress() end) then return manager end
    local class = safe(function() return target:GetClass():GetFName():ToString() end) or "?"
    if class == "CameraActor" then return manager end
    return nil, class
end

local function in_cutscene(pawn)
    local anim = safe(function() return pawn.Mesh:GetAnimInstance() end)
    return valid(anim) and safe(function() return anim.bPlayingCutScene end) == true
end

local steer, apply_other_listener
local function apply_listener(pawn)
    local controller = state.controller
    if state.listener == "player" then
        local manager, seen = camera_views(pawn)
        if not manager then
            if state.listener_why ~= seen then log("listener stays on the camera: view target " .. tostring(seen)) end
            state.listener_why = seen
            return clear_listener("view target " .. tostring(seen))
        end
        state.listener_why = nil
        if in_cutscene(pawn) then return clear_listener("cutscene") end
        local root = safe(function() return pawn.RootComponent end)
        if settings.listener_test_camera then root = safe(function() return manager.RootComponent end) end
        if not valid(root) then return clear_listener("no root") end
        state.fast = {manager = manager, root = root, pawn = pawn, root_address = safe(function() return root:GetAddress() end)}
        return steer(state.fast)
    end
    state.fast = nil
    apply_other_listener(pawn)
end

-- Turn the listener on Cloud to the camera's yaw. Called every tick (200 ms) with the objects the last full check
-- (every second) found, so a tick costs two rotation reads and, only when the camera turned, one call. Turn 4: 10 ticks
-- a second with a full check each cost 4.5 ms/s of game thread, over the 2 ms/s budget.
steer = function(f)
    local controller, manager, root, root_address = state.controller, f.manager, f.root, f.root_address
    do
        local facing = state.facing or settings.listener_facing
        local yaw, roll = 0.0, 0.0
        if facing == "centre" then
            -- the listener's right-hand side points up: every sound around Cloud is straight ahead of it, so none pans
            roll = 90.0
        elseif facing ~= "cloud" then
            local cam = safe(function() return manager:GetCameraRotation() end)
            local own = safe(function() return root:K2_GetComponentRotation() end)
            local cam_yaw, own_yaw = cam and safe(function() return cam.Yaw end), own and safe(function() return own.Yaw end)
            if type(cam_yaw) ~= "number" or type(own_yaw) ~= "number" then return end
            yaw = (cam_yaw - own_yaw + 540) % 360 - 180
        end
        local z = state.listener_z or 0.0
        if state.listener_on == root_address and state.listener_yaw and state.listener_on_z == z and state.listener_roll == roll
            and math.abs((yaw - state.listener_yaw + 540) % 360 - 180) < settings.turn_step_deg then
            return
        end
        -- Rotation is added to the component's own (UE: GetAudioListenerPosition), so this faces the camera's way.
        local ok = pcall(function()
            controller:SetAudioListenerOverride(root, {X = 0.0, Y = 0.0, Z = z}, {Pitch = 0.0, Yaw = yaw, Roll = roll})
        end)
        state.listener_on_z, state.listener_roll = z, roll
        if state.listener_on ~= root_address then log("listener on Cloud" .. (ok and "" or " (call failed)")) end
        state.listener_on, state.listener_yaw = root_address, yaw
        state.listener_turns = (state.listener_turns or 0) + 1
        local t = os.clock()
        if settings.probe and t - (state.listener_report or 0) >= 10 then
            log(string.format("listener on Cloud: %d turns in the last %.0f s, facing %.0f from Cloud's yaw",
                state.listener_turns, t - (state.listener_report or t), yaw))
            state.listener_turns, state.listener_report = 0, t
        end
    end
end

apply_other_listener = function(pawn)
    local controller = state.controller
    -- camera, or a probe mode applied once
    local key = state.listener .. ":" .. tostring(safe(function() return pawn:GetAddress() end))
    if state.listener_applied == key then return end
    local root = safe(function() return pawn.RootComponent end)
    safe(function() controller:ClearAudioListenerOverride() end)
    safe(function() controller:ClearAudioListenerAttenuationOverride() end)
    state.listener_on, state.listener_yaw = nil, nil
    local ok = true
    if state.listener == "distance_only" and valid(root) then
        ok = pcall(function() controller:SetAudioListenerAttenuationOverride(root, {X = 0.0, Y = 0.0, Z = 0.0}) end)
    elseif state.listener == "far_full" and valid(root) then
        -- probe only: the whole listener 1 km above Cloud; every sound that follows it goes silent
        ok = pcall(function()
            controller:SetAudioListenerOverride(root, {X = 0.0, Y = 0.0, Z = 100000.0}, {Pitch = 0.0, Yaw = 0.0, Roll = 0.0})
        end)
    end
    state.listener_applied = key
    log("listener " .. state.listener .. (ok and "" or " (call failed)"))
end

-- {inner cm, falloff cm, distance algorithm (0 linear, 4 natural sound), dB at the falloff's end (natural sound only)}
local ASSET_PRESETS = {vanilla = true, tight = {150, 1000}, mute = {1, 1},
    x2 = {150, 600, 0}, x3 = {100, 400, 0}, x2n = {150, 600, 4, -60.0}, x3n = {100, 400, 4, -60.0}}
local function mode(asset) return settings.enabled and asset or "vanilla" end

-- Whether passers-by and the crowd should have no left and right: with listener_facing = centre. Turning the listener on
-- its side (steer) centres someone in front of Cloud but not someone beside him, so the assets lose their panning too.
local function flat()
    return settings.enabled and state.listener == "player" and (state.facing or settings.listener_facing) == "centre"
end

local function apply_asset(t)
    if state.asset_applied == state.asset then return end
    if not valid(state.asset_object) then
        if t < state.asset_next_try then return end
        state.asset_next_try = t + 10
        -- whole-game-search ok: one StaticFindObject by path, at most once per 10 s until found, then cached.
        state.asset_object = safe(StaticFindObject, ASSET_PATH)
        if not valid(state.asset_object) then
            state.asset_object = nil
            log("mob attenuation asset not loaded yet")
            return
        end
    end
    local att = safe(function() return state.asset_object.Attenuation end)
    if not att then return end
    if not state.asset_vanilla then
        state.asset_vanilla = {
            inner = safe(function() return att.AttenuationShapeExtents.X end),
            falloff = safe(function() return att.FalloffDistance end),
            shape = safe(function() return att.AttenuationShape end),
            algorithm = safe(function() return att.DistanceAlgorithm end),
            dbmax = safe(function() return att.dBAttenuationAtMax end),
            falloff_mode = safe(function() return att.FalloffMode end),
            sead = safe(function() return att.bEnableSQEXSEADVolumeAttenuate end),
            attenuate = safe(function() return att.bAttenuate end),
            panned = safe(function() return att.bSpatialize end),
        }
        local v = state.asset_vanilla
        log(string.format("mob attenuation asset: inner %s falloff %s shape %s algorithm %s sead %s attenuate %s",
            tostring(v.inner), tostring(v.falloff), tostring(v.shape), tostring(v.algorithm), tostring(v.sead),
            tostring(v.attenuate)))
    end
    local v = state.asset_vanilla
    local inner, falloff, algorithm, dbmax, falloff_mode = v.inner, v.falloff, v.algorithm, v.dbmax, v.falloff_mode
    local asset, panned = mode(state.asset), v.panned
    if panned ~= nil and flat() then panned = false end
    if asset == "settings" then
        local want_inner, want_falloff = logic.asset_range(settings)
        if want_inner >= 0 then inner = want_inner end
        if want_falloff >= 0 then falloff = want_falloff end
    elseif type(ASSET_PRESETS[asset]) == "table" then
        local pr = ASSET_PRESETS[asset]
        inner, falloff = pr[1], pr[2]
        if pr[3] then algorithm = pr[3] end
        if pr[4] then dbmax, falloff_mode = pr[4], 1 end -- natural sound: silent beyond the falloff's end
    end
    local ok = pcall(function()
        att.AttenuationShapeExtents.X = inner
        att.FalloffDistance = falloff
        if algorithm ~= nil then att.DistanceAlgorithm = algorithm end
        if dbmax ~= nil then att.dBAttenuationAtMax = dbmax end
        if falloff_mode ~= nil then att.FalloffMode = falloff_mode end
        if panned ~= nil then att.bSpatialize = panned end
    end)
    state.asset_applied, state.mob_reach = state.asset, {inner = inner, falloff = falloff}
    log(string.format("mob attenuation asset set: %s inner %s falloff %s algorithm %s dB %s left/right %s%s", asset, tostring(inner),
        tostring(falloff), tostring(safe(function() return att.DistanceAlgorithm end)),
        tostring(safe(function() return att.dBAttenuationAtMax end)), tostring(safe(function() return att.bSpatialize end)),
        ok and "" or " (write failed)"))
end

-- The crowd reaction asset: state.crowd is "settings" (crowd_range_m), "vanilla" or "mute" (probe key). It isn't a resident
-- asset, so it may be freed and loaded again: the object is never kept between checks (no IsValid on a freed object,
-- issue 220). Every 5 s it is looked up by path again and written when it is a new copy or the mode changed.
local function apply_crowd(t)
    if t < state.crowd_next_try then return end
    state.crowd_next_try = t + 5
    -- whole-game-search ok: one StaticFindObject by path (a hash lookup), at most once per 5 s.
    local object = safe(StaticFindObject, CROWD_PATH)
    local address = object and safe(function() return object:GetAddress() end)
    if not address or address == 0 then
        if state.crowd_address ~= false then log("crowd attenuation asset not loaded") end
        state.crowd_address = false
        return
    end
    if address == state.crowd_address and state.crowd_applied == state.crowd then return end
    local att = safe(function() return object.Attenuation end)
    if not att then return end
    if not state.crowd_vanilla then
        state.crowd_vanilla = {
            inner = safe(function() return att.AttenuationShapeExtents.X end),
            falloff = safe(function() return att.FalloffDistance end),
            panned = safe(function() return att.bSpatialize end),
        }
        log(string.format("crowd attenuation asset: inner %s falloff %s algorithm %s sead %s attenuate %s",
            tostring(state.crowd_vanilla.inner), tostring(state.crowd_vanilla.falloff),
            tostring(safe(function() return att.DistanceAlgorithm end)),
            tostring(safe(function() return att.bEnableSQEXSEADVolumeAttenuate end)),
            tostring(safe(function() return att.bAttenuate end))))
    end
    local inner, falloff = state.crowd_vanilla.inner, state.crowd_vanilla.falloff
    local want_inner, want_falloff = -1, -1
    local crowd, panned = mode(state.crowd), state.crowd_vanilla.panned
    if panned ~= nil and flat() then panned = false end
    if crowd == "settings" then want_inner, want_falloff = logic.crowd_range(settings)
    elseif crowd == "mute" then want_inner, want_falloff = 1, 1 end
    if want_inner >= 0 then inner, falloff = want_inner, want_falloff end
    local ok = pcall(function()
        att.AttenuationShapeExtents.X = inner
        att.FalloffDistance = falloff
        if panned ~= nil then att.bSpatialize = panned end
    end)
    state.crowd_address, state.crowd_applied, state.crowd_reach = address, state.crowd, {inner = inner, falloff = falloff}
    log(string.format("crowd attenuation asset set: %s inner %s falloff %s left/right %s%s", crowd, tostring(inner),
        tostring(falloff), tostring(safe(function() return att.bSpatialize end)), ok and "" or " (write failed)"))
end

local function apply_assets_again(t)
    state.asset_applied, state.asset_next_try = nil, 0
    state.crowd_applied, state.crowd_next_try = nil, 0
    apply_asset(t)
    apply_crowd(t)
end

-- With listener_facing = centre: a sound without left and right gets no fade from the game, and no end to its range either
-- (1.2.0: full volume at 40 m with a range of 10 m). So the mod fades passers-by and the crowd itself. Their lines play on
-- a component on the speaker's body, so the people around are looked at, and the line's volume follows the distance.
-- A conversation goes on after the character has walked away [game: its next lines at 14 and 27 m], and those lines would be
-- at full volume too, so the places where lines were spoken in the last 20 seconds are looked at wherever the character is.
-- Each line starts at full volume until it is found, and a grunt lasts a third of a second. So everyone within
-- the longest range is looked at every tenth of a second, and once a second everyone up to 30 m.
-- A line that was already playing when centre was chosen has the game's fade and is left alone (state.others). Nothing found
-- here is kept: a finished line's component is freed.
local AROUND = 3000
local places = {}
local function remember_place(at, t)
    for i = #places, 1, -1 do
        if t > places[i].till or logic.distance(at, places[i]) < 200 then table.remove(places, i) end
    end
    if #places >= 8 then table.remove(places, 1) end
    places[#places + 1] = {x = at.x, y = at.y, z = at.z, till = t + 20}
end
local defaults = {}
local function default_object(path)   -- class objects, which stay for as long as the game runs
    if not valid(defaults[path]) then defaults[path] = safe(StaticFindObject, path) end
    return valid(defaults[path]) and defaults[path] or nil
end
local function reach_of(voice, sound)
    local own = safe(function() return voice.AttenuationSettings end)
    if not valid(own) then own = safe(function() return sound.AttenuationSettings end) end   -- the crowd's is on the sound
    local name = short_name(own)
    if name == "Voice_Talk_Mob_Attenuation" then return state.mob_reach end
    if name == "Voice_Mob_Look_Attenuation" then return state.crowd_reach end
end
local function address_of_voices()
    local class = default_object("/Script/SQEXSEAD.SQEXSEADAudioComponent")
    return class and safe(function() return class:GetAddress() end)
end
-- Adds a person's voices to found: a passer-by's line hangs on the body, the crowd's grunts on the mesh, behind its clothes and
-- hair [game, 2026-12-28]. Sounds are attached last: from the end, up to the second thing that isn't one. There are dozens of
-- people and each step costs a few microseconds, hence one pcall for all of a person and classes compared by address.
local function add_voices(entry, class, found)
    pcall(function()
        local person = entry:get()
        local function look(children, first)
            local others = 0
            for i = #children, first, -1 do
                local child = children[i]
                if child:IsValid() and child:GetClass():GetAddress() == class then
                    found[#found + 1] = child
                else
                    others = others + 1
                    if others == 2 then return end
                end
            end
        end
        look(person.CapsuleComponent.AttachChildren, 2)   -- 1: the mesh
        local mesh = person.Mesh
        if mesh:IsValid() then look(mesh.AttachChildren, 1) end
    end)
end
-- What a voice says, or nil for anything else: most sounds on people are their clothes and steps (AS_, FS_, SE_).
local function line_of(voice)
    local sound = safe(function() return voice.Sound end)
    local name = valid(sound) and short_name(sound)
    if name and not name:find("^[AFS][SE]_") then return sound, name end
end
local function fade_lines(t, pawn)
    if t < (state.lines_next or 0) then return end
    local centre = flat()
    if not centre and not state.faded then
        state.others = nil
        return
    end
    state.lines_next = t + 0.09
    local crowd = state.crowd_reach and state.crowd_reach.inner + state.crowd_reach.falloff or 0
    local longest = math.max(crowd, state.mob_reach and state.mob_reach.inner + state.mob_reach.falloff or 0)
    local first, radius = centre and not state.others, AROUND
    local wide = not centre or first or t >= (state.wide_next or 0)
    if wide then state.wide_next = t + 1 else radius = math.min(AROUND, longest + 200) end
    local kismet = default_object("/Script/Engine.Default__KismetSystemLibrary")
    local character = default_object("/Script/Engine.Character")
    local here = pawn_location(pawn)
    if not kismet or not character or not here then return end
    local people = {}
    local ok, err = pcall(function()
        kismet:SphereOverlapActors(pawn, {X = here.x, Y = here.y, Z = here.z}, radius, {2}, character, {}, people)   -- 2: pawns
        for _, place in ipairs(places) do
            if t <= place.till and logic.distance(here, place) > radius - 300 then
                local more = {}
                kismet:SphereOverlapActors(pawn, {X = place.x, Y = place.y, Z = place.z}, 500, {2}, character, {}, more)
                for _, entry in ipairs(more) do people[#people + 1] = entry end
            end
        end
    end)
    if not ok then
        state.lines_next = math.huge
        return log("people around not readable: " .. tostring(err))
    end
    -- Between the wide looks not everyone is seen: what is known about the others stays.
    local faded = centre and not wide and state.faded or nil
    local others = centre and (not wide and state.others or {}) or nil
    local voices, class = {}, address_of_voices()
    for _, entry in ipairs(class and people or {}) do add_voices(entry, class, voices) end
    for _, voice in ipairs(voices) do
        local sound, name = line_of(voice)
        local reach = sound and reach_of(voice, sound)
        if reach and safe(function() return voice:IsPlaying() end) == true then
            local id = name .. "@" .. tostring(safe(function() return voice:GetAddress() end))
            local before = state.faded and state.faded[id]
            if centre and (first or state.others[id]) then
                others[id] = true
            elseif centre or before then
                local at = vec(safe(function() return voice:K2_GetComponentLocation() end))
                local distance = logic.distance(here, at)
                if at and reach ~= state.crowd_reach then remember_place(at, t) end
                local gain = distance < math.huge and logic.fade(distance, reach.inner, reach.falloff) or 1
                if math.abs(gain - (before or 1)) > 0.01 then
                    -- At once: over a time shorter than one long frame the level overshoots below 0, which ends the line.
                    safe(function() voice:AdjustVolume(0.0, gain, 0) end)
                    log(string.format("fade %s at %.0f cm: %.2f", name, distance, gain))
                else
                    gain = before or 1
                end
                faded = faded or {}
                faded[id] = gain
            end
        end
    end
    state.faded, state.others = faded, others
end

local menu_api = nil
local function menu()
    -- One StaticFindObject of a class default object, kept for the session.
    if not valid(menu_api) then menu_api = safe(StaticFindObject, "/Script/EndGame.Default__EndMenuAPI") end
    return valid(menu_api) and menu_api or nil
end

-- Take over what has changed in NaturalChatter.ini: by the player on reLink's page, or by hand.
local function read_settings(t)
    local text = read_file(INI)
    if not text or not text:find("%S") or text == ini_text then return end
    local fresh, changed = logic.parse_settings(text), nil
    if fresh.fresh then   -- a new file that couldn't be read or written at the start
        text = fill(text)
        write_file(INI, text)
        fresh = logic.parse_settings(text)
    end
    ini_text = text
    for _, k in ipairs(logic.LIVE) do
        if settings[k] ~= fresh[k] then
            changed = (changed and changed .. ", " or "") .. k .. " " .. tostring(fresh[k])
            settings[k] = fresh[k]
        end
    end
    if not changed then return end
    log("settings changed: " .. changed)
    local listener = logic.listener(settings)
    if state.listener ~= listener then
        clear_listener("settings")
        state.listener = listener
    end
    state.next_full = 0
    apply_assets_again(t)
end

-- Opening a file can take tens of milliseconds, so never while the player is just playing: once a second with the game's
-- menu open (reLink's page is in it), once when it closes, and after a load (Options at the title screen).
local function look_at_settings(t)
    if t < (state.look_next or 0) then return end
    state.look_next = t + 0.9
    local open = false
    if state.pawn_seen then   -- no game calls at the title screen
        local api = menu()
        open = api ~= nil and safe(function() return api:IsPauseMenuClosed() end) == false
    end
    if open or state.look then
        read_settings(t)
        if ini_text and copy_text ~= ini_text and write_file(COPY, ini_text) then copy_text = ini_text end
    end
    state.look = open
end

local function sound_kind(sound)
    local address = safe(function() return sound:GetAddress() end)
    if not address then return "other", "?" end
    local known = state.sound_kind[address]
    if known then return known.kind, known.name end
    local path = full_name(sound)
    local entry = {kind = logic.classify(path), name = path:match("([^/%.]+)$") or path}
    state.sound_kind[address] = entry
    return entry.kind, entry.name
end

local function comp_location(object)
    return vec(safe(function() return object:K2_GetComponentLocation() end))
end

-- One pass over the noted components: drop the dead, follow voices, set passer-by levels. Every component is looked
-- at twice a second at most; between those passes only the ones playing a voice are.
local last_full = -1
local function update_voices(t, pawn)
    local here = pawn_location(pawn)
    local camera = nil
    local playing = 0
    local full = t - last_full >= 0.5
    if full then last_full = t end
    for address, entry in pairs(state.comps) do
        local object = entry.object
        if not entry.on and (not full or (entry.next_look or 0) > t) then
            -- skipped: a component last seen holding no voice is looked at again after 3 s
        elseif not valid(object) then
            if entry.on then
                log(string.format("voice gone %s %s %.1f s", entry.kind or "?", entry.name or "?", t - (entry.started or t)))
            end
            state.comps[address] = nil
            state.comp_count = state.comp_count - 1
        else
            local sound = safe(function() return object.Sound end)
            local kind, name = "other", nil
            if valid(sound) then kind, name = sound_kind(sound) end
            if kind == "other" then
                if entry.on then entry.on = nil end
                entry.next_look = t + 3
            else
                local on = safe(function() return object:IsPlaying() end) == true
                if on and (not entry.on or entry.name ~= name) then
                    entry.on, entry.name, entry.kind, entry.started, entry.last_gain = true, name, kind, t, nil
                    if settings.probe and kind == "mob" and name and name:find("CARDG_QST", 1, true) then
                        local snd = safe(function() return object.Sound end)
                        local full = snd and safe(function() return snd:GetFullName() end) or ""
                        -- the demo's own replays show up here too, some without a sound: keep the last line that has one
                        if valid(snd) then state.demo = {object = object, name = name, sound = snd, path = full:match("^%S+%s+(.+)$"),
                            att = safe(function() return object.AttenuationSettings end), where = comp_location(object)} end
                    end
                    if settings.probe or settings.log then
                        local where = comp_location(object)
                        camera = camera or camera_location()
                        log(string.format("voice start %s %s pawn %.0f cm camera %.0f cm at %s listener %s curve %s asset %s att %s",
                            kind, name, logic.distance(where, here), logic.distance(where, camera),
                            where and string.format("%.0f,%.0f,%.0f", where.x, where.y, where.z) or "?",
                            state.listener, state.curve, state.asset,
                            short_name(safe(function() return object.AttenuationSettings end))
                            .. "/" .. short_name(safe(function() return object.Sound.AttenuationSettings end))))
                    end
                elseif not on and entry.on then
                    log(string.format("voice end %s %s %.1f s", entry.kind or "?", entry.name or "?", t - (entry.started or t)))
                    entry.on = nil
                end
                if on then
                    playing = playing + 1
                    if kind == "mob" then
                        local gain = 1.0
                        if state.curve == "on" and settings.enabled then
                            gain = logic.gain(logic.distance(comp_location(object), here), settings)
                        elseif state.curve == "mute" then
                            gain = 0.0
                        end
                        if entry.last_gain == nil or math.abs(gain - entry.last_gain) > 0.01 then
                            pcall(function() object:SetVolumeMultiplier(gain) end)
                            entry.last_gain = gain
                        end
                    end
                end
            end
        end
    end
    state.playing = playing
end

local scan_components, talklog_probe
-- A tick every tick_ms is often enough for the listener. With centre a new line has to be found quickly (see fade_lines), so
-- the loop runs faster than that and due() lets the rest go by without a call to the game.
local function rested(t)
    local rest = (state.playing > 0 or state.listener == "player") and settings.tick_ms
        or math.max(1, math.floor(500 / settings.tick_ms)) * settings.tick_ms
    return t >= (state.ticked or 0) + rest / 1000 - 0.02
end
local function due()
    local t = os.clock()
    return rested(t) or state.fast ~= nil and flat() and t >= (state.lines_next or 0)
end
local function tick()
    local t = os.clock()
    local f = state.fast
    if not rested(t) then   -- in between: only with centre
        if f and valid(f.root) and valid(f.manager) then fade_lines(t, f.pawn) end
        return
    end
    state.ticked = t
    if f and t < (state.next_full or 0) then
        -- between full checks: only turn the listener with the camera (game-thread cost, turn 4)
        if valid(f.root) and valid(f.manager) then
            steer(f)
            fade_lines(t, f.pawn)
            if follow_voices then update_voices(t, f.pawn) end
            return
        end
        state.fast = nil
    end
    state.next_full = t + 1.0
    look_at_settings(t)
    local pawn = current_pawn()
    if not pawn then return clear_listener("no party pawn") end
    if state.scan_at and t >= state.scan_at and scan_components then
        -- probe only: the new-object notice missed components on some loads (turn 1: 128 of 438)
        state.scan_at = nil
        scan_components()
        if talklog_probe then talklog_probe() end
    end
    state.pawn_seen = true
    if not settings.enabled and not state.touched then return end   -- off from the start: nothing to put back
    state.touched = true
    apply_listener(pawn)
    apply_asset(t)
    apply_crowd(t)
    if not state.fast then fade_lines(t, pawn) end   -- otherwise the ticks in between do it
    if follow_voices then update_voices(t, pawn) end
end

-- Probe keys (settings probe = 1): Ctrl+Shift+F5..F11, each logged with the time so a meter reading can be matched.
if settings.probe then
    local function key(name, fn)
        pcall(RegisterKeyBind, Key[name], {ModifierKey.CONTROL, ModifierKey.SHIFT}, function()
            gate.run(function() local ok, err = pcall(fn) if not ok then log("key " .. name .. " error " .. tostring(err)) end end)
        end)
    end
    local function cycle(list, value)
        for i, v in ipairs(list) do if v == value then return list[i % #list + 1] end end
        return list[1]
    end
    key("F5", function()
        local pawn = current_pawn()
        local here, camera = pawn and pawn_location(pawn), camera_location()
        log(string.format("status listener %s curve %s asset %s comps %d playing %d", state.listener, state.curve,
            state.asset, state.comp_count, state.playing))
        for _, entry in pairs(state.comps) do
            if entry.on and valid(entry.object) then
                local o = entry.object
                local where = comp_location(o)
                log(string.format("  %s %s %s pawn %.0f camera %.0f vol %s override %s att %s owner %s", entry.kind,
                    entry.name, short_name(safe(function() return o:GetClass() end)), logic.distance(where, here),
                    logic.distance(where, camera), tostring(safe(function() return o.VolumeMultiplier end)),
                    tostring(safe(function() return o.bOverrideAttenuation end)),
                    short_name(safe(function() return o.AttenuationSettings end)),
                    short_name(safe(function() return o:GetOwner() end))))
            end
        end
    end)
    key("F9", function()
        local c = state.controller
        local r = safe(function() return c:GetControlRotation() end)
        if not r then log("camera turn: no control rotation") return end
        local pitch, yaw = safe(function() return r.Pitch end) or 0, safe(function() return r.Yaw end) or 0
        local ok = pcall(function() c:SetControlRotation({Pitch = pitch, Yaw = yaw + 180.0, Roll = 0.0}) end)
        log(string.format("camera turn from yaw %.1f%s", yaw, ok and "" or " (failed)"))
    end)
    key("F10", function()
        local pawn = current_pawn()
        local here, camera = pawn and pawn_location(pawn), camera_location()
        log(string.format("mark pawn %s camera %s", here and string.format("%.0f,%.0f,%.0f", here.x, here.y, here.z) or "?",
            camera and string.format("%.0f,%.0f,%.0f", camera.x, camera.y, camera.z) or "?"))
    end)
    scan_components = function()
        -- whole-game-search ok: probe builds only, on a key press or once 8 s after a load; never in a release.
        local found = safe(FindAllOf, "AudioComponent") or {}
        local before = state.comp_count
        for _, o in ipairs(found) do note_component(o) end
        log(string.format("scan: %d audio components, %d new", #found, state.comp_count - before))
    end
    -- (F11 was a manual component scan; the scan still runs by itself 8 s after each load)

    -- Chat log probe (turn 8): which calls add a passer-by line to the chat log, and can a line be hidden?
    local talklog_hooked = false
    local function arg_text(x)
        local v = safe(function() return x:get() end)
        if type(v) ~= "userdata" then return tostring(v) end
        return safe(function() return v:ToString() end) or (valid(v) and full_name(v)) or tostring(v)
    end
    talklog_probe = function()
        -- whole-game-search ok: probe builds only, once 8 s after a load
        local w = safe(FindFirstOf, "TalkLogs_C")
        local cls = valid(w) and safe(function() return w:GetClass():GetFullName() end) or nil
        log("talklog widget " .. (valid(w) and full_name(w) or "none") .. " class " .. tostring(cls))
        if talklog_hooked then return end
        talklog_hooked = true
        local hooks = {"/Script/EndGame.EndMenuAPI:AddTalkLogByTextId", "/Script/EndGame.EndMessageLogs:AddMessage",
            "/Script/EndGame.EndMenuAPI:ShowTalkLogs", "/Script/EndGame.EndMenuAPI:HideTalkLogs"}
        local path = cls and cls:match("%s(%S+)$")
        if path then table.insert(hooks, path .. ":On_Log_Messages_SetupContent_0") end
        for _, h in ipairs(hooks) do
            local short = h:match("([^:%.]+)$")
            local ok, err = pcall(RegisterHook, h, function(self, a, b, c)
                log(string.format("talklog call %s %s | %s | %s", short, arg_text(a), arg_text(b), arg_text(c)))
            end)
            log("talklog hook " .. h .. (ok and " registered" or (" failed " .. tostring(err))))
        end
    end
    -- F8: list the chat log's cells (text, visibility, opacity); F6: collapse every cell, or put them back
    local function cells()
        -- whole-game-search ok: probe key only
        return safe(FindAllOf, "TalkLogs_Cell_C") or {}
    end
    key("F8", function()
        local list = cells()
        log(string.format("talklog cells %d", #list))
        for _, c in ipairs(list) do
            local text = safe(function() return c.Message.Text:ToString() end) or safe(function() return c.Message:GetString() end)
            log(string.format("  cell %s vis %s opacity %s text %s", short_name(c), tostring(safe(function() return c:GetVisibility() end)),
                tostring(safe(function() return c:GetRenderOpacity() end)), tostring(text)))
        end
    end)
    state.hidden_cells = {}
    key("F6", function()
        local list, n = cells(), 0
        if next(state.hidden_cells) == nil then
            for _, c in ipairs(list) do
                local a = safe(function() return c:GetAddress() end)
                local v = safe(function() return c:GetVisibility() end)
                if a and v then state.hidden_cells[a] = v; pcall(function() c:SetVisibility(1) end); n = n + 1 end
            end
            log("talklog collapsed " .. n .. " cells")
        else
            for _, c in ipairs(list) do
                local a = safe(function() return c:GetAddress() end)
                if a and state.hidden_cells[a] then pcall(function() c:SetVisibility(state.hidden_cells[a]) end); n = n + 1 end
            end
            state.hidden_cells = {}
            log("talklog restored " .. n .. " cells")
        end
    end)

    -- Demo modes (probe only): Ctrl+Shift+F1 the game's range, camera listener; with the listener on Cloud, F2 twice as
    -- steep as the first release candidate (full to 1.5 m, silent at 7.5 m), F11 three times (1 m, 5 m), F4 and F7 the same
    -- two on the natural-sound curve. Not F3: Shift+F3 opens the Epic Games overlay, which then takes the game's input.
    local function set_mode(name, asset, listener, z)
        state.asset, state.asset_applied = asset, nil
        apply_asset(os.clock())
        state.listener_z = z
        if state.listener ~= listener then
            clear_listener("probe mode")
            state.listener, state.listener_applied = listener, nil
        end
        local pawn = current_pawn()
        if pawn then apply_listener(pawn) end
        log(string.format("mode %s: asset %s listener %s z %.0f", name, asset, listener, z))
    end
    -- Ctrl+Shift+L: the listener on Cloud faces the camera's way, Cloud's way, then the centre (no panning), in turn
    key("L", function()
        local order = {camera = "cloud", cloud = "centre", centre = "camera"}
        state.facing = order[state.facing or settings.listener_facing] or "camera"
        state.listener_yaw = nil
        if state.fast then steer(state.fast) end
        apply_assets_again(os.clock())
        log("facing " .. state.facing)
    end)
    key("F1", function() set_mode("game-range", "vanilla", "camera", 0.0) end)
    -- Ctrl+Shift+K: the crowd reactions' range, settings -> the game's -> silent -> settings.
    key("K", function()
        state.crowd = ({settings = "vanilla", vanilla = "mute", mute = "settings"})[state.crowd] or "settings"
        state.crowd_applied, state.crowd_next_try = nil, 0
        apply_crowd(os.clock())
        log("crowd mode " .. state.crowd)
    end)
    key("F2", function() set_mode("x2", "x2", "player", 0.0) end)
    key("F11", function() set_mode("x3", "x3", "player", 0.0) end)
    key("F4", function() set_mode("x2-natural", "x2n", "player", 0.0) end)
    key("F7", function() set_mode("x3-natural", "x3n", "player", 0.0) end)
    -- Ctrl+Shift+F12: play the remembered Queen's Blood caller's line again from where he stands
    key("F12", function()
        local d = state.demo
        if not d then log("demo: no line remembered yet") return end
        local pawn = current_pawn()
        local here, camera = pawn and pawn_location(pawn), camera_location()
        -- The voice system ignores UAudioComponent:Play() (turn 7: "ok", no sound). Its own statics play a sound at a point
        -- with the attenuation asset, as the game's voices are.
        local how, ok = "sead", false
        if not (d.sound and valid(d.sound)) and d.path then
            -- the game unloads the line a few minutes after it played: load it again by its asset path
            d.sound = safe(function() return StaticFindObject(d.path) end)
            if not (d.sound and valid(d.sound)) then
                pcall(LoadAsset, d.path)
                d.sound = safe(function() return StaticFindObject(d.path) end)
                how = "sead reloaded"
            end
        end
        if d.sound and valid(d.sound) and d.where then
            ok = pcall(function()
                local sead = StaticFindObject("/Script/SQEXSEAD.Default__SQEXSEADStatics")
                local comp = sead:SpawnSoundAtLocation(pawn, d.sound, {X = d.where.x, Y = d.where.y, Z = d.where.z}, 0, 0.0, 0, 0.0,
                    0, {Pitch = 0.0, Yaw = 0.0, Roll = 0.0}, false, false, 1.0, 1.0, 0.0, d.att, nil, false, false, 1.0, 0, 0)
                how = how .. " " .. (valid(comp) and "component" or "no component")
                -- not auto-destroyed: the last component keeps the line referenced, so the game doesn't unload it
                -- between plays (it did after a few minutes, and loading it again by path failed)
                if valid(comp) then d.keep = comp end
            end)
        else
            how = "sound gone " .. tostring(d.path)
        end
        log(string.format("demo play %s %s %s pawn %.0f cm camera %.0f cm listener %s z %.0f asset %s", d.name, how,
            ok and "ok" or "FAILED", logic.distance(d.where, here), logic.distance(d.where, camera), state.listener,
            state.listener_z or 0, state.asset))
    end)
end

local busy = false
local cost = {n = 0, ms = 0, max = 0, since = os.clock()}
LoopAsync(math.min(25, settings.tick_ms), function()
    if busy and os.clock() - busy > 5 then
        -- a queued tick that never ran (a load can drop the queue): don't wait on it for ever
        log("tick queued 5 s ago never ran; queuing again")
        busy = false
    end
    if not busy and gate.is_ready() and due() then
        -- Marked busy before queuing: the game thread can run the tick before gate.run returns, and setting busy from
        -- its return value afterwards left it set for good (turn 1: ticks stopped after a minute).
        busy = os.clock()
        local queued = gate.run(function()
            local t0 = settings.cost and os.clock()
            local ok, err = pcall(tick)
            if t0 then
                local ms = (os.clock() - t0) * 1000
                cost.n, cost.ms, cost.max = cost.n + 1, cost.ms + ms, math.max(cost.max, ms)
                if os.clock() - cost.since >= 30 then
                    local span = os.clock() - cost.since
                    log(string.format("cost: %d ticks in %.0f s, %.1f ms game thread (%.2f ms/s), longest %.1f ms, listener %s",
                        cost.n, span, cost.ms, cost.ms / span, cost.max, state.listener))
                    cost.n, cost.ms, cost.max, cost.since = 0, 0, 0, os.clock()
                end
            end
            busy = false
            if not ok then log("tick error " .. tostring(err)) end
        end)
        if not queued then busy = false end
    end
    return false
end)

-- Ctrl+Shift+V (range_key): the next range, saved to NaturalChatter.ini, applied at once and shown in the game's message log.
local function show_notice(text)
    -- The game's own right-side message log (where "The elevator is broken." shows), plain text, no icon.
    local api = menu()
    if not api then log("no menu API for: " .. text) return end
    local ok = pcall(function() api:AddMessageLog_AnyThread(0, text, 0, 0, 0) end)
    log("notice " .. text .. (ok and "" or " (call failed)"))
end
local function next_range()
    read_settings(os.clock())   -- the page may just have changed it
    if not settings.enabled then return end
    local value = logic.next_range(settings.range_steps, settings.range_m)
    settings.range_m = value
    local text = ini_text and logic.set_range_in_text(ini_text, value)
    if text and write_file(INI, text) then ini_text = text else log("NaturalChatter.ini not written") end
    log("range key: range_m " .. tostring(value))
    state.asset_applied = nil
    state.asset_next_try = 0
    pcall(apply_asset, os.clock())
    pcall(show_notice, logic.range_notice(value))
end
if settings.range_key ~= "" and settings.range_key:lower() ~= "none" and Key[settings.range_key:upper()] then
    -- The key's callback isn't on the game thread. All of it runs there: reLink writes the same file there too.
    local ok, err = pcall(RegisterKeyBind, Key[settings.range_key:upper()], {ModifierKey.CONTROL, ModifierKey.SHIFT}, function()
        gate.run(function() local done, e = pcall(next_range) if not done then log("range key error " .. tostring(e)) end end)
    end)
    if not ok then log("range key not registered: " .. tostring(err)) end
end
