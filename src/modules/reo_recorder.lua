-- reo_recorder.lua — records how you flew a failure, and measures it.
--
-- While a card is armed this keeps a rolling ~20 s of flight data. When the
-- failure fires it freezes that history, keeps sampling for grade_window_seconds
-- (default 120), then turns the trace into numbers for the history CSV and a
-- graphable result for the debrief window (reo_debrief.lua).
--
-- WHAT IS MEASURED
--   hdg_dev      worst heading excursion from the heading you were on when the
--                failure hit (wrap-safe; not scored if you were turning)
--   reaction_s   first meaningful control or lever input after the failure
--   correct_engine  which engine's mixture you cut first (twins only)
--   ias_min / ias_in_band_pct / ias_target   airspeed against Vyse (twins) or
--                best glide (singles) — left blank when the aircraft declares none
--   max_bank, max_slip, alt_loss_ft, ap_pct
-- Standards (the heading and airspeed bands) are config, and verdicts are
-- derived at view time from the raw numbers, so changing a band never leaves
-- stale grades in old history rows.
--
-- ISOLATION — read before editing
-- The throttle override is flight-proven; this module is an observer. main.lua
-- calls it only through pcall, and a fault here disables the recorder alone.
-- Never let it write to a failure dataref or to `state`.
--
-- DATAREFS are bound as REC_* globals in main.lua (the project convention: one
-- place that shows the whole set). The pure functions below touch no globals, so
-- reo_selftest.lua can exercise them without a sim.

local M = {}

local reo, cfg, state, util

-- Measurement mechanics — not standards. The pass bands live in cfg.
local SAMPLE_DT = 0.25           -- seconds between samples (4 Hz)
local PRE_SECONDS = 20           -- pre-failure history kept in the ring
local MAX_JUMP = 5               -- sim-time deltas above this are discarded (reload, teleport)
local TURN_CHECK_SECONDS = 6     -- look-back used to decide "was turning"
local TURN_LIMIT_DEG = 10        -- heading change over that look-back that counts as turning
local INPUT_AXIS = 0.10          -- yoke/rudder change (fraction of travel) that counts as an input
local INPUT_LEVER = 0.05         -- throttle/mixture/prop lever change that counts as an input
local MIXTURE_CUT = 0.15         -- mixture lever below this = engine cut
local PROP_MOVED = 0.20          -- prop lever change that counts as "moved"
-- X-Plane pulls the prop handle of an engine it has just failed (seen 2026-11-27; see detect()).
local PROP_SETTLE_S = 1.0        -- seconds in which that is not credited to the pilot
local AP_FLOWN_PCT = 50          -- autopilot share of the window above which the event is not graded
local GROUND_END_SECONDS = 3     -- continuous ground contact that ends the window (touchdown)
local FT_PER_M = 3.28084
local TRACE_FILE = "random_engine_out.lasttrace.csv"

local clk = 0                    -- recorder clock: accumulated unpaused seconds
local last_sim = nil             -- previous SIM_TIME sample
local ring = {}                  -- pre-failure samples, oldest first
local session = nil              -- the active recording, if any
local last_result = nil          -- the most recently finished recording
local ref_speed = { target = nil, source = nil, vmca = nil }
local acf_cache = {}

local function cfgv(name, default)
    local v = cfg and cfg[name]
    if v == nil then return default end
    return v
end

-- =============================================================================
-- PURE FUNCTIONS (no globals, no I/O)
-- =============================================================================

-- Signed shortest angular difference, in (-180, 180]. Lua's % takes the sign of
-- the divisor, so negative inputs wrap correctly.
function M.wrap180(d)
    d = d % 360
    if d > 180 then d = d - 360 end
    return d
end

-- The heading you were on when the failure hit, and whether it was steady.
-- `samples` is ordered by `rel` (seconds relative to the failure; <= 0 is before).
-- Returns heading, valid. valid is false if the heading moved more than
-- TURN_LIMIT_DEG in the look-back — you were turning, so "deviation from the
-- reference" would be meaningless and is not scored.
function M.reference_heading(samples)
    local ref
    for i = #samples, 1, -1 do
        if samples[i].rel <= 0 then
            ref = samples[i]
            break
        end
    end
    if not ref then return nil, false end

    local valid = true
    for i = 1, #samples do
        local s = samples[i]
        if s.rel <= 0 and s.rel >= -TURN_CHECK_SECONDS then
            if math.abs(M.wrap180(s.hdg - ref.hdg)) > TURN_LIMIT_DEG then
                valid = false
                break
            end
        end
    end
    return ref.hdg, valid
end

-- Turns a trace into numbers. params: hdg_band (deg), ias_band (kt), ias_target
-- (kt or nil). Only samples at or after the failure (rel >= 0) are scored; the
-- earlier ones exist for the reference heading and for the graph.
function M.compute_metrics(samples, params)
    params = params or {}
    local band = params.hdg_band or 10
    local ias_band = params.ias_band or 5

    local m = { n = 0 }
    local ref_hdg, ref_valid = M.reference_heading(samples)
    m.ref_hdg = ref_hdg
    m.hdg_valid = ref_valid

    local post = {}
    for i = 1, #samples do
        if samples[i].rel >= 0 then post[#post + 1] = samples[i] end
    end
    m.n = #post
    if #post == 0 then return m end
    m.duration = post[#post].rel

    -- Heading: worst excursion, mean excursion, and when it last left the band.
    if ref_hdg and ref_valid then
        local sum, worst, last_out = 0, 0, nil
        for i = 1, #post do
            local dev = math.abs(M.wrap180(post[i].hdg - ref_hdg))
            sum = sum + dev
            if dev > worst then worst = dev end
            if dev > band then last_out = post[i].rel end
        end
        m.hdg_dev_max = worst
        m.hdg_dev_avg = sum / #post
        local final = math.abs(M.wrap180(post[#post].hdg - ref_hdg))
        m.hdg_settled = (final <= band)
        if m.hdg_settled then
            m.hdg_settle_s = last_out or 0
        end
    end

    -- Altitude, speed, bank, ball, autopilot.
    local alt_ref = post[1].alt
    local min_alt, min_ias = post[1].alt, post[1].ias
    local max_bank, max_slip, ap_n = 0, 0, 0
    for i = 1, #post do
        local s = post[i]
        if s.alt < min_alt then min_alt = s.alt end
        if s.ias < min_ias then min_ias = s.ias end
        local b = math.abs(s.bank)
        if b > max_bank then max_bank = b end
        local sl = math.abs(s.slip)
        if sl > max_slip then max_slip = sl end
        if (s.ap or 0) ~= 0 then ap_n = ap_n + 1 end
    end
    m.alt_loss_ft = math.max(0, alt_ref - min_alt)
    m.ias_min = min_ias
    m.max_bank = max_bank
    m.max_slip = max_slip
    m.ap_pct = (ap_n / #post) * 100

    -- Airspeed discipline: measured from the moment you first reach the band, so
    -- the unavoidable transient (slowing from cruise, accelerating after
    -- rotation) is not counted against you. ias_reach_s says how long that took.
    local target = params.ias_target
    if target and target > 0 then
        m.ias_target = target
        local start
        for i = 1, #post do
            if math.abs(post[i].ias - target) <= ias_band then
                start = i
                break
            end
        end
        if start then
            local inside, total = 0, 0
            for i = start, #post do
                total = total + 1
                if math.abs(post[i].ias - target) <= ias_band then inside = inside + 1 end
            end
            m.ias_in_band_pct = (inside / total) * 100
            m.ias_reach_s = post[start].rel
        end
    end

    return m
end

-- =============================================================================
-- AIRCRAFT FILE LOOKUP
-- =============================================================================
-- X-Plane exposes Vyse and Vmca as datarefs but not best glide, Vx or Vy; those
-- exist only in the .acf, which is plain text. Read once per aircraft, at arming
-- time, so the ~1 MB scan never lands in the middle of an emergency.

local function acf_path()
    local dir = AIRCRAFT_PATH or ""
    local name = AIRCRAFT_FILENAME or ""
    -- Depending on the build, AIRCRAFT_PATH is either the folder or the file.
    if dir:lower():sub(-4) == ".acf" then return dir end
    if name == "" then return nil end
    local last = dir:sub(-1)
    if dir ~= "" and last ~= "/" and last ~= "\\" then dir = dir .. "/" end
    return dir .. name
end

local function acf_number(key)
    local path = acf_path()
    if not path then return nil end
    local ck = path .. "|" .. key
    if acf_cache[ck] ~= nil then return acf_cache[ck] or nil end

    local value = false -- false = looked, not found (so we never rescan)
    local f = io.open(path, "r")
    if f then
        local pattern = "^P acf/" .. key .. "%s+(%S+)"
        for line in f:lines() do
            local v = line:match(pattern)
            if v then
                value = tonumber(v) or false
                break
            end
        end
        f:close()
    end
    acf_cache[ck] = value
    return value or nil
end

-- Reference speeds for this aircraft, or nothing. A speed the aircraft does not
-- declare is left unset and the speed metrics stay blank: a grade computed
-- against an invented target is worse than no grade.
function M.arm(ev)
    ring = {}
    ref_speed = { target = nil, source = nil, vmca = nil }

    local function plausible(v) return v ~= nil and v >= 30 and v <= 400 end

    if (NUM_ENGINES or 0) > 1 then
        local vyse = REC_VYSE or 0
        if not plausible(vyse) then vyse = acf_number("_Vyse_kts") end
        if plausible(vyse) then
            ref_speed.target, ref_speed.source = vyse, "Vyse"
        end
        local vmca = REC_VMCA or 0
        if not plausible(vmca) then vmca = acf_number("_Vmca_kts") end
        if plausible(vmca) then ref_speed.vmca = vmca end
    else
        local vbg = acf_number("_Vbg_kts")
        if plausible(vbg) then
            ref_speed.target, ref_speed.source = vbg, "best glide"
        end
    end
end

-- =============================================================================
-- SAMPLING
-- =============================================================================

-- Failed engine's levers, and the lowest of the others. "Good engines" are
-- summarised by their minimum so a mixture pulled on the wrong engine shows up
-- as one number in the trace.
local function engine_summary(fe)
    local n = math.max(0, NUM_ENGINES or 0)
    local mf, pf, rf, mg, pg, pm
    for i = 0, n - 1 do
        local mix = REC_MIXTURE[i] or 0
        local prop = REC_PROP[i] or 0
        if i == fe then
            mf, pf, rf = mix, prop, REC_RUNNING[i] or 0
            -- prop_mode: 0 = feathered, 1 = normal. Nil if that dataref is not there.
            pm = REC_PROP_MODE and REC_PROP_MODE[i] or nil
        else
            if mg == nil or mix < mg then mg = mix end
            if pg == nil or prop < pg then pg = prop end
        end
    end
    return mf, pf, rf, mg, pg, pm
end

local function take_sample()
    local mf, pf, rf, mg, pg, pm = engine_summary(state.target_engine)
    return {
        t = clk,
        hdg = REC_HDG_MAG or 0,
        trk = REC_TRACK or 0,
        ias = REC_IAS or 0,
        alt = (REC_ELEV_M or 0) * FT_PER_M,
        agl = (REC_AGL_M or 0) * FT_PER_M,
        vvi = REC_VVI or 0,
        bank = REC_BANK or 0,
        pitch = REC_PITCH or 0,
        slip = REC_SLIP or 0,
        yp = REC_YOKE_PITCH or 0,
        yr = REC_YOKE_ROLL or 0,
        rud = REC_RUDDER or 0,
        ap = REC_AP_SERVOS or 0,
        gnd = ON_GROUND or 0,
        mf = mf, pf = pf, rf = rf, mg = mg, pg = pg, pm = pm,
    }
end

local function ring_push(s)
    ring[#ring + 1] = s
    local limit = math.floor(PRE_SECONDS / SAMPLE_DT) + 1
    if #ring > limit then table.remove(ring, 1) end
end

-- =============================================================================
-- EVENT DETECTION
-- =============================================================================

local function add_event(s, rel, kind, engine, detail)
    s.events[#s.events + 1] = { t = rel, kind = kind, engine = engine, detail = detail }
end

-- Compares live control positions against what they were the instant the
-- failure fired, so a pilot already holding an input is not credited for it.
local function detect(s, smp, rel)
    local b = s.base
    local n = math.max(0, NUM_ENGINES or 0)

    -- X-Plane pulls the prop handle of an engine it has just failed: seen 2026-11-27,
    -- 0.14 -> 0.00 in the very sample where the engine stopped, with the pilot's hands
    -- still on nothing. That is the sim's doing, so while the failed engine is stopped
    -- and the failure is under a second old the baseline FOLLOWS the handle instead of
    -- crediting the move as the pilot's reaction. A move after that still counts, and
    -- so does one on an engine that kept running (an idle-power failure).
    if rel <= PROP_SETTLE_S and s.fe ~= nil and (REC_RUNNING[s.fe] or 1) == 0 then
        b.prop[s.fe] = REC_PROP[s.fe] or b.prop[s.fe]
    end

    if not s.rudder_t and math.abs(smp.rud - b.rud) > INPUT_AXIS then
        s.rudder_t = rel
    end

    if not s.reaction_t then
        local what
        if math.abs(smp.rud - b.rud) > INPUT_AXIS then
            what = "rudder"
        elseif math.abs(smp.yr - b.yr) > INPUT_AXIS then
            what = "aileron"
        elseif math.abs(smp.yp - b.yp) > INPUT_AXIS then
            what = "elevator"
        else
            for i = 0, n - 1 do
                if math.abs((COCKPIT_THROTTLE[i] or 0) - b.thr[i]) > INPUT_LEVER then
                    what = "throttle " .. (i + 1)
                    break
                elseif math.abs((REC_MIXTURE[i] or 0) - b.mix[i]) > INPUT_LEVER then
                    what = "mixture " .. (i + 1)
                    break
                elseif math.abs((REC_PROP[i] or 0) - b.prop[i]) > INPUT_LEVER then
                    what = "prop " .. (i + 1)
                    break
                end
            end
        end
        if what then
            s.reaction_t = rel
            s.first_action = what
            add_event(s, rel, "first_input", nil, what)
        end
    end

    for i = 0, n - 1 do
        local mix = REC_MIXTURE[i] or 0
        if not s.cut[i] and b.mix[i] >= MIXTURE_CUT and mix < MIXTURE_CUT then
            s.cut[i] = rel
            add_event(s, rel, "mixture_cut", i)
            if s.cut_engine == nil then s.cut_engine = i end
        end
        if not s.prop_moved[i] and math.abs((REC_PROP[i] or 0) - b.prop[i]) > PROP_MOVED then
            s.prop_moved[i] = rel
            add_event(s, rel, "prop_moved", i)
        end
    end

    if not s.gear_up_t and b.gear ~= 0 and (REC_GEAR_DOWN or 1) == 0 then
        s.gear_up_t = rel
        add_event(s, rel, "gear_up", nil)
    end
end

-- =============================================================================
-- TRACE FILE
-- =============================================================================

local TRACE_HEADER = "t_s,hdg_deg,hdg_dev_deg,track_deg,ias_kt,alt_ft,agl_ft,vvi_fpm," ..
    "bank_deg,pitch_deg,slip_deg,yoke_pitch,yoke_roll,rudder," ..
    "mix_failed,mix_good_min,prop_failed,prop_good_min,running_failed,propmode_failed"

local function cell(v, fmt)
    if v == nil then return "" end
    return string.format(fmt, v)
end

-- One file, overwritten per event: a rolling "last event" you can open in Excel.
-- The per-event numbers live in the history CSV; this is only the raw trace.
local function write_trace(samples, ref_hdg)
    local path = (SCRIPT_DIRECTORY or "") .. TRACE_FILE
    local f = io.open(path, "w")
    if not f then
        logMsg("Random Engine Failure: WARNING could not write trace file at " .. path)
        return nil
    end
    f:write(TRACE_HEADER .. "\n")
    for i = 1, #samples do
        local s = samples[i]
        local dev = nil
        if ref_hdg then dev = M.wrap180(s.hdg - ref_hdg) end
        f:write(table.concat({
            cell(s.rel, "%.2f"), cell(s.hdg, "%.1f"), cell(dev, "%.1f"), cell(s.trk, "%.1f"),
            cell(s.ias, "%.1f"), cell(s.alt, "%.0f"), cell(s.agl, "%.0f"), cell(s.vvi, "%.0f"),
            cell(s.bank, "%.1f"), cell(s.pitch, "%.1f"), cell(s.slip, "%.2f"),
            cell(s.yp, "%.2f"), cell(s.yr, "%.2f"), cell(s.rud, "%.2f"),
            cell(s.mf, "%.2f"), cell(s.mg, "%.2f"), cell(s.pf, "%.2f"), cell(s.pg, "%.2f"),
            cell(s.rf, "%.0f"), cell(s.pm, "%.0f"),
        }, ",") .. "\n")
    end
    f:close()
    return path
end

-- =============================================================================
-- FINISHING
-- =============================================================================

local function one_dp(v)
    if v == nil then return nil end
    return string.format("%.1f", v)
end

local function zero_dp(v)
    if v == nil then return nil end
    return string.format("%.0f", v)
end

local function build_notes(s, m, reason)
    local parts = {}
    if m.ref_hdg then parts[#parts + 1] = string.format("ref_hdg=%.0f", m.ref_hdg) end
    if m.hdg_valid == false then
        parts[#parts + 1] = "hdg=turning"
    elseif m.hdg_dev_avg then
        parts[#parts + 1] = string.format("hdg_avg=%.1f", m.hdg_dev_avg)
        if m.hdg_settle_s then
            parts[#parts + 1] = string.format("settle_s=%.1f", m.hdg_settle_s)
        else
            parts[#parts + 1] = "settle_s=never"
        end
    end
    if s.rudder_t then parts[#parts + 1] = string.format("rudder_s=%.1f", s.rudder_t) end
    if s.first_action then parts[#parts + 1] = "first=" .. s.first_action end
    if s.cut_engine ~= nil then
        parts[#parts + 1] = string.format("cut=eng%d@%.1fs", s.cut_engine + 1, s.cut[s.cut_engine])
    end
    parts[#parts + 1] = "ended=" .. reason
    parts[#parts + 1] = string.format("window=%.0fs", m.duration or 0)
    if s.trace_path then parts[#parts + 1] = "trace=" .. TRACE_FILE end
    return table.concat(parts, "; ")
end

-- main.lua may hand over a note of its own (which practice choices dealt the card);
-- it goes ahead of the recorder's.
local function join_notes(first, second)
    if first == nil or first == "" then return second end
    return first .. "; " .. second
end

-- Closes the recording, scores it and writes the one history row for the card.
-- The row is ALWAYS written, even if scoring or the trace file fails: losing the
-- record of a fired failure is worse than losing its numbers.
local function finish(reason)
    local s = session
    session = nil
    if not s then return end

    local params = {
        hdg_band = cfgv("grade_hdg_band_deg", 10),
        ias_band = cfgv("grade_ias_band_kt", 5),
        ias_target = ref_speed.target,
    }
    local scored, m = pcall(M.compute_metrics, s.samples, params)
    if not scored then
        logMsg("Random Engine Failure: recorder could not score the event: " .. tostring(m))
        m = nil
    end

    local extra = s.extra or {}
    local outcome = "fired"
    local correct = nil
    if (NUM_ENGINES or 0) > 1 and s.cut_engine ~= nil then
        correct = (s.cut_engine == s.fe)
    end

    if m and m.n >= 2 then
        local traced, path = pcall(write_trace, s.samples, m.hdg_valid and m.ref_hdg or nil)
        if traced then s.trace_path = path end

        extra.reaction_s = one_dp(s.reaction_t)
        if correct ~= nil then extra.correct_engine = correct and 1 or 0 end
        extra.ias_target = zero_dp(m.ias_target)
        extra.ias_min = zero_dp(m.ias_min)
        extra.ias_in_band_pct = zero_dp(m.ias_in_band_pct)
        extra.max_bank = one_dp(m.max_bank)
        extra.max_slip = one_dp(m.max_slip)
        extra.alt_loss_ft = zero_dp(m.alt_loss_ft)
        extra.hdg_dev = one_dp(m.hdg_dev_max)
        extra.ap_pct = zero_dp(m.ap_pct)

        -- An autopilot-flown event measures the autopilot, not you. It is kept
        -- (the card was played) but marked so nothing grades or adapts on it.
        if m.ap_pct >= AP_FLOWN_PCT then
            outcome = "ap_flown"
            extra.grade = "unscored"
        else
            extra.grade = "scored"
        end
        extra.notes = join_notes(extra.notes, build_notes(s, m, reason))
    else
        extra.grade = "unscored"
        extra.notes = join_notes(extra.notes, "recorder: window too short to score (ended=" .. reason .. ")")
    end

    last_result = {
        ev = s.ev,
        samples = s.samples,
        events = s.events,
        metrics = m,
        reason = reason,
        outcome = outcome,
        failed_engine = s.fe,
        engines = NUM_ENGINES or 0,
        reaction_t = s.reaction_t,
        rudder_t = s.rudder_t,
        first_action = s.first_action,
        cut_engine = s.cut_engine,
        correct_engine = correct,
        ref_speed_source = ref_speed.source,
        vmca = ref_speed.vmca,
        params = params,
        trace_path = s.trace_path,
    }

    reo.history.record(s.ev, outcome, extra)
    logMsg(string.format(
        "Random Engine Failure: recorder finished (%s) | %d samples | outcome=%s",
        reason, #s.samples, outcome))
end

local function step_session()
    local s = session
    local rel = clk - s.t0
    local smp = take_sample()
    smp.rel = rel
    s.samples[#s.samples + 1] = smp
    detect(s, smp, rel)

    if (REC_CRASHED or 0) ~= 0 then
        finish("crashed")
        return
    end

    -- Touchdown ends the window, but only once the aircraft has been airborne
    -- since the failure, so a bench test on the ramp still records in full.
    if smp.gnd == 0 then
        s.seen_air = true
        s.ground_since = nil
    elseif s.seen_air then
        if not s.ground_since then
            s.ground_since = rel
            add_event(s, rel, "touchdown", nil)
        end
        if rel - s.ground_since >= GROUND_END_SECONDS then
            finish("touchdown")
            return
        end
    end

    if rel >= cfgv("grade_window_seconds", 120) then
        finish("complete")
    end
end

-- =============================================================================
-- PUBLIC API (called from main.lua, always through pcall)
-- =============================================================================

-- Per-frame. Cheap: one comparison per frame, a sample at 4 Hz.
function M.frame()
    local now = SIM_TIME or 0
    if last_sim == nil then
        last_sim = now
        return
    end
    local delta = now - last_sim
    if delta < 0 then
        last_sim = now
        return
    end
    if delta < SAMPLE_DT then return end
    last_sim = now
    if (SIM_PAUSED or 0) ~= 0 then return end
    if delta > MAX_JUMP then return end
    clk = clk + delta

    if session then
        step_session()
    elseif state.armed and not state.failure_triggered
        and state.script_enabled and state.initialized then
        ring_push(take_sample())
    elseif #ring > 0 then
        ring = {}
    end
end

-- Called at the moment the failure fires. Returns true if recording started; the
-- recorder then owns the history row. `extra` carries fired_at_min.
function M.begin(ev, extra)
    if session then finish("superseded") end

    local smp = take_sample()
    smp.rel = 0
    local s = {
        ev = ev,
        extra = extra or {},
        t0 = clk,
        fe = state.target_engine,
        samples = {},
        events = {},
        cut = {},
        prop_moved = {},
        base = {
            rud = smp.rud, yr = smp.yr, yp = smp.yp,
            gear = REC_GEAR_DOWN or 0,
            thr = {}, mix = {}, prop = {},
        },
        seen_air = (smp.gnd == 0),
    }
    for i = 0, math.max(0, NUM_ENGINES or 0) - 1 do
        s.base.thr[i] = COCKPIT_THROTTLE[i] or 0
        s.base.mix[i] = REC_MIXTURE[i] or 0
        s.base.prop[i] = REC_PROP[i] or 0
    end
    for i = 1, #ring do
        local r = ring[i]
        r.rel = r.t - clk
        s.samples[#s.samples + 1] = r
    end
    s.samples[#s.samples + 1] = smp
    ring = {}
    session = s

    logMsg(string.format(
        "Random Engine Failure: recorder started | %d pre-failure samples | window %.0f s | reference speed %s",
        #s.samples - 1, cfgv("grade_window_seconds", 120),
        ref_speed.target and string.format("%s %.0f kt", ref_speed.source, ref_speed.target) or "none"))
    return true
end

-- Ends any active recording early, writing whatever has been captured. Called
-- whenever the failure is cleared, re-armed, disabled or a new flight begins.
function M.abort(reason)
    if session then finish(reason or "aborted") end
end

function M.is_active()
    return session ~= nil
end

function M.status_text()
    if session then
        return string.format("Recording your response... %.0f / %.0f s",
            clk - session.t0, cfgv("grade_window_seconds", 120))
    end
    return nil
end

function M.has_result()
    return last_result ~= nil
end

function M.get_result()
    return last_result
end

function M.last_summary()
    local r = last_result
    if not r then return nil end
    local head = string.format("Last event: engine %d (%s)",
        (r.failed_engine or 0) + 1, (r.ev and r.ev.severity) or "?")
    local m = r.metrics
    if m and m.hdg_dev_max then
        return head .. string.format(", heading max %.0f deg off", m.hdg_dev_max)
    end
    return head
end

-- Must run on every load: package.loaded may hand back this module still holding
-- the previous load's context and buffers.
function M.init(context)
    reo = context
    cfg = context.cfg
    state = context.state
    util = context.util
    clk = 0
    last_sim = nil
    ring = {}
    session = nil
    last_result = nil
    ref_speed = { target = nil, source = nil, vmca = nil }
    acf_cache = {}
    return M
end

return M
