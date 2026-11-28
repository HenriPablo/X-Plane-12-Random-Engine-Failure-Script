-- scenarios.lua - fake-sim scenarios for tools/headless/run.lua.
--
-- Each one boots the REAL src/main.lua inside fake_sim.lua with a deck rigged to
-- deal a known card, flies it, and checks what the script did. The deck is dealt
-- from the END of the list, so the last card named is the first one dealt.

local TAKEOFF_PATH = "sim/cockpit2/engine/actuators/throttle_ratio"
local AGL_PATH = "sim/flightmodel/position/y_agl"

-- A saved-deck state with nothing held over. `deck` / `severity` are comma lists.
local function deck_state(deck, severity, extra)
    local s = {
        deck_version = 2, deck = deck, severity_deck = severity or "heavy",
        last_bucket = "none", last_severity = "none",
        pending_bucket = "none", pending_severity = "none", flights = 0,
    }
    for k, v in pairs(extra or {}) do s[k] = v end
    return s
end

local function is_takeoff(bucket)
    return bucket == "takeoff_low" or bucket == "takeoff_climb"
end

local S = {}

-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: fires on the climb through the drawn height", run = function(h)
    local sim = h.boot({ state = deck_state("takeoff_low", "total") })
    local st = sim:state()
    h.check(st.armed and st.card_bucket == "takeoff_low" and st.target_height_ft ~= nil
        and st.target_height_ft >= 20 and st.target_height_ft <= 150,
        "armed on the ramp with a takeoff_low card (%.0f ft AGL)", st.target_height_ft or -1)
    h.check(_G.THROTTLE_OVERRIDE == 0, "throttle override is not engaged while armed")

    sim:run(40)
    h.check(not st.failure_triggered, "nothing fires during a 40 s ground roll")

    local target = st.target_height_ft
    sim.tables[TAKEOFF_PATH][0] = 1.0
    sim.tables[TAKEOFF_PATH][1] = 1.0
    sim:liftoff()
    local took = sim:climb(700, 60, function() return st.failure_triggered end)
    local step = 700 / 60 * sim.dt
    h.check(st.failure_triggered, "fires during the climb (after %.1f s)", took)
    -- Judged against the harness's own height, not the script's reading of it, so
    -- a wrong ground baseline cannot hide.
    h.check(sim.agl_ft >= target - 0.01 and sim.agl_ft <= target + step + 0.01,
        "fires within one frame of the drawn height (target %.1f ft, true height %.1f ft)",
        target, sim.agl_ft)
    h.check(_G.THROTTLE_OVERRIDE == 1, "the throttle override is taken")
    h.check(sim:logged("FAILURE TRIGGERED[^|]* at %d+ ft AGL") ~= nil, "the trigger log line says how high")

    sim:run(1)
    local e = st.target_engine
    local other = 1 - e
    local use = _G.THROTTLE_RATIO_USE
    h.check(use[e] == 0 and use[other] == 1.0,
        "'total' pins the failed engine to idle and leaves the good one with the pilot (%.2f / %.2f)",
        use[e], use[other])

    h.check(st.event.recording == true and package.loaded["reo_recorder"].is_active(),
        "the recorder owns the history row and is recording")
    sim:climb(0, 125)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "fired" and rows[1].bucket == "takeoff_low"
        and rows[1].grade == "scored",
        "exactly one history row once the window closes: %s/%s/%s",
        rows[1] and rows[1].outcome or "-", rows[1] and rows[1].bucket or "-",
        rows[1] and rows[1].grade or "-")
    h.check(sim:read("random_engine_out.lasttrace.csv") ~= nil, "the trace file was written")

    -- In the air: Clear must not deal a takeoff card (no ground to measure from).
    sim:draw_gui("Clear Failure / Reset")
    h.check(not st.failure_triggered and _G.THROTTLE_OVERRIDE == 0
        and not is_takeoff(st.card_bucket) and #sim:history() == 1,
        "clearing in the air re-arms with a non-takeoff card (%s) and adds no row", st.card_bucket)
    local saved = sim:saved_state()
    h.check(sim.count_card(saved.deck, "takeoff_low") == 1 and sim.count_card(saved.deck, "takeoff_climb") == 1,
        "the new deck still holds both takeoff cards for a ground start")
end }

-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: a touch-and-go keeps the card armed", run = function(h)
    local sim = h.boot({ state = deck_state("takeoff_climb", "heavy") })
    local st = sim:state()
    h.check(st.card_bucket == "takeoff_climb" and st.target_height_ft >= 150 and st.target_height_ft <= 500,
        "armed with a takeoff_climb card (%.0f ft AGL)", st.target_height_ft or -1)

    sim:run(20)
    sim:liftoff()
    sim:climb(300, 2)               -- a hop to ~10 ft: under any window
    sim:climb(600, 10)              -- on up to ~100 ft: still under 150
    h.check(not st.failure_triggered, "100 ft is below the card's window: nothing fires")
    sim:climb(-600, 60, function() return sim.agl_ft <= 0 end)
    sim:touch_down()
    sim:run(8)
    h.check(not st.failure_triggered and st.armed,
        "landing does not spend the card: still armed, nothing fired")

    sim:run(10)
    sim:liftoff()
    sim:climb(700, 120, function() return st.failure_triggered end)
    h.check(st.failure_triggered and st.last_height_ft >= st.target_height_ft,
        "the second takeoff fires it (at %.0f ft, card %.0f)", st.last_height_ft, st.target_height_ft)
end }
-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: never dealt in the air, never lost", run = function(h)
    -- Armed airborne (a flight loaded in the air): takeoff_low is next in the
    -- deck, but there is no ground to measure from.
    local sim = h.boot({ airborne = true, state = deck_state("mid,takeoff_low", "heavy") })
    local st = sim:state()
    h.check(st.card_bucket == "mid" and st.target_height_ft == nil,
        "airborne at arming: the takeoff card is skipped, a timing card is dealt (%s)", st.card_bucket)
    local saved = sim:saved_state()
    h.check(saved.deck == "takeoff_low" and saved.pending_bucket == "mid",
        "the skipped card is still in the saved deck (deck=%s, pending=%s)",
        tostring(saved.deck), tostring(saved.pending_bucket))
end }

S[#S + 1] = { name = "takeoff: Draw New Scenario Card in the air returns it to the deck", run = function(h)
    local sim = h.boot({ state = deck_state("mid,takeoff_climb", "heavy") })
    local st = sim:state()
    h.check(st.card_bucket == "takeoff_climb", "armed on the ramp with takeoff_climb")
    sim:run(15)
    sim:liftoff()
    sim:climb(500, 6)               -- ~50 ft, under the 150 ft floor of the card
    sim:draw_gui("Draw New Scenario Card")
    h.check(st.card_bucket == "mid" and st.target_height_ft == nil and st.armed,
        "re-armed in the air with a timing card, not the takeoff card (%s)", st.card_bucket)
    local saved = sim:saved_state()
    h.check(sim.count_card(saved.deck, "takeoff_climb") == 1,
        "the takeoff card went back into the deck rather than being binned")
end }

-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: held over to the next flight, height re-rolled", run = function(h)
    local sim = h.boot({ state = deck_state("takeoff_low", "heavy") })
    local st = sim:state()
    local first = st.target_height_ft
    sim:run(20)                     -- sat on the ramp; never took off
    sim:new_flight(false)           -- reposition: the flight timer restarts
    sim:run(15)                     -- the 1 Hz clock notices; the 5 s tick re-arms
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "expired" and rows[1].bucket == "takeoff_low"
        and rows[1].notes:find("never climbed through", 1, true) ~= nil,
        "the unfired card is logged as expired with a takeoff note (%s)",
        rows[1] and rows[1].notes or "no row")
    h.check(st.armed and st.card_bucket == "takeoff_low" and sim:logged("RE%-ARMED %(held over%)") ~= nil,
        "it is re-armed on the new flight as a held-over card")
    h.check(st.target_height_ft ~= nil and st.target_height_ft ~= first,
        "the exact height is re-rolled (%.0f -> %.0f ft)", first, st.target_height_ft or -1)
    h.check(not st.failure_triggered and _G.THROTTLE_OVERRIDE == 0,
        "nothing fires on the ramp of the new flight")
end }

S[#S + 1] = { name = "takeoff: a held-over card is put back if the next flight starts airborne", run = function(h)
    local sim = h.boot({ state = deck_state("mid,takeoff_low", "heavy") })
    local st = sim:state()
    h.check(st.card_bucket == "takeoff_low", "flight one arms takeoff_low")
    sim:run(20)
    sim:new_flight(true)            -- flight two begins in the air
    sim:run(15)
    h.check(st.card_bucket == "mid" and st.armed,
        "flight two deals a timing card instead (%s): the held-over takeoff card could never fire", st.card_bucket)
    local saved = sim:saved_state()
    h.check(sim.count_card(saved.deck, "takeoff_low") == 1 and saved.pending_bucket == "mid",
        "takeoff_low is back in the deck, not stuck as the pending card")
end }
-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: switched off drops them from a saved deck", run = function(h)
    local saved_deck = "takeoff_low,mid,takeoff_climb,clean"   -- dealt from the end
    for _, variant in ipairs({
        { label = "takeoff_cards = false", cfg = { takeoff_cards = "false" } },
        { label = "quiet minutes (start_delay_minutes = 5)", cfg = { start_delay_minutes = 5 } },
    }) do
        local sim = h.boot({ cfg = variant.cfg, state = deck_state(saved_deck, "heavy") })
        local st = sim:state()
        local saved = sim:saved_state()
        h.check(st.card_bucket == "clean" and saved.deck == "mid" and sim:logged("dropped 2") ~= nil,
            "%s: both takeoff cards are dropped and the rest deals on (card=%s, deck=%s)",
            variant.label, st.card_bucket, tostring(saved.deck))
        h.check(sim:draw_gui():find("Takeoff failures: off", 1, true) ~= nil,
            "%s: the panel says takeoff failures are off", variant.label)
        sim:close()
    end
end }

S[#S + 1] = { name = "takeoff: an old saved deck is reshuffled once", run = function(h)
    local old = deck_state("mid,late", "heavy")
    old.deck_version = nil          -- written before takeoff cards existed
    local sim = h.boot({ state = old })
    local st = sim:state()
    local saved = sim:saved_state()
    h.check(sim:logged("predates takeoff cards") ~= nil and saved.deck_version == "2",
        "the old deck is reshuffled and re-saved as version 2")
    -- the dealt card plus what is left must be the whole new deck
    local total = {}
    for c in (saved.deck or ""):gmatch("[^,]+") do total[c] = (total[c] or 0) + 1 end
    total[st.card_bucket] = (total[st.card_bucket] or 0) + 1
    h.check(total.early == 2 and total.mid == 2 and total.late == 2 and total.takeoff_low == 1
        and total.takeoff_climb == 1 and (total.clean or 0) == 4,
        "the new deck is the 12-card one: early/mid/late 2 each, 1 of each takeoff, 4 clean")
end }

-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: a teleport is not a climb", run = function(h)
    local sim = h.boot({ state = deck_state("takeoff_low", "heavy") })
    local st = sim:state()
    sim:run(20)
    sim:liftoff()
    sim:climb(300, 3)               -- ~15 ft: under the 20 ft floor
    sim:teleport(3000)              -- a reposition drops it 3000 ft up in one frame
    sim:run(5)
    h.check(not st.failure_triggered and st.armed,
        "dropped 3000 ft up in a frame: above the drawn height, but it never crossed it")
    sim:climb(-3000, 120, function() return sim.agl_ft <= 0 end)
    sim:touch_down()
    sim:run(5)
    h.check(not st.failure_triggered, "the descent back to the runway does not fire it either")
    sim:liftoff()
    sim:climb(700, 60, function() return st.failure_triggered end)
    h.check(st.failure_triggered, "the next real takeoff does")
end }

S[#S + 1] = { name = "takeoff: no height dataref leaves them out and the rest still works", run = function(h)
    local sim = h.boot({
        missing = { AGL_PATH },
        cfg = { session_minutes = 2 },
        state = deck_state("mid,takeoff_low", "light"),
    })
    local st = sim:state()
    h.check(sim:logged("takeoff cards disabled") ~= nil, "the failed bind is logged")
    h.check(st.card_bucket == "mid" and st.armed and st.target_height_ft == nil,
        "the takeoff card is dropped and a timing card dealt (%s)", st.card_bucket)
    sim:run(15)
    sim:liftoff()
    sim:climb(0, 100, function() return st.failure_triggered end)
    h.check(st.failure_triggered, "the timing card still fires normally")
    sim:run(2)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "fired",
        "and writes its history row at the trigger (the recorder is off without the dataref)")
end }

-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "timing cards: unchanged by the takeoff work", run = function(h)
    local sim = h.boot({ cfg = { session_minutes = 2 }, state = deck_state("mid", "light") })
    local st = sim:state()
    h.check(st.card_bucket == "mid" and st.target_height_ft == nil
        and st.target_elapsed >= 30 and st.target_elapsed <= 78,
        "a mid card in a 2-minute session fires at 30-78 s of flying (%.1f s)", st.target_elapsed)
    sim:run(15)
    sim:liftoff()
    local took = sim:climb(0, 120, function() return st.failure_triggered end)
    h.check(st.failure_triggered and st.flight_elapsed >= st.target_elapsed
        and st.flight_elapsed < st.target_elapsed + 1.5,
        "it fires when the airborne clock reaches it (%.1f s of flying, target %.1f)",
        st.flight_elapsed, st.target_elapsed)
    h.check(took > 25, "and not at liftoff (%.0f s after it)", took)
end }

S[#S + 1] = { name = "takeoff: the panel gives nothing away unless asked", run = function(h)
    local quiet = h.boot({ state = deck_state("takeoff_low", "heavy") })
    local text = quiet:draw_gui()
    h.check(text:find("ft AGL", 1, true) == nil and text:find("takeoff_", 1, true) == nil
        and text:find("Takeoff failures: on", 1, true) ~= nil,
        "default panel: says takeoff failures are on, but not what is armed or at what height")
    quiet:close()

    local reveal = h.boot({ cfg = { debug_reveal = true }, state = deck_state("takeoff_low", "heavy") })
    local rtext = reveal:draw_gui()
    h.check(rtext:find("Fires climbing through", 1, true) ~= nil and rtext:find("takeoff_low", 1, true) ~= nil,
        "debug_reveal shows the card and the height it fires at")
end }
-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "takeoff: the config edges are honoured and kept in order", run = function(h)
    local a = h.boot({
        cfg = { takeoff_min_ft = 30, takeoff_split_ft = 200, takeoff_max_ft = 400 },
        state = deck_state("takeoff_climb", "heavy"),
    })
    local st = a:state()
    h.check(st.card_bucket == "takeoff_climb" and st.target_height_ft >= 200 and st.target_height_ft <= 400,
        "custom edges 30/200/400 drive the drawn height (%.0f ft in 200-400)", st.target_height_ft or -1)
    a:close()

    -- Silly values are pulled into a usable order: min 10-1000, max >= min + 20,
    -- split strictly between.
    local b = h.boot({ cfg = { takeoff_min_ft = 5, takeoff_split_ft = 15, takeoff_max_ft = 25 } })
    local c = b:cfg()
    h.check(c.takeoff_min_ft == 10 and c.takeoff_max_ft == 30 and c.takeoff_split_ft == 20,
        "5/15/25 becomes %d/%d/%d (expect 10/20/30)", c.takeoff_min_ft, c.takeoff_split_ft, c.takeoff_max_ft)
    b:close()

    local d = h.boot({ cfg = { takeoff_min_ft = 300, takeoff_split_ft = 100, takeoff_max_ft = 200 } })
    local e = d:cfg()
    h.check(e.takeoff_min_ft == 300 and e.takeoff_max_ft == 320 and e.takeoff_split_ft == 310,
        "300/100/200 becomes %d/%d/%d (expect 300/310/320)", e.takeoff_min_ft, e.takeoff_split_ft, e.takeoff_max_ft)
end }

-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "practice: a focus replaces the card and leaves the saved deck alone", run = function(h)
    -- Dealt from the END: early first. clean 0 so nothing is quiet.
    local sim = h.boot({ cfg = { clean_flight_chance = 0 }, state = deck_state("late,mid,early", "heavy") })
    local st = sim:state()
    h.check(st.card_bucket == "early" and st.card_origin == "deck" and st.pending_bucket == "early",
        "starts as Surprise me: a deck card (%s), held over", st.card_bucket)

    sim:draw_gui("Practice focus...")
    local opened = sim:draw_gui()
    h.check(opened:find("Practice: Surprise me", 1, true) ~= nil and opened:find("(o) Surprise me", 1, true) ~= nil,
        "the panel opens with Surprise me selected")

    sim:draw_gui("Takeoff & climb-out")          -- the click
    h.check(st.focus == "takeoff" and st.card_origin == "custom"
        and (st.card_bucket == "takeoff_low" or st.card_bucket == "takeoff_climb" or st.card_bucket == "early"),
        "picking Takeoff & climb-out re-deals at once, from that set (%s)", st.card_bucket)
    local saved = sim:saved_state()
    h.check(st.pending_bucket == "none" and sim.count_card(saved.deck, "early") == 1
        and sim.count_card(saved.deck, "mid") == 1 and sim.count_card(saved.deck, "late") == 1,
        "the deck card that was held over went back; the saved deck is whole again (%s)", tostring(saved.deck))
    local shown = sim:draw_gui()
    h.check(shown:find("Practice: Takeoff & climb-out", 1, true) ~= nil
        and shown:find("(o) Takeoff & climb-out", 1, true) ~= nil,
        "the panel shows the new choice")

    for _ = 1, 25 do sim:draw_gui("Draw New Scenario Card") end
    saved = sim:saved_state()
    h.check(saved.deck == "early,late,mid" or (sim.count_card(saved.deck, "early") == 1
        and sim.count_card(saved.deck, "mid") == 1 and sim.count_card(saved.deck, "late") == 1),
        "25 more practice cards later the saved deck has not moved (%s)", tostring(saved.deck))

    sim:draw_gui("Surprise me")
    saved = sim:saved_state()
    h.check(st.focus == "any" and st.card_origin == "deck" and st.pending_bucket ~= "none"
        and #(saved.deck or ""):gsub("[^,]", "") == 1,
        "back to Surprise me: a deck card again, held over, one card spent from the deck")
end }

S[#S + 1] = { name = "practice: a practice card fires, says so, and keeps the deck's held-over card", run = function(h)
    local sim = h.boot({
        cfg = { clean_flight_chance = 0, session_minutes = 1, practice_focus = "Takeoff" },   -- mixed case on purpose
        state = deck_state("late,mid,early", "heavy", { pending_bucket = "mid", pending_severity = "light" }),
    })
    local st = sim:state()
    h.check(st.focus == "takeoff" and st.card_origin == "custom" and st.armed,
        "a focus from the config is honoured (case-insensitive) and arms a practice card (%s)", st.card_bucket)
    h.check(sim:saved_state().pending_bucket == "mid",
        "a held-over deck card from an earlier session is left alone, not resumed and not cleared")

    sim:run(20)
    sim:liftoff()
    sim:climb(700, 60, function() return st.failure_triggered end)
    if not st.failure_triggered then sim:climb(0, 60, function() return st.failure_triggered end) end
    h.check(st.failure_triggered, "the practice card fires (%s)", st.card_bucket)
    h.check(sim:saved_state().pending_bucket == "mid",
        "firing it does not clear the deck's held-over card")

    sim:climb(0, 125)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "fired" and rows[1].notes:find("practice=takeoff", 1, true) ~= nil
        and rows[1].notes:find("ended=", 1, true) ~= nil,
        "the history row is tagged practice=takeoff and keeps the recorder's notes (%s)",
        rows[1] and rows[1].notes or "no row")
end }
-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "practice: a fixed severity and a fixed engine", run = function(h)
    local sim = h.boot({
        cfg = { clean_flight_chance = 0, practice_severity = "total", practice_engine = 2 },
        state = deck_state("late,mid,early", "light"),
    })
    local st = sim:state()
    h.check(st.card_origin == "custom" and st.card_severity == "total" and st.target_engine == 1
        and st.reduction_amount == 1,
        "total on engine 2: %s, engine index %d, %.0f%% reduction",
        st.card_severity, st.target_engine, st.reduction_amount * 100)
    local ok = true
    for _ = 1, 30 do
        sim:draw_gui("Draw New Scenario Card")
        if st.card_severity ~= "total" or st.target_engine ~= 1 then ok = false end
    end
    h.check(ok, "30 re-deals later it is still total on engine 2")
    local text = sim:draw_gui()
    h.check(text:find("Practice: Surprise me, engine 2, total", 1, true) ~= nil,
        "the summary line says so: Practice: Surprise me, engine 2, total")
    h.check(sim:saved_state().deck == "late,mid,early",
        "and the saved deck has not been touched (%s)", tostring(sim:saved_state().deck))
end }

S[#S + 1] = { name = "practice: pinning the engine alone leaves the deck in charge", run = function(h)
    local sim = h.boot({ cfg = { clean_flight_chance = 0, practice_engine = 1 }, state = deck_state("late,mid,early", "heavy") })
    local st = sim:state()
    h.check(st.card_origin == "deck" and st.pending_bucket == "early" and st.target_engine == 0,
        "an engine choice alone is still Surprise me: a deck card, held over, on engine 1")
    local ok = true
    for _ = 1, 20 do
        sim:draw_gui("Draw New Scenario Card")
        if st.target_engine ~= 0 or st.card_origin ~= "deck" then ok = false end
    end
    h.check(ok, "20 re-deals later it is still engine 1, from the deck")
    sim:run(20)
    sim:new_flight(false)
    sim:run(15)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "expired" and rows[1].notes:find("eng=1", 1, true) ~= nil
        and rows[1].notes:find("practice=", 1, true) == nil,
        "a pin that was honoured is tagged eng=1, with no practice= (it is still the deck): %s",
        rows[1] and rows[1].notes or "no row")
end }

S[#S + 1] = { name = "practice: a single-engine aircraft has no engine choice", run = function(h)
    local sim = h.boot({ engines = 1, cfg = { practice_engine = 2 }, state = deck_state("late,mid,early", "heavy") })
    local st = sim:state()
    h.check(st.target_engine == 0, "a pin the aircraft cannot honour is ignored (engine index %d)", st.target_engine)
    sim:draw_gui("Practice focus...")
    local text = sim:draw_gui()
    h.check(text:find("Which engine", 1, true) == nil and text:find("Engine 2", 1, true) == nil
        and text:find("Any severity", 1, true) ~= nil,
        "the panel offers focus and severity but no engine choice")
    sim:run(20)
    sim:new_flight(false)           -- the unfired card expires; its row must not claim a pin that was ignored
    sim:run(15)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "expired" and rows[1].notes:find("eng=", 1, true) == nil,
        "and the history row does not claim an engine pin that was ignored (%s)", rows[1] and rows[1].notes or "no row")
end }

S[#S + 1] = { name = "practice: nonsense in the config is ignored and logged", run = function(h)
    local sim = h.boot({
        cfg = { practice_focus = "bogus", practice_severity = "nope", practice_engine = "abc" },
        state = deck_state("late,mid,early", "heavy"),
    })
    local st = sim:state()
    h.check(st.focus == "any" and st.pref_severity == "any" and st.pref_engine == 0 and st.card_origin == "deck",
        "all three fall back to their defaults: the deck as before")
    h.check(sim:logged("unknown practice_focus 'bogus'") ~= nil and sim:logged("unknown practice_severity 'nope'") ~= nil
        and sim:logged("unknown practice_engine 'abc'") ~= nil, "and each is logged")
end }

S[#S + 1] = { name = "practice: a fault in the practice code falls back to the deck", run = function(h)
    local sim = h.boot({ cfg = { clean_flight_chance = 0 }, state = deck_state("late,mid,early", "heavy") })
    local st = sim:state()
    package.loaded["reo_deck"].draw_practice_card = function() error("boom") end
    sim:draw_gui("Practice focus...")
    sim:draw_gui("Cruise")                                     -- the click
    h.check(st.focus == "cruise" and st.card_origin == "deck" and st.armed
        and sim:logged("practice card failed") ~= nil,
        "the card is dealt from the deck instead, armed, and the fault is logged (origin %s)", st.card_origin)
end }

S[#S + 1] = { name = "practice: changing it never touches a failure that is already running", run = function(h)
    local sim = h.boot({ cfg = { clean_flight_chance = 0, session_minutes = 1 }, state = deck_state("late,mid,early", "total") })
    local st = sim:state()
    sim:run(20)
    sim:liftoff()
    sim:climb(0, 40, function() return st.failure_triggered end)
    h.check(st.failure_triggered, "an early card fires (%s)", st.card_bucket)
    local bucket = st.card_bucket
    sim:draw_gui("Practice focus...")
    sim:draw_gui("Cruise")                                     -- the click
    h.check(st.focus == "cruise" and st.failure_triggered and _G.THROTTLE_OVERRIDE == 1 and st.card_bucket == bucket,
        "the failure keeps running (override still on, card still %s) and the choice waits for the next card", bucket)
end }
-- ----------------------------------------------------------------------------
-- Dead-engine mode: a "total" failure made a REAL engine failure. The deck is rigged
-- so the first card is `early` (it fires 3-15 s after liftoff in a 1-minute session)
-- and the severity is total.

local function engfai(engine) return "sim/operation/failures/rel_engfai" .. engine end

-- Boot, take off and let the card fire. `o` overrides the config / state / options.
local function fly_to_failure(h, o)
    o = o or {}
    local cfg = { clean_flight_chance = 0, session_minutes = 1, total_failure_mode = "dead" }
    for k, v in pairs(o.cfg or {}) do cfg[k] = v end
    local sim = h.boot({ cfg = cfg, state = o.state or deck_state("late,mid,early", o.severity or "total"),
        set_fails = o.set_fails })
    local st = sim:state()
    sim:run(20)
    sim:liftoff()
    sim:climb(0, 40, function() return st.failure_triggered end)
    return sim, st
end

S[#S + 1] = { name = "dead engine: a total failure becomes a real engine failure", run = function(h)
    local sim = h.boot({ cfg = { clean_flight_chance = 0, session_minutes = 1, total_failure_mode = "dead" },
        state = deck_state("late,mid,early", "total") })
    local st = sim:state()
    h.check(st.total_mode == "dead" and #sim.set_calls == 0,
        "armed in dead mode, and nothing has been touched yet (%d set calls)", #sim.set_calls)

    sim:run(20)
    sim:liftoff()
    sim:climb(0, 40, function() return st.failure_triggered end)
    local name = engfai(st.target_engine)
    h.check(st.failure_triggered and sim.failures[name] == 6 and st.dead_engine == st.target_engine,
        "firing sets %s to 6 and the script remembers it (engine index %d)", name, st.target_engine)
    h.check(#sim.set_calls == 1 and sim:logged("REAL engine failure on engine") ~= nil
        and sim:logged("reads back 6") ~= nil, "exactly one set() call, logged with its read-back")
    h.check(sim:saved_state().dead_engine == tostring(st.target_engine),
        "and the state file records it, so a reload can find it (%s)", tostring(sim:saved_state().dead_engine))
    h.check(_G.THROTTLE_OVERRIDE == 1 and _G.THROTTLE_RATIO_USE[st.target_engine] == 0,
        "the throttle clamp keeps running as well (it is moot on a dead engine)")

    sim:climb(0, 125)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].outcome == "fired" and rows[1].notes:find("fail=dead", 1, true) ~= nil
        and rows[1].notes:find("ended=", 1, true) ~= nil,
        "the history row is tagged fail=dead and keeps the recorder's notes (%s)", rows[1] and rows[1].notes or "no row")

    sim:draw_gui("Clear Failure / Reset")
    h.check(sim.failures[name] == 0 and st.dead_engine == nil and sim:saved_state().dead_engine == "none"
        and sim:logged("failure released") ~= nil,
        "Clear releases it (%s back to 0), forgets it, and clears the state file", name)
end }

S[#S + 1] = { name = "dead engine: the default is idle power and touches nothing", run = function(h)
    local sim, st = fly_to_failure(h, { cfg = { total_failure_mode = "idle" } })
    h.check(st.failure_triggered and #sim.set_calls == 0 and st.dead_engine == nil,
        "an idle-mode total failure fires without a single set() call")
    sim:climb(0, 125)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].notes:find("fail=dead", 1, true) == nil,
        "and its history row is not tagged fail=dead")
end }

S[#S + 1] = { name = "dead engine: only a failure that takes all the power", run = function(h)
    local a, sa = fly_to_failure(h, { severity = "heavy" })
    h.check(sa.failure_triggered and #a.set_calls == 0, "a heavy failure stays a throttle failure in dead mode")
    a:close()
    local b, sb = fly_to_failure(h, { cfg = { max_reduction = 0.9 } })
    h.check(sb.failure_triggered and #b.set_calls == 0 and sb.reduction_amount < 0.999,
        "max_reduction 0.9 means no full loss, so no real failure (reduction %.2f)", sb.reduction_amount)
    b:close()
    local c, sc = fly_to_failure(h, { severity = "heavy", cfg = { min_reduction = 1.0 } })
    h.check(sc.failure_triggered and sc.reduction_amount >= 0.999 and #c.set_calls == 1,
        "with min_reduction raised to 1.0 even a heavy card takes all the power, so it is a real failure (%.2f)",
        sc.reduction_amount)
end }

S[#S + 1] = { name = "dead engine: a set() that will not take falls back to idle power", run = function(h)
    local sim, st = fly_to_failure(h, { set_fails = { engfai(0), engfai(1) } })
    h.check(st.failure_triggered and st.dead_engine == nil and _G.THROTTLE_OVERRIDE == 1
        and sim:logged("could not set sim/operation/failures/rel_engfai") ~= nil,
        "the failure still happens, as idle power, and the problem is logged")
    sim:climb(0, 125)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].notes:find("fail=dead", 1, true) == nil,
        "and the row is not claimed as a dead engine")
end }
-- ----------------------------------------------------------------------------
S[#S + 1] = { name = "dead engine: it never outlives the card that caused it", run = function(h)
    -- Replaced by Draw New Scenario Card
    local a, sa = fly_to_failure(h)
    local name = engfai(sa.target_engine)
    h.check(a.failures[name] == 6, "a real failure is active on engine index %d", sa.target_engine)
    a:draw_gui("Draw New Scenario Card")
    h.check(a.failures[name] == 0 and sa.dead_engine == nil and sa.armed and not sa.failure_triggered,
        "Draw New Scenario Card lets it go and arms a fresh card")
    a:close()

    -- A new flight (reposition / reload of the situation)
    local b, sb = fly_to_failure(h)
    name = engfai(sb.target_engine)
    -- The re-arm that follows a new flight releases it as well, so hold that off to see
    -- the new-flight branch do it on its own: otherwise the dead engine would sit on the
    -- new flight's ramp until the next arming tick (several seconds).
    b.sometimes_every = 1e9
    b.sometimes_acc = 0
    b:new_flight(false)
    b:run(3)
    h.check(b.failures[name] == 0 and sb.dead_engine == nil and not sb.initialized,
        "a new flight lets it go at once, before anything re-arms")
    b:close()

    -- Disable (Normal Flight)
    local c, sc = fly_to_failure(h)
    name = engfai(sc.target_engine)
    c:draw_gui("Disable (Normal Flight)")
    h.check(c.failures[name] == 0 and sc.dead_engine == nil,
        "Disable (Normal Flight) lets it go, so the engine is not left dead under a script that is switched off")
end }

S[#S + 1] = { name = "dead engine: a reloaded script releases what the last run left behind", run = function(h)
    -- The state file says engine index 1 was failed and never released (the script was
    -- reloaded, or X-Plane quit, during the failure).
    local sim = h.boot({ cfg = { clean_flight_chance = 0 },
        state = deck_state("late,mid,early", "heavy", { dead_engine = 1 }) })
    local st = sim:state()
    h.check(#sim.set_calls == 1 and sim.set_calls[1].name == engfai(1) and sim.set_calls[1].value == 0
        and st.dead_engine == nil and sim:saved_state().dead_engine == "none",
        "a reload sets %s back to 0 (once), forgets it and re-saves the file", engfai(1))
    h.check(sim:logged("engine 2 failure released") ~= nil, "and says so in the log")

    local clean = h.boot({ cfg = { clean_flight_chance = 0 }, state = deck_state("late,mid,early", "heavy") })
    h.check(#clean.set_calls == 0, "with no marker a normal start never touches a failure dataref")

    -- Even when this run is disabled, so it never arms: the failure must not be held
    -- under a script that has switched itself off.
    local off = h.boot({ cfg = { enabled = "false" },
        state = deck_state("late,mid,early", "heavy", { dead_engine = 0 }) })
    h.check(#off.set_calls == 1 and off.set_calls[1].name == engfai(0) and off.set_calls[1].value == 0
        and not off:state().armed,
        "a reload with enabled = false still releases it at load, though the script never arms")
end }

S[#S + 1] = { name = "dead engine: the panel choice, and what it does and does not change", run = function(h)
    local sim = h.boot({ cfg = { clean_flight_chance = 0, session_minutes = 1 },
        state = deck_state("late,mid,early", "total") })
    local st = sim:state()
    h.check(st.total_mode == "idle", "starts as idle power")
    local card = st.card_bucket

    sim:draw_gui("Practice focus...")
    sim:draw_gui("Dead engine")                       -- the click
    local text = sim:draw_gui()
    h.check(st.total_mode == "dead" and st.card_bucket == card and st.armed
        and text:find("(o) Dead engine", 1, true) ~= nil and text:find("Practice: Surprise me, dead engine", 1, true) ~= nil,
        "Dead engine is chosen without re-dealing the armed card, and the panel and summary say so")

    sim:run(20)
    sim:liftoff()
    sim:climb(0, 40, function() return st.failure_triggered end)
    h.check(st.failure_triggered and sim.failures[engfai(st.target_engine)] == 6,
        "a card that was already armed fires as a real engine failure")

    sim:draw_gui("Idle power")                        -- the click: must not undo a running failure
    h.check(st.total_mode == "idle" and sim.failures[engfai(st.target_engine)] == 6 and st.dead_engine ~= nil,
        "switching back to Idle power leaves the running failure as it is (it keeps the kind it started as)")
end }

S[#S + 1] = { name = "dead engine: a running idle failure is not turned into a real one", run = function(h)
    local sim, st = fly_to_failure(h, { cfg = { total_failure_mode = "idle" } })
    sim:draw_gui("Practice focus...")
    sim:draw_gui("Dead engine")
    h.check(st.total_mode == "dead" and #sim.set_calls == 0 and st.dead_engine == nil,
        "choosing Dead engine mid-failure changes nothing that is running; it applies to the next card")
end }

S[#S + 1] = { name = "dead engine: the config key", run = function(h)
    local a = h.boot({ cfg = { total_failure_mode = "Dead" }, state = deck_state("late,mid,early", "total") })
    h.check(a:state().total_mode == "dead", "'Dead' (any case) in the config selects dead mode")
    a:close()
    local b = h.boot({ cfg = { total_failure_mode = "bogus" }, state = deck_state("late,mid,early", "total") })
    h.check(b:state().total_mode == "idle" and b:logged("unknown total_failure_mode 'bogus'") ~= nil,
        "anything else is ignored, logged, and means idle power")
end }

-- ----------------------------------------------------------------------------
-- The debrief window. Show Debrief is a button inside the settings window's builder,
-- and calling float_wnd_create from there crashed X-Plane on 2026-11-27 (an access
-- violation inside FlyWithLua.xpl, the instant it was clicked). The fake sim records
-- any window created or destroyed while a builder runs, so these fail on that code.

local DEBRIEF_TITLE = "Engine Failure Debrief"
local SETTINGS_TITLE = "Random Engine Failure Settings"

local function has_button(sim, label)
    for _, b in ipairs(sim.buttons) do if b == label then return true end end
    return false
end

S[#S + 1] = { name = "debrief: the button asks, and the window is made on a later frame", run = function(h)
    local sim = fly_to_failure(h, { cfg = { total_failure_mode = "idle" } })
    sim:climb(0, 125)                       -- let the recorder's window close

    sim:draw_gui()
    h.check(has_button(sim, "Show Debrief"), "the settings window offers Show Debrief once a failure is recorded")
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 0, "and there is no debrief window yet")

    sim:draw_gui("Show Debrief")            -- the click, made inside the settings builder
    h.check(#sim.window_violations == 0, "the click makes no window inside the builder (%s)",
        sim.window_violations[1] or "none")
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 0 and sim:logged("debrief: window requested") ~= nil,
        "it only asks: the request is logged and the window is not made yet")

    sim:step()                              -- the next frame, outside every builder
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 1 and #sim.window_violations == 0,
        "the next frame makes exactly one debrief window (%d window, %d violations)",
        sim:windows_titled(DEBRIEF_TITLE), #sim.window_violations)

    local text = sim:draw_windows()
    h.check(sim:logged("debrief drawing failed") == nil, "its first frame draws without a fault")
    h.check(#sim.bad_imgui == 0, "and every coordinate it hands to ImGui is a finite number (%s)",
        sim.bad_imgui[1] or "ok")
    h.check(text:find("Engine %d failure") ~= nil and text:find("Heading deviation", 1, true) ~= nil
        and text:find("Indicated airspeed", 1, true) ~= nil and text:find("Height above ground", 1, true) ~= nil,
        "the numbers and all three graph titles are drawn")
    h.check((sim.imgui_calls.DrawList_AddRectFilled or 0) == 3 and (sim.imgui_calls.DrawList_AddLine or 0) > 50,
        "three graphs are drawn (%d backgrounds, %d line segments)",
        sim.imgui_calls.DrawList_AddRectFilled or 0, sim.imgui_calls.DrawList_AddLine or 0)
    h.check(sim:logged("debrief first frame: height graph") ~= nil
        and sim:logged("debrief first frame: window complete") ~= nil,
        "the first frame leaves breadcrumbs in the log, so a native crash can be located")
    local crumbs = sim:count_logged("debrief first frame")
    sim:draw_windows()
    h.check(sim:count_logged("debrief first frame") == crumbs, "later frames log nothing")

    sim:draw_gui("Show Debrief"); sim:step()
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 1, "asking again while it is open does not make a second window")

    sim:draw_windows("Close Debrief")
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 1 and #sim.window_violations == 0,
        "Close Debrief only asks too: the window is still there inside the builder")
    sim:step()
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 0 and #sim.window_violations == 0, "and it is gone on the next frame")

    sim:draw_gui("Show Debrief"); sim:step(); sim:draw_windows()
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 1 and #sim.window_violations == 0
        and sim:count_logged("debrief first frame: window complete") == 2,
        "it can be opened again, with fresh breadcrumbs")

    -- The X in the window's corner: the sim has already destroyed it when it calls us.
    for handle, w in pairs(sim.windows) do
        if w.title == DEBRIEF_TITLE then sim.windows[handle] = nil; _G[w.onclose](handle) end
    end
    sim:draw_gui("Show Debrief"); sim:step()
    h.check(sim:windows_titled(DEBRIEF_TITLE) == 1 and #sim.window_violations == 0,
        "after the X it can be opened once more")
end }

S[#S + 1] = { name = "debrief: a fault making the window never reaches the failure logic", run = function(h)
    local sim = fly_to_failure(h, { cfg = { total_failure_mode = "idle" } })
    sim:climb(0, 125)
    _G.float_wnd_create = function() error("FlyWithLua refuses") end
    sim:draw_gui("Show Debrief")
    local ok, err = pcall(sim.step, sim)
    h.check(ok, "the frame that tries to make it does not throw (%s)", tostring(err))
    h.check(sim:logged("debrief window housekeeping failed") ~= nil, "the fault is logged")
    local n = sim:count_logged("housekeeping failed")
    local ran = pcall(sim.run, sim, 5)
    h.check(ran and sim:count_logged("housekeeping failed") == n and sim:windows_titled(DEBRIEF_TITLE) == 0,
        "the frames after it run normally and it is not retried every frame")
end }

S[#S + 1] = { name = "settings window: Hide Window only asks, from inside its builder", run = function(h)
    local sim = h.boot({ cfg = { clean_flight_chance = 0 }, state = deck_state("late,mid,early", "light") })
    h.check(sim:windows_titled(SETTINGS_TITLE) == 1, "the settings window is open after loading")
    sim:draw_gui("Hide Window")
    h.check(sim:windows_titled(SETTINGS_TITLE) == 1 and #sim.window_violations == 0,
        "the click does not destroy it inside the builder (%s)", sim.window_violations[1] or "none")
    sim:step()
    h.check(sim:windows_titled(SETTINGS_TITLE) == 0 and #sim.window_violations == 0,
        "the next frame destroys it")
    _G.open_settings_window()
    h.check(sim:windows_titled(SETTINGS_TITLE) == 1 and #sim.window_violations == 0,
        "and the menu entry opens it again, from outside any builder")
end }

-- ----------------------------------------------------------------------------
-- X-Plane pulls the prop handle of an engine it has just failed (seen 2026-11-27: the
-- handle went 0.14 -> 0.00 in the sample where the engine stopped, and the recorder
-- logged that as the pilot's reaction, "prop 1 at 0.3 s"). The sim's own move must not
-- be credited; the pilot's own inputs, before or after, must still be.

local PROP_PATH = "sim/cockpit2/engine/actuators/prop_ratio"
local RUN_PATH = "sim/flightmodel/engine/ENGN_running"
local PROPMODE_PATH = "sim/cockpit2/engine/actuators/prop_mode"
local RUDDER_PATH = "sim/cockpit2/controls/yoke_heading_ratio"

-- Props set for the climb on both engines, both running, then climb until the card fires.
local function fly_with_props(h, o)
    o = o or {}
    local sim = h.boot({
        cfg = { clean_flight_chance = 0, session_minutes = 1, total_failure_mode = o.mode or "dead",
            grade_window_seconds = 20 },
        state = deck_state("late,mid,early", "total"), missing = o.missing })
    local st = sim:state()
    local pm = sim.tables[PROPMODE_PATH]
    for i = 0, 1 do
        sim.tables[PROP_PATH][i] = 0.14
        sim.tables[RUN_PATH][i] = 1
        if pm then pm[i] = 1 end
    end
    sim:run(20)
    sim:liftoff()
    sim:climb(0, 40, function() return st.failure_triggered end)
    return sim, st, st.target_engine
end

local function trace_lines(sim)
    local lines = {}
    for l in (sim:read("random_engine_out.lasttrace.csv") or ""):gmatch("[^\r\n]+") do lines[#lines + 1] = l end
    return lines
end

S[#S + 1] = { name = "recorder: the sim's own pull on the dead engine's prop is not the pilot's reaction", run = function(h)
    local sim, st, fe = fly_with_props(h)
    h.check(st.failure_triggered and st.dead_engine == fe, "a real failure on engine index %d fired", fe)
    -- The sim's response, in the very next frame: the engine stops, its prop handle is pulled
    -- back and the prop reads as feathered. The pilot does nothing at all for three seconds.
    sim.tables[RUN_PATH][fe] = 0
    sim.tables[PROP_PATH][fe] = 0.0
    sim.tables[PROPMODE_PATH][fe] = 0
    sim:climb(0, 3)
    sim:set(RUDDER_PATH, 0.5)               -- the pilot's first real input
    sim:climb(0, 2)
    sim.tables[PROP_PATH][fe] = 0.9         -- and later the pilot does move that prop
    sim:climb(0, 30)

    local res = package.loaded["reo_recorder"].get_result()
    h.check(res ~= nil, "the recording finished")
    h.check(res and res.first_action == "rudder" and res.reaction_t >= 2.7 and res.reaction_t <= 3.6,
        "the reaction is the pilot's rudder at about 3 s, not the sim's prop pull (%s at %.2f s)",
        res and res.first_action or "none", res and res.reaction_t or -1)
    local late
    for _, e in ipairs(res and res.events or {}) do
        if e.kind == "prop_moved" and e.engine == fe then late = e.t end
    end
    h.check(late ~= nil and late >= 4.7 and late <= 5.6,
        "the pilot's own prop move on that engine, after the settle time, still counts (+%.1f s)", late or -1)
    local rows = sim:history()
    h.check(#rows == 1 and rows[1].notes:find("first=rudder", 1, true) ~= nil
        and tonumber(rows[1].reaction_s) >= 2.7, "and the history row says so (%s)", rows[1] and rows[1].notes or "no row")

    local lines = trace_lines(sim)
    h.check(lines[1] and lines[1]:match(",propmode_failed$") ~= nil, "the trace has a propmode_failed column")
    h.check(lines[2] and lines[2]:match("([^,]*)$") == "1" and lines[#lines]:match("([^,]*)$") == "0",
        "and it shows the prop go from normal (1) to feathered (0): %s -> %s",
        lines[2] and lines[2]:match("([^,]*)$") or "?", lines[#lines] and lines[#lines]:match("([^,]*)$") or "?")
end }

S[#S + 1] = { name = "recorder: on an engine that keeps running a prop move is still the pilot's reaction", run = function(h)
    local sim, st, fe = fly_with_props(h, { mode = "idle" })
    sim:climb(0, 0.6)                        -- the engine is still running: nothing from the sim
    sim.tables[PROP_PATH][fe] = 0.0          -- the pilot pulls that prop back
    sim:climb(0, 30)
    local res = package.loaded["reo_recorder"].get_result()
    h.check(res and res.first_action == string.format("prop %d", fe + 1) and res.reaction_t <= 1.5,
        "an idle-power failure keeps the prop pull as the reaction (%s at %.2f s)",
        res and res.first_action or "none", res and res.reaction_t or -1)
end }

S[#S + 1] = { name = "recorder: a build without prop_mode loses only that trace column", run = function(h)
    local sim, st, fe = fly_with_props(h, { missing = { PROPMODE_PATH } })
    sim:climb(0, 30)
    h.check(package.loaded["reo_recorder"].get_result() ~= nil and #sim:history() == 1,
        "the recorder still records and writes its history row")
    h.check(sim:logged("could not bind") == nil, "and nothing is logged as a failed binding")
    local lines = trace_lines(sim)
    h.check(#lines > 100 and lines[2]:match(",$") ~= nil and lines[#lines]:match(",$") ~= nil,
        "the trace is complete and the propmode_failed cell is simply empty (%d lines; row 2 ends %q; last row ends %q)",
        #lines, (lines[2] or ""):sub(-8), (lines[#lines] or ""):sub(-8))
end }

return S
