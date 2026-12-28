-- Natural Chatter: pure functions (no game calls), so tests/run_tests.py can check them offline.
local M = {}

M.DEFAULTS = {
    enabled = true,
    -- "character": the listener stands on Cloud (whoever you control). "camera" = the game's own listener.
    hear_from = "character",
    -- The listener is turned again only when the camera's angle to Cloud moved this many degrees.
    turn_step_deg = 2,
    -- Development (turn 5 perf test): attach the override to the camera instead of Cloud (same place as the game's).
    listener_test_camera = false,
    -- Which way the listener on Cloud faces, so which way sounds pan: "camera" (left and right follow the screen),
    -- "cloud" (they follow Cloud's body; turning the camera changes nothing) or "centre" (no panning at all).
    listener_facing = "cloud",
    -- Our own volume curve for passers-by, on top of the game's: full volume within full_cm of Cloud, falling to
    -- floor at silent_cm (linear in decibels between them), times mob_gain everywhere. 0 = leave the game's level.
    own_curve = false,
    full_cm = 300,
    silent_cm = 1500,
    floor = 0.0,
    mob_gain = 0.7,
    -- How far passers-by can be heard, in metres: silent from range_m, full volume within a fifth of it, a straight fade
    -- between. 0 = the game's range (full to 5 m, silent from 25 m). Steps of 0.5, as on reLink's page.
    range_m = 10,
    -- Advanced: the game's passer-by attenuation asset in centimetres (vanilla 500 full volume, then 2000 to silence).
    -- -1 = from range_m.
    asset_inner_cm = -1,
    asset_falloff_cm = -1,
    -- How far the crowd's grunts and gasps (a passer-by reacting to you walking up or bumping them) can be heard, in metres,
    -- with the same shape as range_m. They have their own setting in the game: full to 2 m, silent from 10 m. 0 = the
    -- game's; -1 = silent. Whole metres, as on reLink's page.
    crowd_range_m = 4,
    -- Ctrl+Shift+<range_key> steps range_m through range_steps (0 = the game's range), saves it to
    -- NaturalChatter.ini and applies it at once. "none" = no key.
    range_key = "V",
    range_steps = "7.5 10 12.5 15 0",
    -- Development: probe keys (Ctrl+Shift+F5..F11) and a log file beside the scripts.
    probe = false,
    log = false,
    -- Development: log the loop's own game-thread time every 30 s (no other logging, voices not followed).
    cost = false,
    tick_ms = 200,
    -- A settings file the mod hasn't seen yet: M.first_ini.
    fresh = false,
}

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- The settings main.lua takes over while the game runs; the others count from the start of the game.
M.LIVE = {"enabled", "hear_from", "listener_facing", "range_m", "crowd_range_m", "range_steps", "asset_inner_cm",
    "asset_falloff_cm"}

local ON = {["1"] = true, ["true"] = true, on = true, yes = true}
local FACING = {cloud = "Cloud", camera = "Camera", centre = "Centre", center = "Centre"}

-- A line's key (in lower case) and value, or nothing. Reads NaturalChatter.ini and the settings.txt of 1.1.0 and earlier.
local function key_value(line)
    local key, value = line:match("^%s*([%w_]+)%s*=(.*)$")
    if key then return key:lower(), trim((value:gsub("[;#].*$", ""))) end
end

local function snap(n, step, least, most) return math.max(least, math.min(most, math.floor(n / step + 0.5) * step)) end

function M.parse_settings(text)
    local out = {}
    for k, v in pairs(M.DEFAULTS) do out[k] = v end
    if not text then return out end
    for raw in text:gmatch("[^\r\n]+") do
        local key, value = key_value(raw)
        local default = M.DEFAULTS[key or ""]
        if type(default) == "boolean" then
            out[key] = ON[value:lower()] == true
        elseif type(default) == "number" then
            local n = tonumber(value)
            if n and n == n then out[key] = n end
        elseif default ~= nil then
            out[key] = value
        end
    end
    out.hear_from = out.hear_from:lower() == "camera" and "camera" or "character"
    out.listener_facing = (FACING[out.listener_facing:lower()] or "Cloud"):lower()
    if out.silent_cm <= out.full_cm then out.silent_cm = out.full_cm + 1 end
    if out.floor < 0 then out.floor = 0 end
    if out.floor > 1 then out.floor = 1 end
    if out.mob_gain < 0 then out.mob_gain = 0 end
    if out.mob_gain > 2 then out.mob_gain = 2 end
    if out.tick_ms < 50 then out.tick_ms = 50 end
    out.range_m = snap(out.range_m, 0.5, 0, 50)
    out.crowd_range_m = out.crowd_range_m < 0 and -1 or snap(out.crowd_range_m, 1, 0, 50)
    return out
end

-- Whose ears: "player" (the listener stands on Cloud) or "camera" (the game's own).
function M.listener(s) return s.enabled and s.hear_from == "character" and "player" or "camera" end

-- The range after current in the steps list ("7.5 10 12.5 15 0"); the first step when current isn't in it.
function M.next_range(steps, current)
    local list = {}
    for word in tostring(steps or ""):gmatch("%S+") do
        local n = tonumber(word)
        if n and n == n and n >= 0 and n <= 50 then list[#list + 1] = snap(n, 0.5, 0, 50) end
    end
    if #list == 0 then list = {7.5, 10, 12.5, 15, 0} end
    for i, v in ipairs(list) do
        if math.abs(v - (current or -1)) < 1e-6 then return list[i % #list + 1] end
    end
    return list[1]
end

local function number_text(n)
    if n == math.floor(n) then return string.format("%d", n) end
    return (string.format("%.2f", n):gsub("0+$", ""):gsub("%.$", ""))
end

-- The settings text with this key's value replaced, everything else kept as it is, comments and line ends included. A key
-- that isn't there is added under [NaturalChatter], where reLink looks for it.
function M.set_value(text, key, value)
    local found, section = false, nil
    local out = text:gsub("[^\r\n]+", function(line)
        local name = key_value(line)
        if name == key then
            found = true
            local head, rest = line:match("^([^=]*=[ \t]*)(.*)$")
            return head .. value .. (rest:match("[ \t]*[;#].*$") or "")
        end
        if not section and line:lower():match("^%s*%[%s*naturalchatter%s*%]") then section = line end
    end)
    if found then return out end
    local eol = text:find("\r\n", 1, true) and "\r\n" or "\n"
    local line = key .. " = " .. value
    if section then
        local _, last = text:find(section, 1, true)
        return text:sub(1, last) .. eol .. line .. text:sub(last + 1)
    end
    return text .. ((text == "" or text:sub(-1) == "\n") and "" or eol) .. "[NaturalChatter]" .. eol .. line .. eol
end

function M.set_range_in_text(text, value) return M.set_value(text, "range_m", number_text(value)) end

local function values(text)
    local out = {}
    for line in (text or ""):gmatch("[^\r\n]+") do
        local key, value = key_value(line)
        if key == "listener_on_player" then key, value = "hear_from", ON[value:lower()] and "Character" or "Camera" end
        if key and M.DEFAULTS[key] ~= nil then out[key] = value end
    end
    return out
end

-- reLink takes a page off its list when the file holds a value that isn't on the page, down to the capital letter. So
-- every value a page row shows is written as the page has it; one the mod can't read becomes the default.
function M.tidy(text)
    local now, s = values(text), M.parse_settings(text)
    local want = {hear_from = s.hear_from == "camera" and "Camera" or "Character", listener_facing = FACING[s.listener_facing],
        range_m = number_text(s.range_m), crowd_range_m = number_text(s.crowd_range_m)}
    if now.enabled ~= "0" and now.enabled ~= "1" then want.enabled = s.enabled and "1" or "0" end
    if #(now.range_key or "") > 24 then want.range_key = M.DEFAULTS.range_key end
    for key, value in pairs(want) do
        if now[key] and now[key] ~= value then text = M.set_value(text, key, value) end
    end
    return text
end

-- The settings file at the start of the game. A new one (fresh = 1: a first install or an update) gets the player's values:
-- from the copy the mod keeps, or from an older version's settings.txt. What was changed in the new file itself stays.
function M.first_ini(text, default, saved, old)
    if M.parse_settings(text).fresh then
        local now, plain = values(text), values(default)
        for key, value in pairs(values(saved or old)) do
            if key == "range_key" and value == "" then value = "none" end
            if key ~= "fresh" and value ~= "" and (now[key] == nil or now[key] == plain[key]) then
                text = M.set_value(text, key, value)
            end
        end
        text = M.set_value(text, "fresh", "0")
    end
    return M.tidy(text)
end

-- The line shown in the game's message log after the key.
function M.range_notice(value)
    if value <= 0 then return "Passer-by voices: the game's range" end
    return "Passer-by voices: heard up to " .. number_text(value) .. " m"
end

-- The passer-by asset's inner radius and falloff (cm) for these settings; -1 keeps the game's value.
function M.asset_range(s)
    local inner, falloff = -1, -1
    if s.range_m > 0 then
        inner = math.floor(s.range_m * 20 + 0.5)
        falloff = math.floor(s.range_m * 80 + 0.5)
    end
    if s.asset_inner_cm >= 0 then inner = s.asset_inner_cm end
    if s.asset_falloff_cm >= 0 then falloff = s.asset_falloff_cm end
    return inner, falloff
end

-- The crowd reaction asset's inner radius and falloff (cm): -1, -1 keeps the game's; silent is 1, 1.
function M.crowd_range(s)
    local r = s.crowd_range_m
    if r == 0 then return -1, -1 end
    if r < 0 then return 1, 1 end
    return math.floor(r * 20 + 0.5), math.floor(r * 80 + 0.5)
end

-- What kind of voice a sound asset is, from its path. Ambient passers-by are in Voice/<lang>/Field/<area>/NPC_<map>/,
-- plus the Costa del Sol meet-up barkers in .../MeetupQuest/ (CHATTER-CENSUS.md). Main-cast field talk is in PV_<map>/,
-- cutscene voices in Voice/<lang>/Cut/.
function M.classify(path)
    if type(path) ~= "string" then return "other" end
    if not path:find("/Sound/Voice/", 1, true) then return "other" end
    if path:find("/Cut/", 1, true) then return "cut" end
    -- passers-by (NPC_<town>), meet-up crowds, generic crowd reactions (Character/Mob/VO_MB*) and the Queen's Blood
    -- players' call-outs (Resident/CardGame/CARDG_*)
    for _, part in ipairs({"/NPC_", "/MeetupQuest/", "/Character/Mob/", "/CardGame/"}) do
        if path:find(part, 1, true) then return "mob" end
    end
    if path:find("/PV_", 1, true) then return "cast" end
    return "voice"
end

-- Linear gain for a passer-by voice dist_cm from Cloud. Full volume up to full_cm, then a fall that is linear in
-- decibels down to floor (or -40 dB when floor is 0) at silent_cm, and floor (0 = silent) beyond. mob_gain comes in
-- between full_cm and twice that, so someone talking to Cloud face to face (a card match) keeps full volume.
function M.gain(dist_cm, s)
    local g
    if dist_cm <= s.full_cm then
        g = 1
    elseif dist_cm >= s.silent_cm then
        g = s.floor
    else
        local t = (dist_cm - s.full_cm) / (s.silent_cm - s.full_cm)
        local bottom_db = s.floor > 0 and 20 * math.log(s.floor, 10) or -40
        g = 10 ^ (t * bottom_db / 20)
    end
    local ramp = math.min(1, math.max(0, (dist_cm - s.full_cm) / math.max(1, s.full_cm)))
    return g * (1 + (s.mob_gain - 1) * ramp)
end

-- Centre's own fade, the game's shape: full to inner, a straight fade over falloff (cm). Never 0, which would end the line.
M.QUIET = 0.001
function M.fade(distance, inner, falloff)
    if distance <= inner then return 1 end
    if falloff <= 0 then return M.QUIET end
    return math.max(M.QUIET, 1 - (distance - inner) / falloff)
end

function M.distance(a, b)
    if not a or not b then return math.huge end
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

return M
