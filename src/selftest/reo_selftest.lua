-- reo_selftest.lua — offline verification of the Random Engine Failure logic.
--
-- Drop this in FlyWithLua/Scripts/ and it runs once at load, writing a PASS/FAIL
-- block to Log.txt. Grep for "REO SELFTEST". Delete the file to remove it.
--
-- WHY THIS EXISTS
-- The deck's guarantees are statistical and structural: exact card ratios, and
-- no two consecutive flights sharing a timing bucket. Neither is observable by
-- flying — you would need dozens of flights to notice a broken ratio, and a
-- broken anti-adjacency rule just feels like bad luck. This exercises those
-- properties thousands of times in a second, inside the same LuaJIT that runs
-- the real script.
--
-- ISOLATION — read before editing
-- This file must NEVER use require(). The live script's modules are cached in
-- package.loaded, and each module's init(reo) rebinds its cfg/state upvalues.
-- A self-test that required reo_deck and called init() with fake state would
-- silently repoint the *real* script's deck module at that fake state, with
-- FlyWithLua's alphabetical load order deciding which one won. So we loadfile()
-- a private copy instead, which shares nothing.
--
-- It must also never call load_state()/save_state(). Those resolve the real
-- random_engine_out.state path through a module-local function that cannot be
-- redirected, so calling them would clobber your actual deck. Only functions
-- that do no file I/O are exercised here.
--
-- NOT COVERED (all need the sim): the history CSV's file I/O, the ImGui panel,
-- the throttle enforcement loop, the flight clock, the trigger path, and the
-- recorder's sampling, control-input detection, trace file and debrief graphs
-- (section H covers only its scoring maths; section I only the deck's side of the
-- takeoff cards; section J only the practice-card draws). See TESTING.md for those.
--
-- The same file also runs headless, with no sim at all, under any plain Lua:
-- `lua tools/headless/run.lua`, which additionally flies the real main.lua in a
-- fake sim to cover the trigger path, persistence and the recorder hand-off.

local PREFIX = "REO SELFTEST"
local passed, failed = 0, 0

local function ok(fmt, ...)
    passed = passed + 1
    logMsg(string.format("%s [PASS] " .. fmt, PREFIX, ...))
end

local function bad(fmt, ...)
    failed = failed + 1
    logMsg(string.format("%s [FAIL] " .. fmt, PREFIX, ...))
end

local function check(cond, fmt, ...)
    if cond then ok(fmt, ...) else bad(fmt, ...) end
    return cond
end

-- Dealing thousands of cards rebuilds the deck hundreds of times, and each
-- rebuild logs a line. Silence logMsg for the duration so the results are not
-- buried. Never call ok()/bad()/check() inside a quiet() block.
-- The pcall matters: if the body threw, logMsg would stay a no-op and the real
-- script's logging would be dead for the rest of the session.
local function quiet(fn)
    local real = logMsg
    logMsg = function(...) end
    local okc, err = pcall(fn)
    logMsg = real
    if not okc then bad("error inside a test: %s", tostring(err)) end
end

-- A brand-new module instance, deliberately bypassing package.loaded.
local function fresh(name)
    local path = (MODULES_DIRECTORY or "") .. name .. ".lua"
    local chunk, err = loadfile(path)
    if not chunk then
        bad("could not load %s: %s", path, tostring(err))
        return nil
    end
    local okc, mod = pcall(chunk)
    if not okc or type(mod) ~= "table" then
        bad("%s did not return a module table: %s", name, tostring(mod))
        return nil
    end
    return mod
end

logMsg("=== " .. PREFIX .. " starting ===")

local util = fresh("reo_util")
local deck = fresh("reo_deck")

-- Fake context. The real script passes cfg/state/util the same way; nothing here
-- is visible to it. The takeoff keys are left unset on purpose, so the defaults
-- (takeoff cards on, 20 / 150 / 500 ft) are what gets tested unless a check sets
-- them.
local function make_fake()
    return {
        cfg = {
            clean_flight_chance = 0.35,
            min_reduction = 0.3,
            max_reduction = 1.0,
            session_minutes = 25,
            start_delay_minutes = 0,
            failure_deadline_minutes = 0,
        },
        state = {
            deck = {}, severity_deck = {},
            last_bucket = "none", last_severity = "none",
            pending_bucket = "none", pending_severity = "none",
            flights_flown = 0,
        },
        util = util,
    }
end

if util and deck then
    local fake = make_fake()
    deck.init(fake)

    -- ===================================================================
    -- A. Anti-adjacency — the property the whole design rests on
    -- ===================================================================
    -- A plain shuffle of this composition produces adjacent duplicates ~15% of
    -- the time, so a broken arranger would show up here immediately.
    local ITERATIONS = 10000
    local violations, multiset_errors = 0, 0
    local composition = {
        "early", "early", "mid", "mid", "late", "late", "takeoff_low", "takeoff_climb",
        "clean", "clean", "clean", "clean",
    }

    local function tally(list)
        local t = {}
        for _, c in ipairs(list) do t[c] = (t[c] or 0) + 1 end
        return t
    end
    local want = tally(composition)

    quiet(function()
        for _ = 1, ITERATIONS do
            local arranged = deck.arrange_no_adjacent(composition, "none", "clean")

            for i = 2, #arranged do
                -- clean is exempt by design: forbidding clean repeats would
                -- force clean and failure flights to alternate, which is worse.
                if arranged[i] ~= "clean" and arranged[i] == arranged[i - 1] then
                    violations = violations + 1
                end
            end

            local got = tally(arranged)
            for card, n in pairs(want) do
                if got[card] ~= n then multiset_errors = multiset_errors + 1 end
            end
            for card in pairs(got) do
                if want[card] == nil then multiset_errors = multiset_errors + 1 end
            end
        end
    end)

    check(violations == 0, "anti-adjacency: %d arrangements, %d violations",
        ITERATIONS, violations)
    check(multiset_errors == 0,
        "arrangement preserves the deck: %d composition errors in %d arrangements",
        multiset_errors, ITERATIONS)

    -- ===================================================================
    -- B. Deck composition across clean_flight_chance
    -- ===================================================================
    -- clean = round(failures * c / (1 - c)), capped at three per failure card.
    -- failures is 8 with the takeoff cards (the default) and 6 without them.
    local function deal_whole_deck()
        -- Force a rebuild, then deal until the deck is exhausted.
        fake.state.deck = {}
        local drawn = {}
        drawn[#drawn + 1] = deck.draw_timing_card() -- triggers build
        while #fake.state.deck > 0 do
            drawn[#drawn + 1] = deck.draw_timing_card()
        end
        return drawn
    end

    for _, takeoff in ipairs({ true, false }) do
        fake.cfg.takeoff_cards = takeoff
        local failures = takeoff and 8 or 6
        local per_takeoff = takeoff and 1 or 0
        for _, c in ipairs({ 0.0, 0.2, 0.35, 0.5, 0.8 }) do
            fake.cfg.clean_flight_chance = c
            fake.state.last_bucket = "none"
            local drawn
            quiet(function() drawn = deal_whole_deck() end)
            local t = tally(drawn)
            local expect_clean = 0
            if c > 0 then
                expect_clean = math.floor((failures * c / (1 - c)) + 0.5)
                -- The cap bites at c = 0.8: the formula alone would ask for
                -- 4 clean cards per failure card.
                if expect_clean > failures * 3 then expect_clean = failures * 3 end
            end

            local fails_ok = (t.early == 2 and t.mid == 2 and t.late == 2
                and (t.takeoff_low or 0) == per_takeoff
                and (t.takeoff_climb or 0) == per_takeoff)
            local clean_ok = ((t.clean or 0) == expect_clean)
            check(fails_ok and clean_ok,
                "composition takeoff=%s c=%.2f: %d cards (early=%d mid=%d late=%d low=%d climb=%d clean=%d, expected clean=%d)",
                tostring(takeoff), c, #drawn, t.early or 0, t.mid or 0, t.late or 0,
                t.takeoff_low or 0, t.takeoff_climb or 0, t.clean or 0, expect_clean)
        end
    end
    fake.cfg.takeoff_cards = nil
    fake.cfg.clean_flight_chance = 0.35

    -- ===================================================================
    -- C. Anti-repeat across deck boundaries
    -- ===================================================================
    -- A single-deck test cannot reach the case that actually bit the old
    -- script: the last card of one deck matching the first card of the next.
    -- main.lua updates last_bucket after every draw, so mirror that here.
    fake.state.deck = {}
    fake.state.last_bucket = "none"
    local prev, boundary_violations, total_draws = "none", 0, 400
    quiet(function()
        for _ = 1, total_draws do
            local card = deck.draw_timing_card()
            if card ~= "clean" and card == prev then
                boundary_violations = boundary_violations + 1
            end
            prev = card
            fake.state.last_bucket = card
        end
    end)
    check(boundary_violations == 0,
        "anti-repeat across deck recycles: %d draws, %d violations",
        total_draws, boundary_violations)

    -- ===================================================================
    -- D. Severity deck
    -- ===================================================================
    fake.state.severity_deck = {}
    fake.state.last_severity = "none"
    local sev_prev, sev_violations = "none", 0
    local sev_tally = {}
    quiet(function()
        for _ = 1, 300 do
            local card = deck.draw_severity_card()
            if card == sev_prev then sev_violations = sev_violations + 1 end
            sev_prev = card
            fake.state.last_severity = card
            sev_tally[card] = (sev_tally[card] or 0) + 1
        end
    end)
    check(sev_violations == 0, "severity anti-repeat: 300 draws, %d violations",
        sev_violations)
    -- 300 draws over 6-card decks = 50 recycles = 100 of each.
    check(sev_tally.light == 100 and sev_tally.heavy == 100 and sev_tally.total == 100,
        "severity distribution over 50 decks: light=%d heavy=%d total=%d (expect 100 each)",
        sev_tally.light or 0, sev_tally.heavy or 0, sev_tally.total or 0)

    -- ===================================================================
    -- E. csv_field escaping — protects every history row
    -- ===================================================================
    local dirty = {
        'Cessna 172SP, G1000',
        'say "again"',
        "line\nbreak",
        "carriage\rreturn",
        'all,of "them"\nat\ronce',
    }
    local escape_failures = 0
    for _, s in ipairs(dirty) do
        local out = util.csv_field(s)
        if out:find(",", 1, true) or out:find('"', 1, true)
            or out:find("\n", 1, true) or out:find("\r", 1, true) then
            escape_failures = escape_failures + 1
            bad("csv_field left a column-breaking character in: %q -> %q", s, out)
        end
    end
    if escape_failures == 0 then
        ok("csv_field: %d dirty strings, all column-safe", #dirty)
    end
    check(util.csv_field(nil) == "", "csv_field(nil) yields an empty cell")

    -- ===================================================================
    -- F. Small helpers
    -- ===================================================================
    check(util.clamp(5, 0, 1) == 1 and util.clamp(-5, 0, 1) == 0
        and util.clamp(0.5, 0, 1) == 0.5, "clamp: above, below and within range")
    check(util.parse_bool("true") and util.parse_bool("TRUE")
        and util.parse_bool(" yes ") and util.parse_bool("1")
        and util.parse_bool("on")
        and not util.parse_bool("false") and not util.parse_bool("0")
        and not util.parse_bool("") and not util.parse_bool("nope"),
        "parse_bool: accepts true/1/yes/on, rejects everything else")
    check(util.trim("  x  ") == "x" and util.trim("") == ""
        and util.trim("no pad") == "no pad", "trim: pads, empty, and no-op")

    -- ===================================================================
    -- G. Timing formula
    -- ===================================================================
    -- This calls the shipped reo_deck.target_seconds, the function that
    -- setup_random_failure() uses. (The arithmetic used to be inline there and
    -- this section re-implemented it, which checked the intended maths and not
    -- the code.) `roll` pins the random part.
    local function target_seconds(bucket, session_min, start_delay_min, deadline_min, roll)
        fake.cfg.session_minutes = session_min
        fake.cfg.start_delay_minutes = start_delay_min
        fake.cfg.failure_deadline_minutes = deadline_min
        return deck.target_seconds(bucket, roll or 0.5)
    end

    -- late in a 60-min session is 39-60 min; a 5-min deadline must pull it back.
    check(target_seconds("late", 60, 0, 5, 1.0) == 300,
        "deadline caps a late card: 60-min session, 5-min deadline -> 5.0 min")
    -- start_delay must win when the two conflict.
    check(target_seconds("late", 60, 10, 5, 1.0) == 600,
        "start_delay beats a shorter deadline: -> 10.0 min")
    -- an early card inside the quiet period gets pushed out to it.
    check(target_seconds("early", 25, 5, 0, 0.0) == 300,
        "start_delay floors an early card: 25-min session, 5-min quiet -> 5.0 min")
    -- no deadline means the drawn time stands.
    check(target_seconds("mid", 25, 0, 0, 0.0) == 0.25 * 25 * 60,
        "no deadline leaves the drawn time alone")

    -- Unpinned rolls always land inside the bucket's slice of the session.
    local inside = true
    fake.cfg.session_minutes, fake.cfg.start_delay_minutes, fake.cfg.failure_deadline_minutes = 25, 0, 0
    for _, bucket in ipairs(deck.BUCKET_ORDER) do
        local w = deck.BUCKET_WINDOWS[bucket]
        for _ = 1, 500 do
            local t = deck.target_seconds(bucket)
            if t < w[1] * 1500 - 1e-9 or t > w[2] * 1500 + 1e-9 then inside = false end
        end
    end
    check(inside, "unpinned timing rolls stay inside each bucket's slice of the session")
end

-- ===========================================================================
-- H. Flight recorder — the scoring maths
-- ===========================================================================
-- Only the pure functions run here: wrap180, reference_heading and
-- compute_metrics, on a synthetic trace whose answers were worked out by hand.
-- Sampling, control-input detection and the trace file need the sim
-- (TESTING.md). Same isolation rule as above: a private loadfile() copy.
local recorder = fresh("reo_recorder")
if recorder and util then
    recorder.init({ cfg = {}, state = {}, util = util })

    local function near(a, b) return a ~= nil and math.abs(a - b) < 1e-6 end

    check(recorder.wrap180(340) == -20 and recorder.wrap180(-340) == 20
        and recorder.wrap180(0) == 0 and recorder.wrap180(180) == 180
        and recorder.wrap180(-190) == 170 and recorder.wrap180(725) == 5,
        "wrap180: shortest signed angle across north, both directions")

    -- The synthetic failure: steady on 357, swings to +15 degrees (through north,
    -- so the raw numbers wrap 357 -> 12), back inside the band by 10 s and
    -- level by 13 s. Speed and height follow their own simple shapes.
    local function dev_at(rel)
        if rel <= 0 then return 0 end
        if rel <= 5 then return 3 * rel end
        if rel <= 8 then return 15 end
        if rel <= 13 then return 15 - 3 * (rel - 8) end
        return 0
    end
    local function ias_at(rel)
        if rel <= 4 then return 85 end
        if rel <= 14 then return 96 end
        if rel <= 24 then return 108 end
        return 100
    end
    local function alt_at(rel)
        if rel <= 0 then return 5000 end
        if rel <= 14 then return 5000 - 10 * rel end
        return 4860 + 5 * (rel - 14)
    end
    local function bank_at(rel)
        if rel == 7 then return 12 end
        if rel == 20 then return -15 end
        return 2
    end
    local function build(ap_from)
        local t = {}
        for rel = -8, 40 do
            t[#t + 1] = {
                rel = rel,
                hdg = (357 + dev_at(rel)) % 360,
                ias = ias_at(rel),
                alt = alt_at(rel),
                bank = bank_at(rel),
                slip = (rel == 3) and -1.5 or 0.5,
                ap = (ap_from and rel >= ap_from) and 1 or 0,
            }
        end
        return t
    end

    local samples = build(nil)
    local ref, valid = recorder.reference_heading(samples)
    check(ref == 357 and valid == true,
        "reference heading: steady on 357 before the failure is valid")

    local okm, m = pcall(recorder.compute_metrics, samples,
        { hdg_band = 10, ias_band = 5, ias_target = 100 })
    if not okm then
        bad("compute_metrics threw: %s", tostring(m))
        m = {}
    end
    check(m.n == 41 and near(m.hdg_dev_max, 15),
        "heading deviation is wrap-safe: worst %.1f deg (expect 15.0)", m.hdg_dev_max or -1)
    check(near(m.hdg_dev_avg, 120 / 41),
        "heading deviation mean: %.4f (expect %.4f)", m.hdg_dev_avg or -1, 120 / 41)
    check(m.hdg_settled == true and m.hdg_settle_s == 9,
        "heading settle: last outside +/-10 deg at 9 s, then stayed in (got %s)",
        tostring(m.hdg_settle_s))
    check(m.ias_min == 85 and m.ias_target == 100 and m.ias_reach_s == 5,
        "airspeed: lowest %.0f kt, reached the band at %s s (expect 85 / 5)",
        m.ias_min or -1, tostring(m.ias_reach_s))
    check(near(m.ias_in_band_pct, 26 / 36 * 100),
        "airspeed in band once reached: %.2f%% (expect %.2f%%)",
        m.ias_in_band_pct or -1, 26 / 36 * 100)
    check(near(m.alt_loss_ft, 140), "altitude lost: %.0f ft (expect 140)", m.alt_loss_ft or -1)
    check(m.max_bank == 15 and m.max_slip == 1.5,
        "bank and ball are absolute: max bank %.1f, max ball %.1f (expect 15.0 / 1.5)",
        m.max_bank or -1, m.max_slip or -1)

    local okap, map = pcall(recorder.compute_metrics, build(21), {})
    check(okap and m.ap_pct == 0 and near(map.ap_pct, 2000 / 41),
        "autopilot share: 0%% hand-flown; 20 of 41 samples = %.2f%% otherwise", 2000 / 41)

    -- No reference speed: the in-band metric must stay blank rather than invent
    -- a target. The lowest speed is an observation, so it is still recorded.
    local okn, mn = pcall(recorder.compute_metrics, samples, { hdg_band = 10, ias_band = 5 })
    if not okn then mn = {} end
    check(mn.ias_target == nil and mn.ias_in_band_pct == nil and mn.ias_min == 85,
        "no reference speed: in-band metric left blank, lowest speed still recorded")

    -- Turning when the failure hit: there is no heading to hold, so no score.
    local turning = {}
    for rel = -8, 20 do
        turning[#turning + 1] = {
            rel = rel, hdg = (rel <= 0) and (300 + 3 * (rel + 8)) or 324,
            ias = 100, alt = 5000, bank = 20, slip = 0, ap = 0,
        }
    end
    local tref, tvalid = recorder.reference_heading(turning)
    local okt, mt = pcall(recorder.compute_metrics, turning, { hdg_band = 10 })
    if not okt then mt = {} end
    check(tref == 324 and tvalid == false and mt.hdg_dev_max == nil and mt.hdg_valid == false,
        "turning at failure (18 deg in 6 s): heading deviation is not scored")

    -- Degenerate input must not throw: main.lua's pcall would answer a throw by
    -- switching the recorder off for the rest of the session.
    local oke, me = pcall(recorder.compute_metrics, {}, {})
    check(oke and me.n == 0, "empty trace: compute_metrics returns n=0 and does not throw")
end

-- ===========================================================================
-- I. Takeoff (height-triggered) cards
-- ===========================================================================
-- The deck's side of the feature: the height windows, where in a window a card
-- fires, the climb-through rule, when the cards are allowed into the deck, and
-- what happens to them when they cannot be flown. The trigger itself (the ground
-- height, the per-frame check) lives in main.lua and needs the sim's datarefs;
-- tools/headless drives that with a fake sim.
if util and deck then
    local fake = make_fake()
    deck.init(fake)
    fake.cfg.takeoff_min_ft, fake.cfg.takeoff_split_ft, fake.cfg.takeoff_max_ft = 20, 150, 500

    local lo1, hi1 = deck.height_window("takeoff_low")
    local lo2, hi2 = deck.height_window("takeoff_climb")
    check(lo1 == 20 and hi1 == 150 and lo2 == 150 and hi2 == 500
        and deck.height_window("early") == nil and deck.height_window("clean") == nil,
        "height windows tile 20-150 and 150-500 ft; other cards have none")

    check(deck.is_valid_bucket("takeoff_low") and deck.is_valid_bucket("takeoff_climb")
        and deck.is_valid_bucket("clean") and deck.is_valid_bucket("early")
        and not deck.is_valid_bucket("takeoff") and not deck.is_failure_bucket("clean")
        and deck.is_failure_bucket("takeoff_low") and deck.is_height_bucket("takeoff_climb")
        and not deck.is_height_bucket("late"),
        "card classification: takeoff cards are failure cards with a height window")

    check(deck.pick_height_ft("takeoff_low", 0) == 20
        and deck.pick_height_ft("takeoff_low", 0.5) == 85
        and deck.pick_height_ft("takeoff_climb", 0.5) == 325
        and deck.pick_height_ft("takeoff_climb", 1) == 500
        and deck.pick_height_ft("mid") == nil,
        "pinned height rolls: low 20/85, climb 325/500; a timing card has no height")

    local inside = true
    for _, bucket in ipairs(deck.HEIGHT_BUCKET_ORDER) do
        local lo, hi = deck.height_window(bucket)
        for _ = 1, 1000 do
            local h = deck.pick_height_ft(bucket)
            if h < lo - 1e-9 or h > hi + 1e-9 then inside = false end
        end
    end
    check(inside, "unpinned height rolls stay inside their bucket's window")

    fake.cfg.takeoff_min_ft, fake.cfg.takeoff_split_ft, fake.cfg.takeoff_max_ft = 30, 200, 400
    local a1, a2 = deck.height_window("takeoff_low")
    local b1, b2 = deck.height_window("takeoff_climb")
    check(a1 == 30 and a2 == 200 and b1 == 200 and b2 == 400,
        "the window edges follow the config keys (30 / 200 / 400 ft)")
    fake.cfg.takeoff_min_ft, fake.cfg.takeoff_split_ft, fake.cfg.takeoff_max_ft = 20, 150, 500

    -- prev, now, target, expected, what
    local cases = {
        { 40, 52, 50, true, "a normal climb through 50 ft" },
        { 49.9, 50, 50, true, "arriving exactly on the height" },
        { 30, 45, 50, false, "not there yet" },
        { 50, 60, 50, false, "already above it on the previous frame" },
        { 60, 40, 50, false, "descending through it" },
        { 0, 3000, 50, false, "dropped 3000 ft up in one frame (a reposition)" },
        { 0, 250, 100, true, "the largest single step still accepted" },
        { 0, 251, 100, false, "one foot past the largest accepted step" },
    }
    local wrong = 0
    for _, c in ipairs(cases) do
        local got = deck.climbed_through(c[1], c[2], c[3])
        if got ~= c[4] then
            wrong = wrong + 1
            bad("climbed_through: %s: got %s, expected %s", c[5], tostring(got), tostring(c[4]))
        end
    end
    if wrong == 0 then ok("climbed_through: all %d cases (crossing, no re-fire, no teleport)", #cases) end

    -- When are takeoff cards in the deck at all?
    fake.cfg.takeoff_cards, fake.cfg.start_delay_minutes, fake.height_available = nil, 0, nil
    local on_by_default = deck.takeoff_enabled()
    fake.cfg.takeoff_cards = false
    local opted_out = deck.takeoff_enabled()
    fake.cfg.takeoff_cards, fake.cfg.start_delay_minutes = true, 5
    local quiet_minutes = deck.takeoff_enabled()
    fake.cfg.start_delay_minutes, fake.height_available = 0, false
    local no_dataref = deck.takeoff_enabled()
    fake.height_available = nil
    check(on_by_default == true and opted_out == false and quiet_minutes == false
        and no_dataref == false,
        "takeoff cards: on by default; off for the opt-out, for quiet minutes, or with no height dataref")

    fake.cfg.takeoff_cards, fake.cfg.start_delay_minutes = nil, 10
    local quiet_deck = {}
    quiet(function()
        fake.state.deck = {}
        quiet_deck[1] = deck.draw_timing_card()
        while #fake.state.deck > 0 do quiet_deck[#quiet_deck + 1] = deck.draw_timing_card() end
    end)
    local tq = {}
    for _, c in ipairs(quiet_deck) do tq[c] = (tq[c] or 0) + 1 end
    check(#quiet_deck == 9 and tq.takeoff_low == nil and tq.takeoff_climb == nil,
        "quiet minutes leave the deck as it was: 9 cards, no takeoff cards (got %d)", #quiet_deck)
    fake.cfg.start_delay_minutes = 0

    -- Airborne: a takeoff card has no ground to measure from. It is skipped, not
    -- spent, and the deck keeps it for a ground start.
    fake.state.last_bucket = "none"
    fake.state.deck = { "takeoff_low", "mid", "takeoff_climb", "late", "early" } -- dealt from the end
    local got = {}
    quiet(function()
        for _ = 1, 3 do got[#got + 1] = deck.draw_timing_card(false) end
    end)
    check(got[1] == "early" and got[2] == "late" and got[3] == "mid"
        and #fake.state.deck == 2 and fake.state.deck[1] == "takeoff_low"
        and fake.state.deck[2] == "takeoff_climb",
        "airborne: takeoff cards are skipped, the others deal in order, both takeoff cards stay")
    local nothing
    quiet(function() nothing = deck.draw_timing_card(false) end)
    check(nothing == nil and #fake.state.deck == 2,
        "airborne with only takeoff cards left: nothing dealt and nothing lost")
    local back
    quiet(function() back = deck.draw_timing_card(true) end)
    check(back == "takeoff_climb", "on the ground the skipped takeoff cards deal normally")

    -- While skipping, still avoid repeating the bucket just flown if there is a choice.
    fake.state.last_bucket = "mid"
    fake.state.deck = { "late", "mid", "takeoff_climb", "takeoff_low" }
    local pick
    quiet(function() pick = deck.draw_timing_card(false) end)
    check(pick == "late", "airborne skip still avoids repeating the last bucket (dealt %s)", tostring(pick))

    -- Switched off in the config: a saved deck must not keep them around.
    fake.state.last_bucket = "none"
    fake.cfg.takeoff_cards = false
    fake.state.deck = { "takeoff_low", "mid", "takeoff_climb", "clean" }
    local dealt
    quiet(function() dealt = deck.draw_timing_card() end)
    check(dealt == "clean" and #fake.state.deck == 1 and fake.state.deck[1] == "mid",
        "switching takeoff cards off drops them from a saved deck instead of letting them clog it")
    fake.cfg.takeoff_cards = nil
end

-- ===========================================================================
-- J. Practice focus
-- ===========================================================================
-- Practice cards are what the panel's focus and severity choices deal. They are
-- pure functions of the config, last_bucket and a roll, so they are pinned here;
-- that the saved deck is left alone is checked by tools/headless.
if util and deck then
    local fake = make_fake()
    deck.init(fake)

    -- A scripted roll source: the numbers in turn, then 0.5 forever.
    local function seq(...)
        local v, i = { ... }, 0
        return function() i = i + 1; return v[i] or 0.5 end
    end

    check(deck.practice_custom("any", "any") == false and deck.practice_custom(nil, nil) == false
        and deck.practice_custom("takeoff", "any") == true and deck.practice_custom("any", "total") == true,
        "practice mode: only a focus or a fixed severity leaves the deck")

    local ids_ok = true
    for _, id in ipairs(deck.FOCUS_ORDER) do
        if not deck.is_valid_focus(id) then ids_ok = false end
    end
    check(ids_ok and not deck.is_valid_focus("bogus") and not deck.is_valid_focus(nil)
        and deck.is_valid_severity_pref("any") and deck.is_valid_severity_pref("total")
        and not deck.is_valid_severity_pref("bogus"),
        "focus and severity choices are validated")

    fake.state.last_bucket = "none"
    check(deck.draw_practice_card("cruise", true, seq(0.9, 0.0)) == "mid"
        and deck.draw_practice_card("arrival", true, seq(0.9, 0.0)) == "late"
        and deck.draw_practice_card("cruise", true, seq(0.10)) == "clean",
        "cruise deals mid, arrival deals late, and a roll under clean_flight_chance is still clean")

    check(deck.draw_practice_card("takeoff", true, seq(0.9, 0.0)) == "takeoff_low"
        and deck.draw_practice_card("takeoff", true, seq(0.9, 0.5)) == "takeoff_climb"
        and deck.draw_practice_card("takeoff", true, seq(0.9, 0.99)) == "early"
        and deck.draw_practice_card("takeoff", true, seq(0.9, 1.0)) == "early",
        "takeoff focus covers takeoff_low, takeoff_climb and early (and survives a roll of exactly 1)")

    check(deck.draw_practice_card("takeoff", false, seq(0.9, 0.5)) == "early",
        "airborne: the takeoff focus falls back to early (no takeoff card without a ground)")
    fake.cfg.takeoff_cards = false
    check(deck.draw_practice_card("takeoff", true, seq(0.9, 0.5)) == "early",
        "with takeoff cards switched off the takeoff focus is early only")
    fake.cfg.takeoff_cards = nil

    -- Unpinned: stays inside the set, never repeats the last bucket when it has a
    -- choice, and honours the clean chance.
    local set = { takeoff_low = true, takeoff_climb = true, early = true }
    local outside, repeats, cleans, N = 0, 0, 0, 3000
    fake.state.last_bucket = "none"
    for _ = 1, N do
        local c = deck.draw_practice_card("takeoff", true)
        if c == "clean" then
            cleans = cleans + 1
        else
            if not set[c] then outside = outside + 1 end
            if c == fake.state.last_bucket then repeats = repeats + 1 end
            fake.state.last_bucket = c
        end
    end
    local share = cleans / N
    check(outside == 0 and repeats == 0 and share > 0.30 and share < 0.40,
        "3000 takeoff-focus draws: none outside the set, no repeats, %.1f%% clean (about 35)", share * 100)

    fake.state.last_bucket = "mid"
    check(deck.draw_practice_card("cruise", true, seq(0.9, 0.0)) == "mid",
        "a one-bucket focus may repeat (there is no choice)")

    fake.cfg.clean_flight_chance = 0
    local seen, stray = {}, 0
    for _ = 1, 2000 do
        local c = deck.draw_practice_card("any", true)
        seen[c] = true
        if c == "clean" or not deck.is_failure_bucket(c) then stray = stray + 1 end
        fake.state.last_bucket = c
    end
    check(stray == 0 and seen.early and seen.mid and seen.late and seen.takeoff_low and seen.takeoff_climb,
        "a severity choice with no focus draws from all five failure buckets")
    fake.cfg.clean_flight_chance = 0.35

    fake.state.last_severity = "heavy"
    local sev_ok = (deck.draw_practice_severity("total") == "total")
    for _ = 1, 300 do
        local s = deck.draw_practice_severity("any")
        if s == "heavy" or not deck.is_valid_severity(s) then sev_ok = false end
    end
    check(sev_ok, "practice severity: the fixed choice stands; 'any' is a valid band that is not the last one")

    -- How a total failure is made. (What the dead mode DOES writes a real failure
    -- dataref, which this file must never do; tools/headless covers that.)
    check(deck.is_valid_total_mode("idle") and deck.is_valid_total_mode("dead")
        and not deck.is_valid_total_mode("bogus") and not deck.is_valid_total_mode(nil)
        and deck.TOTAL_MODE_ORDER[1] == "idle",
        "total failure modes: idle (the default) and dead are valid, anything else is not")
end

logMsg(string.format("=== %s --- %d passed, %d failed --- ===", PREFIX, passed, failed))
if failed > 0 then
    logMsg(string.format(
        "%s SOMETHING IS BROKEN: %d checks failed. Fix these before flight testing.",
        PREFIX, failed))
end
