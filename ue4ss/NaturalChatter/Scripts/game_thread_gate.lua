-- game_thread_gate: no ExecuteInGameThread until the game is really running.
--
-- Why (2026-11-27). Under Proton, an ExecuteInGameThread queued while UE4SS is still starting mods kills the game:
-- a probe that made one call in main.lua stopped the game at start-up, and the same probe without the call ran on.
-- On Windows a mod's first ExecuteInGameThread also adds UE4SS's game-thread callback to its ProcessEvent callback
-- list, and doing that from the async thread during play can move the list under the game thread (2026-11-02).
--
-- So this mod's first call is made on the game thread, from a hook on PlayerController:ClientRestart (the game
-- possessing a pawn: at the title screen and after every load). Until then run() queues nothing and returns false.
-- If the hook cannot be registered, the first call waits FALLBACK_S seconds of the mod's own loop instead. That
-- fallback is the less safe path (the first call then comes from the async thread during play) and says so in
-- UE4SS.log.
--
-- Why the hook is safe: ClientRestart runs inside ProcessEvent's original body, after that call's walk of the
-- pre-callback list, and the first call adds to the pre list only. It is not safe if ClientRestart were ever called
-- from inside a ProcessEvent pre-callback (such as a Lua game-thread action); we have not seen that.
--
--   local gate = require("game_thread_gate")
--   gate.start(log)                         -- in main.lua, while the mod loads (RegisterHook is safe then)
--   gate.start(log, first)                  -- first(), optional, runs on the game thread in the first call
--   LoopAsync(100, function()
--       if want_work then gate.run(function() ... end) end   -- false, and nothing queued, until the game is up
--       return false
--   end)
local M = {
    ready = false,       -- true once the first ExecuteInGameThread has been made
    how = nil,           -- "ClientRestart" or "fallback"
    FALLBACK_S = 20,
}

local HOOK = "/Script/Engine.PlayerController:ClientRestart"
local started, hooked, first_poll = false, false, nil
local log = function() end
local first = nil
local real_egt = nil -- UE4SS's own ExecuteInGameThread, kept at start() in case a scheduler replaces the global later

local function open(how)
    if M.ready then return end
    M.ready, M.how = true, how
    -- Registers UE4SS's game-thread callback for this mod. From the hook this is the game thread itself.
    pcall(real_egt or ExecuteInGameThread, function()
        if first then pcall(first) end
    end)
    if how == "fallback" then
        -- The less safe path: this first call comes from the async loop during play, the cross-thread registration
        -- the hook is there to avoid (2026-11-02). Said in UE4SS.log whatever the mod's own logging does.
        local warning = "WARNING: game thread opened by the " .. M.FALLBACK_S .. " s fallback, from the async loop, not " ..
            "the game thread (no ClientRestart hook)"
        print("[game_thread_gate] " .. warning .. "\n")
        log(warning)
    else
        log("game thread open (" .. how .. ")")
    end
end

-- Call once from main.lua. logger(line) and on_first_call() are optional.
function M.start(logger, on_first_call)
    if logger then log = logger end
    if on_first_call then first = on_first_call end
    if started then return hooked end
    started = true
    real_egt = ExecuteInGameThread
    local ok, err = pcall(RegisterHook, HOOK, function() end, function()
        if not M.ready then open("ClientRestart") end
    end)
    hooked = ok
    if not ok then
        local warning = "WARNING: no ClientRestart hook (" .. tostring(err) .. "); the first game-thread call waits " ..
            M.FALLBACK_S .. " s and then comes from the async loop"
        print("[game_thread_gate] " .. warning .. "\n")
        log(warning)
    end
    return ok
end

-- True once game-thread work may be queued. Without the hook, counts the fallback from its first call.
function M.is_ready()
    if M.ready then return true end
    if started and not hooked then
        local now = os.time()
        first_poll = first_poll or now
        if now - first_poll >= M.FALLBACK_S then open("fallback") end
    end
    return M.ready
end

-- ExecuteInGameThread(fn) once the game is up (the global one, so a scheduler that replaced it still sees the call);
-- otherwise nothing is queued and it returns false.
function M.run(fn)
    if not M.is_ready() then return false end
    ExecuteInGameThread(fn)
    return true
end

return M
