-- reo_scenarios.lua — the emergency catalog.
--
-- The deck decides *when* something goes wrong; a scenario decides *what*. Each
-- entry owns its own effect, so adding an emergency does not mean touching the
-- clock, the deck or the GUI.
--
-- Entry contract:
--   id, label            identity and a human-readable name
--   applies(ac)          may this scenario be dealt to this aircraft?
--   arm(ev)              choose the specifics (which engine, how much)
--   fire(ev)             make it happen
--   enforce(ev)          per-frame upkeep; nil if the sim holds the failure itself
--   clear(ev)            undo it and release any override
--   expected_actions     control inputs that count as "responding" (grading)
--   metrics              which measurements are meaningful for this scenario
--   ias_target           reference speed the recovery should be flown at
--
-- Only engine_out is populated today. Most future entries will set a
-- sim/operation/failures/rel_* dataref in fire() and need no enforce() at all —
-- X-Plane holds those failures itself. That is the point of the indirection.

local M = {}

local reo, state, util

M.SCENARIOS = {}

-- A real engine failure. X-Plane's failure datarefs are an enum: 0 = working and 6 =
-- failed now (Laminar's own scripts test == 6). rel_engfai<N> is "Engine Failure -
-- engine N loss of power without smoke", counting engines from 0. X-Plane holds the
-- failure itself, so nothing needs enforcing; it only has to be let go again.
local FAILED_NOW = 6

local function engfai_name(engine)
    return "sim/operation/failures/rel_engfai" .. string.format("%d", engine)
end

-- Lets go of a real engine failure this script set, if one is outstanding. The engine
-- is NOT restarted: relighting it is the pilot's job. Safe to call at any time: it
-- does nothing when no failure is held, so every path that ends or replaces a
-- failure (clear, disable, redeal, new flight, a script reload) can simply call it.
-- state.dead_engine is also saved in the deck state file, which is what lets a
-- reloaded script find and release a failure its predecessor left behind.
function M.release_dead()
    local engine = state.dead_engine
    if engine == nil then return false end
    state.dead_engine = nil
    local ok, err = pcall(set, engfai_name(engine), 0)
    if ok then
        logMsg(string.format(
            "Random Engine Failure: engine %d failure released (it stays stopped until you restart it).",
            engine + 1))
    else
        logMsg(string.format("Random Engine Failure: WARNING could not release the engine %d failure (%s).",
            engine + 1, tostring(err)))
    end
    return true
end

M.SCENARIOS["engine_out"] = {
    id = "engine_out",
    label = "Partial/total power loss",

    applies = function(ac)
        return (ac.engines or 0) >= 1
    end,

    -- Pick the engine and the exact power loss. The severity card has already
    -- been drawn; the band it names is clamped into the configured reduction
    -- range so the config still governs how bad things can get.
    arm = function(ev)
        -- The panel can pin the failure to one engine (1-based; 0 = random). A pin
        -- the aircraft cannot honour, such as engine 2 on a single, is ignored.
        local pin = state.pref_engine or 0
        if pin >= 1 and pin <= (NUM_ENGINES or 1) then
            ev.engine = pin - 1
        else
            ev.engine = math.random(0, (NUM_ENGINES or 1) - 1)
        end

        local band = reo.deck.SEVERITY_BANDS[ev.severity]
        local cfg = reo.cfg
        local lo = util.clamp(band[1], cfg.min_reduction, cfg.max_reduction)
        local hi = util.clamp(band[2], cfg.min_reduction, cfg.max_reduction)
        ev.reduction = lo + (math.random() * (hi - lo))

        -- Mirror onto the shared state the clock and GUI read.
        state.target_engine = ev.engine
        state.reduction_amount = ev.reduction
        return ev
    end,

    -- Taking the override is all that is needed; enforce() does the work from
    -- here, every frame, until cleared.
    fire = function(ev)
        THROTTLE_OVERRIDE = 1
        state.clamp_logged = false

        -- A failure that takes ALL the power is idle power unless asked otherwise. In
        -- "dead" mode it is a real engine failure instead, so X-Plane's own model takes
        -- over: the engine stops, the prop windmills, and the alternator and vacuum pump
        -- it drives stop with it. The test is the reduction, not the card's name: a
        -- "total" card, unless max_reduction caps it below 1.0 (which says the user
        -- does not want the engine taken away entirely); and, equally, any card when
        -- min_reduction has been raised to 1.0, since then every failure takes it all.
        -- The throttle clamp keeps running either way; on a dead engine it is moot.
        if state.total_mode == "dead" and (ev.reduction or 0) >= 0.999 then
            local name = engfai_name(ev.engine)
            local ok, err = pcall(set, name, FAILED_NOW)
            if ok then
                ev.dead = true
                state.dead_engine = ev.engine
                local read_ok, now = pcall(get, name)
                logMsg(string.format(
                    "Random Engine Failure: REAL engine failure on engine %d (%s set to %d, reads back %s).",
                    ev.engine + 1, name, FAILED_NOW, read_ok and tostring(now) or "?"))
            else
                logMsg(string.format(
                    "Random Engine Failure: could not set %s (%s) - flying it as an idle-power failure instead.",
                    name, tostring(err)))
            end
        end
    end,

    -- Drive every engine each frame: the failed one clamped to its cap, the rest
    -- following pilot input so hardware throttles keep working normally.
    enforce = function(ev)
        THROTTLE_OVERRIDE = 1

        local max_allowed = 1.0 - state.reduction_amount
        local target = state.target_engine
        local n = math.max(0, (NUM_ENGINES or 0))
        for i = 0, n - 1 do
            local pilot_cmd = COCKPIT_THROTTLE[i] or 0.0
            if i == target then
                -- Failed engine: clamp to cap but allow pilot to pull back further
                local desired = math.min(pilot_cmd, max_allowed)
                if not state.clamp_logged and (THROTTLE_RATIO[i] or 0) > desired then
                    logMsg(string.format(
                        "Random Engine Failure: [%s] Clamp applied on engine %d | prev_actual=%.2f -> cmd=%.2f | max_allowed=%.2f | snapshot=%s",
                        util.now_ts(), i + 1, THROTTLE_RATIO[i] or -1, desired, max_allowed,
                        reo.throttle_snapshot()))
                    state.clamp_logged = true
                end
                THROTTLE_RATIO_USE[i] = desired
            else
                -- Good engine(s): forward pilot input so hardware keeps working
                THROTTLE_RATIO_USE[i] = pilot_cmd
            end
        end
    end,

    clear = function(ev)
        THROTTLE_OVERRIDE = 0
        M.release_dead()
    end,

    expected_actions = { "mixture", "prop", "throttle" },
    metrics = { "reaction_s", "correct_engine", "ias_band", "bank", "alt_loss" },
    ias_target = "vyse_or_glide",
}

function M.get(id)
    return M.SCENARIOS[id]
end

-- Every scenario that may be dealt to the current aircraft. The deck only deals
-- engine_out today, but this is the seam a scenario deck will draw from.
function M.applicable(ac)
    local out = {}
    for id, sc in pairs(M.SCENARIOS) do
        if sc.applies == nil or sc.applies(ac) then
            out[#out + 1] = id
        end
    end
    table.sort(out) -- stable order regardless of pairs() iteration
    return out
end

function M.init(context)
    reo = context
    state = context.state
    util = context.util
    return M
end

return M
