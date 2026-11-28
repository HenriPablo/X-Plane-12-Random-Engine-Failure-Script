-- X-Plane 12 Random Engine Failure Script
-- For use with FlyWithLua
--
-- This file is the loader: config, datarefs, the flight clock, and the callback
-- shims FlyWithLua registers by name. The deck, the emergency catalog and the
-- GUI live in Modules/reo_*.lua — deploy them with the deploy script, or the
-- require() calls below will fail loudly.

-- =============================================================================
-- VERIFICATION SECTION (Simple check to see if script is running)
-- =============================================================================
logMsg("Random Engine Failure script loaded successfully!")

-- =============================================================================
-- CONFIGURATION / DEFAULTS
-- =============================================================================
-- These are defaults. They can be overridden per-flight by an optional config
-- file next to this script (see load_config below). X-Plane does not pass
-- command-line arguments to FlyWithLua, so a config file is the supported way
-- to control the script without editing it. An external launcher can write the
-- file before starting X-Plane (see tools/practice-launch.bat).
local DEFAULT_ENABLED = true            -- Master switch: run the failure logic at all
local DEFAULT_SESSION_MINUTES = 25      -- Nominal flying-time length of a practice session
local DEFAULT_CLEAN_FLIGHT_CHANCE = 0.35 -- Fraction of flights that get no failure at all
local DEFAULT_START_DELAY_MINUTES = 0   -- Guaranteed quiet minutes of flight before any failure
local DEFAULT_FAILURE_DEADLINE_MINUTES = 0 -- Backstop: fire by this point of flight (0 = no backstop)
local DEFAULT_REQUIRE_AIRBORNE = true   -- Only count time once the wheels leave the ground
local DEFAULT_MIN_REDUCTION = 0.3       -- Floor for the power reduction (fraction of throttle lost)
local DEFAULT_MAX_REDUCTION = 1.0       -- Ceiling for the power reduction (1.0 = driven to idle)
local DEFAULT_DEBUG_REVEAL = false      -- Show countdown / deck state in the GUI (spoils surprise)
local DEFAULT_RECORDER = true           -- Record and measure how you fly each failure
local DEFAULT_GRADE_WINDOW_SECONDS = 120 -- How long after a failure the recorder keeps measuring
local DEFAULT_GRADE_HDG_BAND_DEG = 10   -- Heading band for the debrief verdict (placeholder: set your own standard)
local DEFAULT_GRADE_IAS_BAND_KT = 5     -- Airspeed band for the debrief (placeholder: set your own standard)
local DEFAULT_TAKEOFF_CARDS = true      -- Deal low-level takeoff failures (only when start_delay_minutes = 0)
local DEFAULT_TAKEOFF_MIN_FT = 20       -- Lowest height above ground a takeoff failure may fire at
local DEFAULT_TAKEOFF_SPLIT_FT = 150    -- Boundary between the takeoff_low and takeoff_climb cards
local DEFAULT_TAKEOFF_MAX_FT = 500      -- Highest height above ground a takeoff failure may fire at
local DEFAULT_PRACTICE_FOCUS = "any"    -- Part of the flight to work on (any | takeoff | cruise | arrival); "any" = the deck
local DEFAULT_PRACTICE_ENGINE = 0       -- Pin the failure to this engine, 1-based (0 = random)
local DEFAULT_PRACTICE_SEVERITY = "any" -- Pin the severity (light | heavy | total); "any" = the deck
local DEFAULT_TOTAL_FAILURE_MODE = "idle" -- How a "total" failure is made: idle (throttle held at idle) | dead (a real engine failure)

-- Runtime config (populated by load_config)
local cfg = {
    enabled = DEFAULT_ENABLED,
    session_minutes = DEFAULT_SESSION_MINUTES,
    clean_flight_chance = DEFAULT_CLEAN_FLIGHT_CHANCE,
    start_delay_minutes = DEFAULT_START_DELAY_MINUTES,
    failure_deadline_minutes = DEFAULT_FAILURE_DEADLINE_MINUTES,
    require_airborne = DEFAULT_REQUIRE_AIRBORNE,
    min_reduction = DEFAULT_MIN_REDUCTION,
    max_reduction = DEFAULT_MAX_REDUCTION,
    debug_reveal = DEFAULT_DEBUG_REVEAL,
    recorder = DEFAULT_RECORDER,
    grade_window_seconds = DEFAULT_GRADE_WINDOW_SECONDS,
    grade_hdg_band_deg = DEFAULT_GRADE_HDG_BAND_DEG,
    grade_ias_band_kt = DEFAULT_GRADE_IAS_BAND_KT,
    takeoff_cards = DEFAULT_TAKEOFF_CARDS,
    takeoff_min_ft = DEFAULT_TAKEOFF_MIN_FT,
    takeoff_split_ft = DEFAULT_TAKEOFF_SPLIT_FT,
    takeoff_max_ft = DEFAULT_TAKEOFF_MAX_FT,
    practice_focus = DEFAULT_PRACTICE_FOCUS,
    practice_engine = DEFAULT_PRACTICE_ENGINE,
    practice_severity = DEFAULT_PRACTICE_SEVERITY,
    total_failure_mode = DEFAULT_TOTAL_FAILURE_MODE,
}

-- =============================================================================
-- SHARED STATE
-- =============================================================================
-- One table, so the modules and this file are demonstrably looking at the same
-- values rather than at copies that drift.
local state = {
    -- Failure status
    failure_triggered = false,
    target_engine = -1,
    reduction_amount = 0,
    clamp_logged = false,
    script_enabled = true,  -- Effective on/off (starts from cfg.enabled, toggleable in-sim)
    initialized = false,    -- Have we successfully armed after detecting engines?

    -- Stage 1: pause-aware, airborne-anchored flight clock
    flight_elapsed = 0,     -- Seconds of actual flying time since arming
    last_tick = 0,          -- Previous SIM_TIME sample, for delta accumulation
    airborne = false,       -- Latched true on first liftoff after arming
    liftoff_logged = false,

    -- Stage 2/3: what this flight drew from the deck
    armed = false,          -- A failure is scheduled for this flight
    clean_flight = false,   -- This flight's card was "clean" — nothing will happen
    card_bucket = "none",   -- clean | early | mid | late | takeoff_low | takeoff_climb
    card_severity = "none", -- light | heavy | total
    target_elapsed = 0,     -- Flying seconds at which the failure fires (timing cards)
    target_height_ft = nil, -- Takeoff cards: height above ground (ft) the climb must reach; nil for timing cards

    -- Takeoff cards measure height above the ground the aircraft took off from.
    -- ground_agl_m is the y_agl reading while on the ground (it is not zero on a
    -- runway: it is the reference point's height). have_ground says we have seen
    -- the ground at all -- a flight that starts airborne never does.
    have_ground = false,
    ground_agl_m = 0,
    last_height_ft = 0,     -- Height on the previous frame, to catch the upward crossing

    -- Practice choices (set in the panel; the config gives the starting values).
    -- "any" / 0 / "any" is "Surprise me": the deck, exactly as before. card_origin
    -- says whether the card in play came from the deck or is a practice card, which
    -- is what decides whether it is held over and whether it spends deck cards.
    focus = "any",
    pref_engine = 0,
    pref_severity = "any",
    card_origin = "deck",

    -- How a "total" failure is made (idle | dead; the panel can change it, the config
    -- gives the starting value) and the real engine failure this script is holding,
    -- if any: an engine index, saved in the deck state file so that a reloaded script
    -- can find it and let it go (see reo_scenarios.release_dead).
    total_mode = "idle",
    dead_engine = nil,
    event = nil,            -- The card currently in play (scenario id, engine, ...)

    -- Stage 3: persistent deck state (survives across flights/sessions)
    deck = {},              -- Remaining timing cards, consumed from the end
    severity_deck = {},     -- Remaining severity cards, consumed from the end
    last_bucket = "none",   -- Previous flight's timing bucket (anti-repeat)
    last_severity = "none",
    flights_flown = 0,

    -- A card that was armed but never fired (the flight ended first, or a "late"
    -- card was scheduled past the end of your actual airborne time). It is held
    -- here and re-armed on the next flight instead of being silently spent —
    -- otherwise the deck's stated rates are a lie and long sessions drift clean.
    pending_bucket = "none",
    pending_severity = "none",

    -- Per-flight reset. sim/time/total_flight_time_sec restarts at zero whenever
    -- a new flight is loaded, so a decrease is our "new flight" signal.
    last_flight_time = 0,

    -- Set if the recorder ever throws. It is an observer: it is switched off for
    -- the rest of the session and the failure logic carries on without it.
    recorder_dead = false,
}

-- Seed the RNG so the failure pattern differs between sessions. The first few
-- draws after seeding correlate with the seed on some Lua builds, so burn them.
math.randomseed(os.time())
math.random(); math.random(); math.random()

-- =============================================================================
-- DATAREFS
-- =============================================================================
-- Bound here rather than in the modules: dataref() creates a global whichever
-- file calls it, so keeping them in one place makes the set obvious.
-- Number of engines on current aircraft
dataref("NUM_ENGINES", "sim/aircraft/engine/acf_num_engines", "readonly")
-- Total sim running time in seconds (monotonic source for our own clock)
dataref("SIM_TIME", "sim/time/total_running_time_sec", "readonly")
-- Sim pause state (1 = paused). Used so a coffee break does not burn the window.
dataref("SIM_PAUSED", "sim/time/paused", "readonly")
-- Ground contact (1 = any gear on the ground). Anchors the clock at liftoff.
dataref("ON_GROUND", "sim/flightmodel/failures/onground_any", "readonly")
-- Elapsed time of the current flight. Resets to zero on every new flight, which
-- is how we notice a reposition/reload and re-arm for the next one.
dataref("FLIGHT_TIME", "sim/time/total_flight_time_sec", "readonly")
-- Array of throttle settings (0.0 to 1.0) — actual engine throttle ratio (read-only)
THROTTLE_RATIO = dataref_table("sim/flightmodel/engine/ENGN_thro")
-- Writable throttle command when override is enabled
THROTTLE_RATIO_USE = dataref_table("sim/flightmodel/engine/ENGN_thro_use")
-- Pilot command (what your hardware/commands are asking for) per engine
COCKPIT_THROTTLE = dataref_table("sim/cockpit2/engine/actuators/throttle_ratio")
-- Override throttle control (1 = override active)
dataref("THROTTLE_OVERRIDE", "sim/operation/override/override_throttles", "writable")

-- Height above ground, metres. Drives the takeoff cards, so it belongs to the
-- failure logic rather than to the recorder's observer-only REC_* set. It is still
-- bound through pcall: if it ever cannot be, takeoff cards are simply left out of
-- the deck (the deck reads reo.height_available) and every other card works
-- exactly as before.
local height_available = pcall(dataref, "TAKEOFF_AGL_M", "sim/flightmodel/position/y_agl", "readonly")
if not height_available then
    logMsg("Random Engine Failure: could not bind sim/flightmodel/position/y_agl - takeoff cards disabled.")
end

-- Flight-path instruments for the recorder (reo_recorder.lua reads these REC_*
-- globals). Bound defensively, unlike the ones above: the recorder only observes,
-- so a dataref missing on some build must cost us the recorder and nothing else.
-- A bare dataref() failing at load time would get the whole script quarantined.
local recorder_bound = true

local function bind_scalar(name, path)
    local ok, err = pcall(dataref, name, path, "readonly")
    if not ok then
        recorder_bound = false
        logMsg("Random Engine Failure: could not bind " .. path .. " (" .. tostring(err) .. ")")
    end
end

local function bind_table(name, path)
    local ok, tbl = pcall(dataref_table, path)
    if ok and tbl ~= nil then
        _G[name] = tbl
    else
        recorder_bound = false
        logMsg("Random Engine Failure: could not bind " .. path .. " (" .. tostring(tbl) .. ")")
    end
end

bind_scalar("REC_HDG_MAG", "sim/flightmodel/position/mag_psi")
bind_scalar("REC_TRACK", "sim/flightmodel/position/hpath")
bind_scalar("REC_ELEV_M", "sim/flightmodel/position/elevation")
bind_scalar("REC_AGL_M", "sim/flightmodel/position/y_agl")
bind_scalar("REC_IAS", "sim/cockpit2/gauges/indicators/airspeed_kts_pilot")
bind_scalar("REC_VVI", "sim/flightmodel/position/vh_ind_fpm")
bind_scalar("REC_BANK", "sim/flightmodel/position/phi")
bind_scalar("REC_PITCH", "sim/flightmodel/position/theta")
bind_scalar("REC_SLIP", "sim/cockpit2/gauges/indicators/slip_deg")
bind_scalar("REC_YOKE_PITCH", "sim/cockpit2/controls/yoke_pitch_ratio")
bind_scalar("REC_YOKE_ROLL", "sim/cockpit2/controls/yoke_roll_ratio")
bind_scalar("REC_RUDDER", "sim/cockpit2/controls/yoke_heading_ratio")
bind_scalar("REC_AP_SERVOS", "sim/cockpit2/autopilot/servos_on")
bind_scalar("REC_CRASHED", "sim/flightmodel2/misc/has_crashed")
bind_scalar("REC_GEAR_DOWN", "sim/cockpit2/controls/gear_handle_down")
bind_scalar("REC_VYSE", "sim/aircraft/overflow/acf_Vyse")
bind_scalar("REC_VMCA", "sim/aircraft/overflow/acf_Vmca")
bind_table("REC_MIXTURE", "sim/cockpit2/engine/actuators/mixture_ratio")
bind_table("REC_PROP", "sim/cockpit2/engine/actuators/prop_ratio")
bind_table("REC_RUNNING", "sim/flightmodel/engine/ENGN_running")

-- An extra trace column, not part of the recorder proper: whether the failed engine's
-- prop is feathered (prop_mode 0). A missing dataref must cost only that column, so
-- it is bound apart from bind_table(), which would switch the whole recorder off.
do
    REC_PROP_MODE = nil -- never keep a table from an earlier load if it is missing now
    local ok, tbl = pcall(dataref_table, "sim/cockpit2/engine/actuators/prop_mode")
    if ok and tbl ~= nil then REC_PROP_MODE = tbl end
end

-- =============================================================================
-- MODULES
-- =============================================================================
-- FlyWithLua puts MODULES_DIRECTORY on package.path (Internals/FlyWithLua.ini),
-- so these resolve to <FlyWithLua>/Modules/<name>.lua. A missing module means
-- the deploy step was skipped, which is worth saying plainly rather than dying
-- with a bare stack trace.
local modules_ok = true

local function need(name)
    local ok, mod = pcall(require, name)
    if not ok or type(mod) ~= "table" then
        modules_ok = false
        logMsg("Random Engine Failure: FATAL — could not load module '" .. name ..
            "'. Run the deploy script so Modules/" .. name ..
            ".lua is installed, then reload. (" .. tostring(mod) .. ")")
        return nil
    end
    return mod
end

local util = need("reo_util")
local deck_mod = need("reo_deck")
local scenarios = need("reo_scenarios")
local history = need("reo_history")
local gui = need("reo_gui")

-- The recorder and debrief only observe; nothing the failure logic does depends
-- on them. So unlike the modules above, a missing file or a syntax error in one
-- of them is logged and the script flies on without it, rather than refusing to
-- arm. (require raises on a syntax error, which pcall catches.)
local function need_optional(name)
    local ok, mod = pcall(require, name)
    if not ok or type(mod) ~= "table" then
        logMsg("Random Engine Failure: optional module '" .. name ..
            "' not loaded - continuing without it. (" .. tostring(mod) .. ")")
        return nil
    end
    return mod
end

local recorder = need_optional("reo_recorder")
local debrief = need_optional("reo_debrief")

-- Helper: format an engines throttle snapshot like [1: 0.73, 2: 0.70]
local function throttle_snapshot()
    local parts = {}
    local n = math.max(0, NUM_ENGINES or 0)
    for i = 0, n - 1 do
        parts[#parts + 1] = string.format("%d: %.2f", i + 1, THROTTLE_RATIO[i] or -1)
    end
    return "[" .. table.concat(parts, ", ") .. "]"
end

-- The context every module shares. `actions` is filled in below, once the
-- functions it points at exist.
local reo = {
    cfg = cfg,
    state = state,
    util = util,
    deck = deck_mod,
    scenarios = scenarios,
    history = history,
    gui = gui,
    recorder = recorder,
    debrief = debrief,
    actions = {},
    throttle_snapshot = throttle_snapshot,
    height_available = height_available,
}

-- init() must run on every load, not just the first. require() caches modules in
-- package.loaded, so a cached module would otherwise keep pointing at the
-- previous load's state table while this file builds a fresh one. Re-binding on
-- init makes that harmless either way.
if modules_ok then
    deck_mod.init(reo)
    scenarios.init(reo)
    history.init(reo)
    gui.init(reo)
end

-- The observers are initialised separately, each isolated: if init throws, that
-- module is dropped and the rest carry on.
local function init_optional(name, mod)
    if mod == nil then return nil end
    local ok, err = pcall(mod.init, reo)
    if not ok then
        logMsg("Random Engine Failure: optional module '" .. name ..
            "' failed to initialise - continuing without it. (" .. tostring(err) .. ")")
        return nil
    end
    return mod
end

if modules_ok then
    recorder = init_optional("reo_recorder", recorder)
    debrief = init_optional("reo_debrief", debrief)
    reo.recorder = recorder
    reo.debrief = debrief
    if recorder and not recorder_bound then
        state.recorder_dead = true
        logMsg("Random Engine Failure: recorder disabled - a flight-data dataref could not be bound (see above).")
    end
end

-- Every call into the recorder goes through here. It is an observer, so if it
-- throws it is switched off for the session and the failure logic never sees the
-- error. If it had a failure recording open, that card's history row is still
-- written (without the numbers) rather than lost with the recorder.
local function recorder_call(fn_name, ...)
    if recorder == nil or state.recorder_dead or not cfg.recorder then return nil end
    local ok, result = pcall(recorder[fn_name], ...)
    if ok then return result end

    state.recorder_dead = true
    logMsg("Random Engine Failure: recorder switched off after an error (failure logic unaffected): " ..
        tostring(result))
    pcall(recorder.abort, "fault")
    -- `recording` is set when the recorder took over the row (see process_failure);
    -- it is checked on the event, not on failure_triggered, because Clear resets
    -- that flag before it re-arms.
    if state.event and state.event.recording and not state.event.recorded then
        history.record(state.event, "fired", { notes = "recorder fault - see Log.txt" })
    end
    return nil
end

-- Convenience: the scenario in play (only one exists today). Guards the empty
-- string and not just nil — a clean card's event carries scenario = "", which is
-- truthy in Lua and would slip straight past an `or` fallback, returning nil and
-- crashing the caller.
local function current_scenario()
    local id = state.event and state.event.scenario
    if id == nil or id == "" then id = "engine_out" end
    return scenarios.get(id)
end

-- =============================================================================
-- CONFIG FILE
-- =============================================================================

-- Reads an optional key=value config file (# comments allowed) placed next to
-- this script, e.g. <FlyWithLua>/Scripts/random_engine_out.cfg. Missing file or
-- keys simply fall back to the defaults above.
local function load_config()
    local dir = SCRIPT_DIRECTORY or ""
    local path = dir .. "random_engine_out.cfg"
    local f = io.open(path, "r")
    if not f then
        logMsg("Random Engine Failure: no config file at " .. path .. " — using defaults.")
        return
    end

    for raw in f:lines() do
        local line = util.trim(raw)
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.+)$")
            if k then
                k = string.lower(k)
                v = util.trim(v)
                if k == "enabled" then
                    cfg.enabled = util.parse_bool(v)
                elseif k == "session_minutes" then
                    cfg.session_minutes = tonumber(v) or cfg.session_minutes
                elseif k == "clean_flight_chance" then
                    cfg.clean_flight_chance = tonumber(v) or cfg.clean_flight_chance
                elseif k == "start_delay_minutes" then
                    cfg.start_delay_minutes = tonumber(v) or cfg.start_delay_minutes
                elseif k == "failure_deadline_minutes" then
                    cfg.failure_deadline_minutes = tonumber(v) or cfg.failure_deadline_minutes
                elseif k == "require_airborne" then
                    cfg.require_airborne = util.parse_bool(v)
                elseif k == "min_reduction" then
                    cfg.min_reduction = tonumber(v) or cfg.min_reduction
                elseif k == "max_reduction" then
                    cfg.max_reduction = tonumber(v) or cfg.max_reduction
                elseif k == "debug_reveal" then
                    cfg.debug_reveal = util.parse_bool(v)
                elseif k == "recorder" then
                    cfg.recorder = util.parse_bool(v)
                elseif k == "grade_window_seconds" then
                    cfg.grade_window_seconds = tonumber(v) or cfg.grade_window_seconds
                elseif k == "grade_hdg_band_deg" then
                    cfg.grade_hdg_band_deg = tonumber(v) or cfg.grade_hdg_band_deg
                elseif k == "grade_ias_band_kt" then
                    cfg.grade_ias_band_kt = tonumber(v) or cfg.grade_ias_band_kt
                elseif k == "takeoff_cards" then
                    cfg.takeoff_cards = util.parse_bool(v)
                elseif k == "takeoff_min_ft" then
                    cfg.takeoff_min_ft = tonumber(v) or cfg.takeoff_min_ft
                elseif k == "takeoff_split_ft" then
                    cfg.takeoff_split_ft = tonumber(v) or cfg.takeoff_split_ft
                elseif k == "takeoff_max_ft" then
                    cfg.takeoff_max_ft = tonumber(v) or cfg.takeoff_max_ft
                elseif k == "practice_focus" then
                    local id = string.lower(v)
                    if deck_mod.is_valid_focus(id) then
                        cfg.practice_focus = id
                    else
                        logMsg("Random Engine Failure: unknown practice_focus '" .. v .. "' - using 'any'.")
                    end
                elseif k == "practice_engine" then
                    local n = tonumber(v)
                    if n == nil and string.lower(v) == "random" then n = 0 end
                    if n ~= nil and n >= 0 and n == math.floor(n) then
                        cfg.practice_engine = n
                    else
                        logMsg("Random Engine Failure: unknown practice_engine '" .. v .. "' - using random.")
                    end
                elseif k == "practice_severity" then
                    local id = string.lower(v)
                    if deck_mod.is_valid_severity_pref(id) then
                        cfg.practice_severity = id
                    else
                        logMsg("Random Engine Failure: unknown practice_severity '" .. v .. "' - using 'any'.")
                    end
                elseif k == "total_failure_mode" then
                    local id = string.lower(v)
                    if deck_mod.is_valid_total_mode(id) then
                        cfg.total_failure_mode = id
                    else
                        logMsg("Random Engine Failure: unknown total_failure_mode '" .. v .. "' - using 'idle'.")
                    end
                elseif k == "min_wait_minutes" or k == "max_wait_minutes" then
                    -- Retired in favour of session_minutes + timing buckets.
                    logMsg("Random Engine Failure: config key '" .. k ..
                        "' is no longer used — see session_minutes / start_delay_minutes.")
                end
            end
        end
    end
    f:close()

    -- Sanity-clamp anything the user (or a launcher) may have written.
    cfg.session_minutes = math.max(1, cfg.session_minutes)
    cfg.clean_flight_chance = util.clamp(cfg.clean_flight_chance, 0.0, 0.8)
    cfg.start_delay_minutes = math.max(0, cfg.start_delay_minutes)
    cfg.failure_deadline_minutes = math.max(0, cfg.failure_deadline_minutes)
    cfg.min_reduction = util.clamp(cfg.min_reduction, 0.0, 1.0)
    cfg.max_reduction = util.clamp(cfg.max_reduction, cfg.min_reduction, 1.0)
    cfg.grade_window_seconds = util.clamp(cfg.grade_window_seconds, 20, 600)
    cfg.grade_hdg_band_deg = util.clamp(cfg.grade_hdg_band_deg, 2, 45)
    cfg.grade_ias_band_kt = util.clamp(cfg.grade_ias_band_kt, 1, 30)
    -- The two takeoff buckets tile [min, max] and meet at the split, so keep the
    -- three edges in order with room for each bucket to mean something.
    cfg.takeoff_min_ft = util.clamp(cfg.takeoff_min_ft, 10, 1000)
    cfg.takeoff_max_ft = util.clamp(cfg.takeoff_max_ft, cfg.takeoff_min_ft + 20, 2000)
    cfg.takeoff_split_ft = util.clamp(cfg.takeoff_split_ft, cfg.takeoff_min_ft + 10, cfg.takeoff_max_ft - 10)

    logMsg(string.format(
        "Random Engine Failure: takeoff cards=%s (%.0f / %.0f / %.0f ft AGL)%s",
        tostring(cfg.takeoff_cards), cfg.takeoff_min_ft, cfg.takeoff_split_ft, cfg.takeoff_max_ft,
        (cfg.takeoff_cards and cfg.start_delay_minutes > 0) and " - OFF while start_delay_minutes > 0" or ""))
    logMsg(string.format("Random Engine Failure: practice focus=%s, engine=%s, severity=%s | total failures=%s",
        cfg.practice_focus,
        cfg.practice_engine == 0 and "random" or string.format("%d", cfg.practice_engine),
        cfg.practice_severity, cfg.total_failure_mode))
    logMsg(string.format(
        "Random Engine Failure: recorder=%s, window=%.0fs, heading band=+/-%.0f deg, airspeed band=+/-%.0f kt",
        tostring(cfg.recorder), cfg.grade_window_seconds, cfg.grade_hdg_band_deg, cfg.grade_ias_band_kt))
    logMsg(string.format(
        "Random Engine Failure: config loaded from %s | enabled=%s, session=%.0fmin, clean_chance=%.0f%%, start_delay=%.1fmin, deadline=%.1fmin, require_airborne=%s, reduction=%.0f-%.0f%%",
        path, tostring(cfg.enabled), cfg.session_minutes, cfg.clean_flight_chance * 100,
        cfg.start_delay_minutes, cfg.failure_deadline_minutes, tostring(cfg.require_airborne),
        cfg.min_reduction * 100, cfg.max_reduction * 100))
end

-- =============================================================================
-- CORE LOGIC
-- =============================================================================

-- What the practice choices were, for the history row's notes, or nil when they are
-- all at their defaults. A practice card is not part of the deck's rotation, so
-- whatever reads the history later (the adaptive deck, statistics) has to be able
-- to tell it apart. The history schema is frozen, hence a note and not a column.
local function practice_tag()
    local parts = {}
    if state.card_origin == "custom" then
        parts[#parts + 1] = "practice=" .. state.focus
        if state.pref_severity ~= "any" then parts[#parts + 1] = "sev=" .. state.pref_severity end
    end
    -- Only a pin the aircraft can honour (the same test as engine_out.arm).
    if state.pref_engine ~= 0 and state.pref_engine <= (NUM_ENGINES or 1) then
        parts[#parts + 1] = "eng=" .. string.format("%d", state.pref_engine)
    end
    -- A real engine failure, as opposed to idle power. Set when the card fired, so
    -- it is on the fired row and never on a card that expired or was replaced.
    if state.event and state.event.dead then parts[#parts + 1] = "fail=dead" end
    if #parts == 0 then return nil end
    return table.concat(parts, "; ")
end

-- Draws this flight's scenario card and arms accordingly. Assumes engines are
-- present (caller checks). Returns true once armed (or deliberately clean).
function setup_random_failure()
    if (NUM_ENGINES or 0) < 1 then
        logMsg("Random Engine Failure: No engines detected — cannot schedule yet.")
        return false
    end

    -- Re-arming discards the card in play, so close any recording of it first —
    -- it writes that card's history row.
    recorder_call("abort", "rearmed")

    -- A real engine failure belongs to the card that caused it. Let it go before that
    -- card is replaced (Draw New Scenario Card, Clear), or it would outlive it with
    -- nothing left to release it. Also what a freshly reloaded script does at its
    -- first arming, to a failure the previous run left behind.
    scenarios.release_dead()

    -- Reset the flight clock and any previous failure.
    state.failure_triggered = false
    THROTTLE_OVERRIDE = 0
    state.clamp_logged = false
    state.flight_elapsed = 0
    state.last_tick = SIM_TIME
    state.airborne = not cfg.require_airborne
    state.liftoff_logged = false
    state.armed = false
    state.clean_flight = false
    state.target_elapsed = 0
    state.target_height_ft = nil
    state.have_ground = false
    state.last_height_ft = 0
    state.card_severity = "none"
    state.event = nil

    -- Baseline log of current state
    logMsg(string.format("Random Engine Failure: [%s] Initialized. Engines: %d, Throttles: %s",
        util.now_ts(), NUM_ENGINES or -1, throttle_snapshot()))

    -- Stage 3: the card decides everything about this flight. A card that was
    -- armed but never fired is re-armed first; only if there is none do we deal
    -- a new one. The card's identity (bucket + severity) carries over, but the
    -- exact second and the target engine are re-rolled — so a missed card comes
    -- back without becoming something you can memorise.
    --
    -- A takeoff card is measured from the ground the aircraft took off from, so
    -- it can only be dealt, or re-armed, with the wheels on the ground. Armed in
    -- the air ("Draw New Scenario Card" mid-flight, a flight loaded airborne) it
    -- would have no ground to measure from and could never fire; nor would a
    -- held-over one, which would then be re-armed unfired forever.
    local allow_height = deck_mod.takeoff_enabled() and (ON_GROUND or 1) ~= 0
    local clean_note = nil

    -- A practice choice (a focus, or a fixed severity) deals practice cards and
    -- leaves the saved decks, and any held-over card, exactly where they were.
    -- With everything at its default this is all skipped and the deck runs as it
    -- always has. A fault in the practice code falls back to the deck.
    local custom = deck_mod.practice_custom(state.focus, state.pref_severity)
    state.card_origin = custom and "custom" or "deck"

    local resumed = false
    if not custom and state.pending_bucket ~= "none" and state.pending_severity ~= "none" then
        if deck_mod.is_height_bucket(state.pending_bucket) and not allow_height then
            -- Put the held-over takeoff card back instead of spending it: it keeps
            -- its place in the deck for a ground start (or is dropped if takeoff
            -- cards have been switched off), and a fresh card is dealt now.
            deck_mod.return_pending_to_deck()
        else
            state.card_bucket = state.pending_bucket
            state.card_severity = state.pending_severity
            resumed = true
        end
    end
    if not resumed then
        local drawn
        if custom then
            local ok, card = pcall(deck_mod.draw_practice_card, state.focus, allow_height)
            if ok and card then
                drawn = card
            else
                logMsg("Random Engine Failure: practice card failed (" .. tostring(card) ..
                    ") - dealing from the deck instead.")
                custom = false
                state.card_origin = "deck"
            end
        end
        if not custom then
            drawn = deck_mod.draw_timing_card(allow_height)
            if drawn == nil then
                -- Nothing but takeoff cards left and none can be flown from here. A
                -- quiet flight; they stay in the deck.
                drawn = "clean"
                clean_note = "only takeoff cards were left and the aircraft was airborne"
            end
        end
        state.card_bucket = drawn
    end
    state.flights_flown = state.flights_flown + 1

    -- Open the training record for this card. It gets exactly one row, written
    -- when the card resolves: clean here, fired in process_failure, or expired
    -- if the flight ends with it still armed.
    state.event = history.new_event({ bucket = state.card_bucket })

    if state.card_bucket == "clean" then
        state.clean_flight = true
        state.last_bucket = state.card_bucket
        if state.card_origin == "deck" then
            state.pending_bucket = "none"
            state.pending_severity = "none"
        end
        local tag = practice_tag()
        local note = clean_note
        if tag then note = note and (note .. "; " .. tag) or tag end
        history.record(state.event, "clean", note and { notes = note } or nil)
        deck_mod.save_state()
        logMsg(string.format(
            "Random Engine Failure: [%s] Card drawn: CLEAN — no failure this flight (flight #%d, %d timing cards left).",
            util.now_ts(), state.flights_flown, #state.deck))
        return true
    end

    -- Severity comes from its own deck so the light/heavy/total mix stays even.
    if not resumed then
        if state.card_origin == "custom" then
            -- A practice card does not spend the severity deck either: it takes the
            -- fixed choice, or a random band that is not the last one.
            local ok, sev = pcall(deck_mod.draw_practice_severity, state.pref_severity)
            if ok and sev then
                state.card_severity = sev
            else
                logMsg("Random Engine Failure: practice severity failed (" .. tostring(sev) ..
                    ") - dealing from the deck instead.")
                state.card_severity = deck_mod.draw_severity_card()
            end
        else
            state.card_severity = deck_mod.draw_severity_card()
        end
    end

    -- The scenario picks the specifics: which engine, and exactly how much power
    -- it loses within the severity band.
    local scenario = scenarios.get("engine_out")
    state.event.scenario = scenario.id
    state.event.severity = state.card_severity
    scenario.arm(state.event)
    -- After the scenario has picked the engine: the recorder resolves reference
    -- speeds and starts its rolling pre-failure buffer for it.
    recorder_call("arm", state.event)

    -- When it fires. A takeoff card waits for the climb to reach a height drawn
    -- from its window; every other card waits for a point in the session's flying
    -- time. The quiet-time floor and the deadline backstop for those live in
    -- reo_deck.target_seconds, where the self-test can reach them.
    if deck_mod.is_height_bucket(state.card_bucket) then
        state.target_height_ft = deck_mod.pick_height_ft(state.card_bucket)
        state.event.target_height_ft = state.target_height_ft
    else
        state.target_elapsed = deck_mod.target_seconds(state.card_bucket)
        state.event.target_elapsed = state.target_elapsed
    end
    state.armed = true

    -- Hold the card until it actually fires (see process_failure). A practice card
    -- is not held over: it is not part of the deck's rotation, and an older
    -- held-over card from the deck must stay exactly as it is.
    if state.card_origin == "deck" then
        state.pending_bucket = state.card_bucket
        state.pending_severity = state.card_severity
    end
    state.last_bucket = state.card_bucket
    state.last_severity = state.card_severity
    deck_mod.save_state()

    local max_allowed = 1.0 - state.reduction_amount
    local fires
    if state.target_height_ft then
        fires = string.format("fires climbing through %.0f ft AGL", state.target_height_ft)
    else
        fires = string.format("fires at %.1f min of %s time", state.target_elapsed / 60,
            cfg.require_airborne and "AIRBORNE" or "armed")
    end
    logMsg(string.format(
        "Random Engine Failure: [%s] Card %s: %s/%s | engine=%d, %s, reduction=%.1f%%, max_allowed=%.2f | flight #%d, %d timing / %d severity cards left | snapshot=%s",
        util.now_ts(), resumed and "RE-ARMED (held over)" or "drawn",
        string.upper(state.card_bucket), string.upper(state.card_severity), state.target_engine + 1,
        fires, state.reduction_amount * 100, max_allowed, state.flights_flown,
        #state.deck, #state.severity_deck, throttle_snapshot()))
    return true
end

-- Deferred/retrying initializer. X-Plane may load this script before the
-- aircraft is fully initialized, so we keep checking (cheaply) until engines
-- appear, then schedule exactly once. Runs from do_sometimes.
function try_initialize()
    if not state.script_enabled then return end
    if state.initialized then return end
    if (NUM_ENGINES or 0) < 1 then return end -- retry next tick

    if setup_random_failure() then
        state.initialized = true
    end
end

-- Stage 1: accumulate our own flight clock at 1 Hz. Only advances while the sim
-- is unpaused and (optionally) the aircraft is airborne, so taxi time, startup
-- and water breaks never eat into the window. Rolling our own counter also
-- means we do not care whether total_running_time_sec ticks during a pause.
function update_flight_clock()
    local now = SIM_TIME or 0
    local delta = now - state.last_tick
    state.last_tick = now

    -- A new flight (reposition, restart, or loading a saved situation) sends the
    -- sim's flight timer backwards. Re-arm, so flight two gets its own card
    -- rather than inheriting a clock that already ran past the target — and so a
    -- card that did not fire on flight one is held over rather than lost.
    local ft = FLIGHT_TIME or 0
    if ft < state.last_flight_time - 2 then
        state.last_flight_time = ft
        if state.script_enabled then
            logMsg(string.format(
                "Random Engine Failure: [%s] New flight detected — re-arming for the next one.",
                util.now_ts()))
            -- A failure that fired but is still being recorded: close it now, so
            -- the half-measured event is written rather than lost.
            recorder_call("abort", "new_flight")
            -- The flight ended with a card still armed. Record that it never got
            -- the chance to fire: a run of these means the deadline is set wrong
            -- for how long you actually stay airborne. The card itself is still
            -- held over in the .state file, so nothing is lost from the deck.
            if state.armed and not state.failure_triggered then
                local notes
                if state.target_height_ft then
                    notes = string.format("takeoff card at %.0f ft AGL; never climbed through it (airborne %.1f min)",
                        state.target_height_ft, state.flight_elapsed / 60)
                else
                    notes = string.format("scheduled %.1f min; flight reached %.1f min",
                        state.target_elapsed / 60, state.flight_elapsed / 60)
                end
                local tag = practice_tag()
                if tag then notes = notes .. "; " .. tag end
                history.record(state.event, "expired", { notes = notes })
            end
            -- Disarm before releasing the trigger. process_failure() runs every
            -- frame and only checks `armed and not failure_triggered` against
            -- flight_elapsed >= target_elapsed — and after a flight whose card
            -- already fired, that comparison is still true. Leaving `armed` set
            -- here re-fired the failure on the next flight's ramp, seconds after
            -- loading, until try_initialize() got round to re-arming properly.
            state.armed = false
            state.clean_flight = false
            state.flight_elapsed = 0
            state.airborne = not cfg.require_airborne
            state.failure_triggered = false
            state.target_height_ft = nil
            state.have_ground = false
            state.last_height_ft = 0
            THROTTLE_OVERRIDE = 0
            scenarios.release_dead() -- a failure must not carry over into the new flight
            state.initialized = false -- try_initialize re-arms on its next tick
        end
        return
    end
    state.last_flight_time = ft

    if not state.script_enabled or not state.initialized then return end
    if (SIM_PAUSED or 0) ~= 0 then return end

    -- Latch airborne on first liftoff; it stays true for the rest of the flight
    -- so touch-and-goes keep accumulating time across circuits.
    if not state.airborne and (ON_GROUND or 1) == 0 then
        state.airborne = true
        if not state.liftoff_logged then
            state.liftoff_logged = true
            logMsg(string.format("Random Engine Failure: [%s] Airborne — flight clock started.",
                util.now_ts()))
        end
    end

    if not state.airborne then return end
    -- Guard against sim-time jumps (flight reload, teleport, time acceleration).
    if delta > 0 and delta < 5 then
        state.flight_elapsed = state.flight_elapsed + delta
    end
end

local FT_PER_M = 3.28084

-- Takeoff cards: true on the frame the aircraft climbs up through the card's
-- height above the ground it took off from. Runs every frame while one is armed,
-- which stays cheap: two dataref reads and a comparison.
--
-- It fires on a CROSSING, not on "height >= target". That is what keeps a
-- reposition or a teleport from firing it: an aircraft dropped 3000 ft up in one
-- frame is above the target but never crossed it (see deck.climbed_through), and
-- the card waits for the next takeoff instead.
local function height_trigger_due()
    if (ON_GROUND or 1) ~= 0 then
        -- Wheels down: this is the ground. Remember its height (y_agl is the
        -- reference point's height, not zero on a runway) and restart the climb.
        state.ground_agl_m = TAKEOFF_AGL_M or 0
        state.have_ground = true
        state.last_height_ft = 0
        return false
    end
    if not state.have_ground then return false end -- never saw the ground: nothing to measure from

    local now_ft = ((TAKEOFF_AGL_M or 0) - state.ground_agl_m) * FT_PER_M
    local prev_ft = state.last_height_ft
    state.last_height_ft = now_ft
    return deck_mod.climbed_through(prev_ft, now_ft, state.target_height_ft)
end

function process_failure()
    -- Deferred window teardown (see the Hide Window button). Cheap flag check,
    -- and it must run even when the script is disabled.
    gui.housekeeping()

    if not state.script_enabled then return end

    -- Only run if armed, not already triggered, and due: a takeoff card when the
    -- climb passes its height, any other card when the flight clock catches up.
    if state.armed and not state.failure_triggered then
        local due
        if state.target_height_ft ~= nil then
            due = height_trigger_due()
        else
            due = state.flight_elapsed >= state.target_elapsed
        end
        if due then
            state.failure_triggered = true
            current_scenario().fire(state.event)
            -- The card has now been played, so it is no longer held over. (A
            -- practice card never was, and must not clear an older card that the
            -- deck is still holding.)
            if state.card_origin == "deck" then
                state.pending_bucket = "none"
                state.pending_severity = "none"
            end
            local fired_extra = {
                fired_at_min = string.format("%.1f", state.flight_elapsed / 60),
                notes = practice_tag(), -- nil (so no key) unless practice choices are set
            }
            -- The recorder, when it is running, takes over this card's history
            -- row: it needs the next couple of minutes of flying before it can say
            -- how the response went, and writes the row when it has. If it is off
            -- or has failed, write the row now exactly as before.
            if recorder_call("begin", state.event, fired_extra) then
                state.event.recording = true
            else
                history.record(state.event, "fired", fired_extra)
            end
            deck_mod.save_state()
            local max_allowed = 1.0 - state.reduction_amount
            local curr = THROTTLE_RATIO[state.target_engine] or -1
            local at_height = state.target_height_ft
                and string.format(" at %.0f ft AGL", state.last_height_ft) or ""
            logMsg(string.format("Random Engine Failure: [%s] FAILURE TRIGGERED on engine %d after %.1f min of flight%s | card=%s/%s | reduction=%.1f%% | max_allowed=%.2f | curr_throttle=%.2f | snapshot=%s | override=1",
                util.now_ts(), state.target_engine + 1, state.flight_elapsed / 60, at_height,
                state.card_bucket, state.card_severity,
                state.reduction_amount * 100, max_allowed, curr, throttle_snapshot()))
        end
    end

    -- If failure is active, let the scenario hold it there.
    if state.failure_triggered then
        local scenario = current_scenario()
        if scenario.enforce then scenario.enforce(state.event) end
    end
end

-- =============================================================================
-- ACTIONS (what the GUI buttons do)
-- =============================================================================

-- Turns the failure logic off and releases any active override.
local function disable_script()
    recorder_call("abort", "disabled")
    state.script_enabled = false
    state.failure_triggered = false
    state.armed = false
    current_scenario().clear(state.event)
    logMsg("Random Engine Failure: disabled (normal flight — no failure will occur).")
end

-- Turns the logic back on and forces a fresh draw on the next tick.
local function enable_script()
    state.script_enabled = true
    state.initialized = false
    logMsg("Random Engine Failure: enabled — will draw a scenario card once engines are detected.")
end

reo.actions.disable = disable_script
reo.actions.enable = enable_script

reo.actions.draw_new = function()
    deck_mod.return_pending_to_deck()
    enable_script()
    setup_random_failure()
    state.initialized = true
end

reo.actions.clear = function()
    state.failure_triggered = false
    current_scenario().clear(state.event)
    setup_random_failure()
    state.initialized = true
end

-- The panel's practice choices. They take effect at once: a card that has not
-- fired is replaced, so what you picked is what you get next rather than what you
-- were already dealt. A failure that is already running is left alone, and the
-- choice applies to the next card.
reo.actions.set_practice = function(focus, engine, severity)
    if not deck_mod.is_valid_focus(focus) or not deck_mod.is_valid_severity_pref(severity) then
        return
    end
    engine = tonumber(engine) or 0
    if engine ~= math.floor(engine) or engine < 0 or engine > math.max(0, NUM_ENGINES or 0) then
        engine = 0
    end
    if focus == state.focus and engine == state.pref_engine and severity == state.pref_severity then
        return
    end

    state.focus, state.pref_engine, state.pref_severity = focus, engine, severity
    logMsg(string.format("Random Engine Failure: practice choices now focus=%s, engine=%s, severity=%s",
        focus, engine == 0 and "random" or string.format("%d", engine), severity))

    if state.script_enabled and state.initialized and not state.failure_triggered then
        reo.actions.draw_new()
    end
end

-- How a "total" failure is made: "idle" (throttle held at idle power) or "dead" (a
-- real engine failure). Read when the card fires, so there is nothing to re-deal and
-- it applies to a card that is already armed. A failure already running keeps the
-- kind it started as.
reo.actions.set_total_mode = function(mode)
    if not deck_mod.is_valid_total_mode(mode) or mode == state.total_mode then return end
    state.total_mode = mode
    logMsg("Random Engine Failure: total failures are now " .. mode ..
        (mode == "dead" and " (a real engine failure; it stays dead until cleared and you restart it)." or "."))
end

-- =============================================================================
-- GLOBAL SHIMS
-- =============================================================================
-- FlyWithLua resolves callbacks from strings against globals, so these names
-- must exist in _G even though the implementations live in modules.

-- Nil-guarded: the macro below is registered before we know whether the modules
-- loaded, so clicking it with a broken install should log, not throw.

function engine_failure_gui(wnd, x, y)
    if gui then gui.build(wnd, x, y) end
end

function open_settings_window()
    if gui then gui.open() end
end

function close_settings_window()
    if gui then gui.close() end
end

-- Debrief window: same pattern as the settings window, nil-guarded because the
-- debrief is an optional module.
function engine_debrief_gui(wnd, x, y)
    if debrief then debrief.build(wnd, x, y) end
end

function on_debrief_window_closed(wnd)
    if debrief then debrief.on_closed(wnd) end
end

-- Per-frame recorder tick. A separate callback from process_failure() on
-- purpose: nothing the recorder does can then sit in the failure path.
function recorder_frame()
    recorder_call("frame")
end

function on_settings_window_closed(wnd)
    if gui then gui.on_closed(wnd) end
end

-- Draw status on screen if debugging or desired
function draw_failure_status()
    if state.failure_triggered then
        draw_string(20, 40, "ENGINE FAILURE ACTIVE: ENGINE " .. (state.target_engine + 1), "red")
    end
end

-- Menu entry to bring the window back after hiding it.
add_macro("Random Engine Failure Settings", "open_settings_window()", "close_settings_window()", "activate")

-- =============================================================================
-- FLYWITHLUA HOOKS
-- =============================================================================

if not modules_ok then
    logMsg("Random Engine Failure: modules missing — logic NOT registered, normal flight only.")
    return
end

-- Load config and persistent deck state, then set the effective enable state.
load_config()
deck_mod.load_state()
state.script_enabled = cfg.enabled
state.focus = cfg.practice_focus
state.pref_engine = cfg.practice_engine
state.pref_severity = cfg.practice_severity
state.total_mode = cfg.total_failure_mode

-- A real engine failure left behind by a previous run (a script reload, or X-Plane
-- quitting mid-failure) is let go straight away, whether or not the script is enabled
-- this time. Waiting for the first arming would leave it held under a script that never
-- arms (enabled = false). Does nothing when the state file records none.
scenarios.release_dead()
if not state.script_enabled then
    logMsg("Random Engine Failure: disabled by config (enabled=false) — normal flight.")
end

-- Deferred init: keep checking for engines until we can draw a card (retries).
do_sometimes("try_initialize()")

-- Flight clock: once per second is plenty and keeps the per-frame path cheap.
do_often("update_flight_clock()")

-- Every frame loop
do_every_frame("process_failure()")
do_every_frame("recorder_frame()")

do_every_draw("draw_failure_status()")

-- Open the settings window on load, so there is always a visible indication of
-- whether the script is armed. Hide it from the FlyWithLua macro menu.
open_settings_window()
