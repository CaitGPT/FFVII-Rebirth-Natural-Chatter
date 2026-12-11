-- Natural Chatter: pure functions (no game calls), so tests/run_tests.py can check them offline.
local M = {}

M.DEFAULTS = {
    enabled = true,
    -- Distance from Cloud, not the camera: the game's own volume curve is measured from the listener (the camera), so
    -- the mod moves the listener's distance point onto the party leader. 0 leaves the game's camera listener.
    -- Off by default (turn 5): with the listener at Cloud the game runs 2 to 5 fps slower while walking.
    listener_on_player = false,
    -- The listener is turned again only when the camera's angle to Cloud moved this many degrees.
    turn_step_deg = 2,
    -- Development (turn 5 perf test): attach the override to the camera instead of Cloud (same place as the game's).
    listener_test_camera = false,
    -- Which way the listener on Cloud faces, so which way sounds pan: "camera" (left and right follow the screen),
    -- "cloud" (they follow Cloud's body; turning the camera changes nothing) or "centre" (no panning at all).
    listener_facing = "cloud",
    -- Our own volume curve for passers-by, on top of the game's: full volume within full_cm of Cloud, falling to
    -- floor at silent_cm (linear in decibels between them), times mob_gain everywhere. 0 = leave the game's level.
    own_curve = true,
    full_cm = 300,
    silent_cm = 1500,
    floor = 0.0,
    mob_gain = 0.7,
    -- How far passers-by can be heard, in metres: silent from range_m, full volume within a fifth of it, a straight fade
    -- between. 0 = the game's range (full to 5 m, silent from 25 m). Read again at every load.
    range_m = 10,
    -- Advanced: the game's passer-by attenuation asset in centimetres (vanilla 500 full volume, then 2000 to silence).
    -- -1 = from range_m.
    asset_inner_cm = -1,
    asset_falloff_cm = -1,
    -- How far the crowd's grunts and gasps (a passer-by reacting to you walking up or bumping them) can be heard, in metres,
    -- with the same shape as range_m. They have their own setting in the game: full to 2 m, silent from 10 m. 0 = the
    -- game's; -1 = silent. Read again at every load.
    crowd_range_m = 4,
    -- Ctrl+Shift+<range_key> steps range_m through range_steps (0 = the game's range), saves it to settings.txt and
    -- applies it at once. Empty = no key.
    range_key = "V",
    range_steps = "7.5 10 12.5 15 0",
    -- Development: probe keys (Ctrl+Shift+F5..F11) and a log file beside the scripts.
    probe = false,
    log = false,
    -- Development: log the loop's own game-thread time every 30 s (no other logging, voices not followed).
    cost = false,
    tick_ms = 200,
}

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

function M.parse_settings(text)
    local out = {}
    for k, v in pairs(M.DEFAULTS) do out[k] = v end
    if not text then return out end
    for raw in text:gmatch("[^\r\n]+") do
        local line = trim(raw)
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local key, value = line:match("^([%w_]+)%s*=%s*(.-)$")
            if key and M.DEFAULTS[key] ~= nil then
                local default = M.DEFAULTS[key]
                if type(default) == "boolean" then
                    out[key] = (value == "1" or value:lower() == "true" or value:lower() == "on")
                elseif type(default) == "number" then
                    local n = tonumber(value)
                    if n and n == n then out[key] = n end
                else
                    out[key] = value
                end
            end
        end
    end
    if out.silent_cm <= out.full_cm then out.silent_cm = out.full_cm + 1 end
    if out.floor < 0 then out.floor = 0 end
    if out.floor > 1 then out.floor = 1 end
    if out.mob_gain < 0 then out.mob_gain = 0 end
    if out.mob_gain > 2 then out.mob_gain = 2 end
    if out.tick_ms < 50 then out.tick_ms = 50 end
    if out.range_m < 0 then out.range_m = 0 end
    if out.range_m > 50 then out.range_m = 50 end
    if out.crowd_range_m < 0 then out.crowd_range_m = -1 end
    if out.crowd_range_m > 50 then out.crowd_range_m = 50 end
    return out
end

-- The range after current in the steps list ("7.5 10 12.5 15 0"); the first step when current isn't in it.
function M.next_range(steps, current)
    local list = {}
    for word in tostring(steps or ""):gmatch("%S+") do
        local n = tonumber(word)
        if n and n == n and n >= 0 and n <= 50 then list[#list + 1] = n end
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

-- settings.txt with its range_m line set to value (added at the end if missing); the rest kept as it is.
function M.set_range_in_text(text, value)
    text = text or ""
    local line = "range_m = " .. number_text(value)
    local out, n = text:gsub("([\r\n])range_m[ \t]*=[^\r\n]*", "%1" .. line, 1)
    if n == 0 then
        out, n = text:gsub("^range_m[ \t]*=[^\r\n]*", line, 1)
    end
    if n == 0 then
        out = text .. ((text == "" or text:sub(-1) == "\n") and "" or "\n") .. line .. "\n"
    end
    return out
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

function M.distance(a, b)
    if not a or not b then return math.huge end
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

return M
