-- reo_gui.lua — the in-sim settings panel and its window lifecycle.
--
-- FlyWithLua has no do_on_imgui callback (an earlier version of this script
-- probed for one and silently ran without a GUI for months). NG+ 2.8+ creates
-- ImGui windows with float_wnd_create and calls a named builder function with
-- (wnd, x, y); the builder draws contents only and must not call
-- imgui.Begin/imgui.End, because FlyWithLua owns the frame.
--
-- The builder has to be reachable as a global by name, so the loader registers a
-- thin global shim that calls M.build().

local M = {}

local reo, cfg, state, util

local settings_wnd = nil
local want_close = false -- Destroying a window inside its own builder is unsafe,
                         -- so the close button sets this and housekeeping() does
                         -- the destroying a frame later.

-- Practice focus. The choices live in `state` (see main.lua); this only draws them
-- and hands a change to reo.actions.set_practice, which replaces the card in play.
local practice_open = false -- the choices are hidden until asked for, to keep the window small
local practice_dead = false -- set if drawing them ever throws; the rest of the window carries on

-- Breathing room. imgui.Dummy is the one spacing call the bundled imgui_demo.lua
-- exercises, so it is known to exist in this FlyWithLua. The style-stack calls
-- (PushStyleVar and friends) are deliberately not used: a push left unbalanced by
-- an error halfway through the window is not worth risking for a few pixels.
local function gap(px)
    if imgui.Dummy then imgui.Dummy(0, px or 8) end
end

-- A break between groups: a little space, a rule, a little space.
local function rule()
    gap(4)
    imgui.Separator()
    gap(4)
end

-- Stay on the same row as the previous widget, with a wider gap than the single
-- default one, so a row of radio buttons does not read as one run-on line.
local function beside(px)
    imgui.SameLine()
    if imgui.Dummy then
        imgui.Dummy(px or 14, 0)
        imgui.SameLine()
    end
end

local function practice_summary()
    local def = reo.deck.FOCUS[state.focus]
    local parts = { def and def.label or tostring(state.focus) }
    if state.pref_engine ~= 0 then parts[#parts + 1] = "engine " .. string.format("%d", state.pref_engine) end
    if state.pref_severity ~= "any" then parts[#parts + 1] = state.pref_severity end
    if state.total_mode == "dead" then parts[#parts + 1] = "dead engine" end
    return table.concat(parts, ", ")
end

-- Labels are unique across the whole window on purpose: ImGui identifies a widget
-- by its label, so two radio buttons both called "Any" would act as one.
local function build_practice()
    local deck = reo.deck
    local focus, engine, severity = state.focus, state.pref_engine, state.pref_severity
    local nf, ne, ns = focus, engine, severity

    gap()
    imgui.TextUnformatted("Focus for the next card:")
    for _, id in ipairs(deck.FOCUS_ORDER) do
        if imgui.RadioButton(deck.FOCUS[id].label, focus == id) then nf = id end
    end

    local n = math.max(0, NUM_ENGINES or 0)
    if n >= 2 then
        gap()
        imgui.TextUnformatted("Which engine:")
        if imgui.RadioButton("Either engine", engine == 0) then ne = 0 end
        for i = 1, math.min(n, 4) do
            beside()
            if imgui.RadioButton("Engine " .. i, engine == i) then ne = i end
        end
    end

    gap()
    imgui.TextUnformatted("How bad:")
    if imgui.RadioButton("Any severity", severity == "any") then ns = "any" end
    beside()
    if imgui.RadioButton("Light", severity == "light") then ns = "light" end
    if imgui.RadioButton("Heavy", severity == "heavy") then ns = "heavy" end
    beside()
    if imgui.RadioButton("Total", severity == "total") then ns = "total" end

    if nf ~= focus or ne ~= engine or ns ~= severity then
        reo.actions.set_practice(nf, ne, ns)
    end

    gap()
    imgui.TextUnformatted("Takes effect at once. Surprise me, with the rest")
    imgui.TextUnformatted("on its default, is the saved deck as always.")

    -- How a "total" failure is made. Read when the card fires, so it needs no re-deal.
    gap()
    imgui.TextUnformatted("A total failure is:")
    local mode = state.total_mode
    if imgui.RadioButton("Idle power", mode == "idle") then reo.actions.set_total_mode("idle") end
    beside()
    if imgui.RadioButton("Dead engine", mode == "dead") then reo.actions.set_total_mode("dead") end
    imgui.TextUnformatted("Dead engine really stops it: it stays dead until")
    imgui.TextUnformatted("cleared, and then you restart it yourself.")
    gap()
end

-- Draws the panel contents. Called by FlyWithLua via the global shim.
function M.build(wnd, x, y)
    -- Master enable/disable — the in-sim way to fly a normal (no-failure) session.
    if state.script_enabled then
        if imgui.Button("Disable (Normal Flight)") then
            reo.actions.disable()
        end
    else
        if imgui.Button("Enable (Arm Failure)") then
            reo.actions.enable()
        end
    end

    if imgui.Button("Draw New Scenario Card") then
        -- Honour the label: a manual reroll really does deal a different card,
        -- with any held-over one put back in the deck rather than binned.
        reo.actions.draw_new()
    end

    rule()

    if state.failure_triggered then
        imgui.TextUnformatted("STATUS: FAILURE ACTIVE!")
        imgui.TextUnformatted("Engine: " .. (state.target_engine + 1))
        if imgui.Button("Clear Failure / Reset") then
            reo.actions.clear()
        end
    else
        if not state.script_enabled then
            imgui.TextUnformatted("STATUS: DISABLED (normal flight)")
        elseif not state.initialized then
            imgui.TextUnformatted("STATUS: Waiting for engines to initialize...")
        elseif cfg.require_airborne and not state.airborne then
            imgui.TextUnformatted("STATUS: Armed — clock starts at liftoff.")
        else
            -- Deliberately vague: knowing the countdown is what made the old
            -- behaviour predictable. Flip debug_reveal to get the numbers back.
            imgui.TextUnformatted(string.format("STATUS: Flying for %.1f min. Anything could happen.",
                state.flight_elapsed / 60))
        end
    end

    -- One line saying what is chosen, and a button for the choices. Drawn inside a
    -- pcall so a fault here can never take the rest of the window with it.
    rule()
    imgui.TextUnformatted("Practice: " .. practice_summary())
    if imgui.Button(practice_open and "Hide practice options" or "Practice focus...") then
        practice_open = not practice_open
    end
    if practice_open and not practice_dead then
        local ok, err = pcall(build_practice)
        if not ok then
            practice_dead = true
            logMsg("Random Engine Failure: practice panel failed (that section is switched off): " ..
                tostring(err))
        end
    end

    rule()
    imgui.TextUnformatted("Config (random_engine_out.cfg, or edit defaults):")
    imgui.TextUnformatted(string.format("Session: %.0f min | Clean flights: %.0f%%",
        cfg.session_minutes, cfg.clean_flight_chance * 100))
    imgui.TextUnformatted(string.format("Quiet time after liftoff: %.1f min", cfg.start_delay_minutes))
    if cfg.failure_deadline_minutes > 0 then
        imgui.TextUnformatted(string.format("Fires by: %.1f min of flight at the latest",
            cfg.failure_deadline_minutes))
    end
    imgui.TextUnformatted(string.format("Reduction: %.0f%% - %.0f%%",
        cfg.min_reduction * 100, cfg.max_reduction * 100))
    -- Only whether they are in the deck, never whether one is armed or when.
    imgui.TextUnformatted("Takeoff failures: " .. (reo.deck.takeoff_enabled() and "on" or "off"))
    imgui.TextUnformatted(string.format("Flights flown: %d", state.flights_flown))

    if cfg.debug_reveal then
        rule()
        imgui.TextUnformatted("-- DEBUG REVEAL (spoilers) --")
        imgui.TextUnformatted(string.format("Card: %s / %s", state.card_bucket, state.card_severity))
        if state.armed and not state.failure_triggered then
            if state.target_height_ft then
                -- A takeoff card: no countdown, it waits for the climb.
                imgui.TextUnformatted(string.format("Fires climbing through %.0f ft AGL",
                    state.target_height_ft))
                imgui.TextUnformatted(string.format("Height now: %.0f ft AGL%s",
                    state.last_height_ft, state.have_ground and "" or " (no ground seen)"))
            else
                imgui.TextUnformatted(string.format("Fires at %.1f min (%.1f min to go)",
                    state.target_elapsed / 60,
                    math.max(0, (state.target_elapsed - state.flight_elapsed) / 60)))
            end
            imgui.TextUnformatted(string.format("Target engine: %d", state.target_engine + 1))
        elseif state.clean_flight then
            imgui.TextUnformatted("Clean flight — nothing armed.")
        end
        imgui.TextUnformatted(string.format("Cards left: %d timing, %d severity",
            #state.deck, #state.severity_deck))
        imgui.TextUnformatted(string.format("Held over: %s / %s",
            state.pending_bucket, state.pending_severity))
    end

    -- Flight recorder: progress while it is measuring, then a one-line result and
    -- the way into the debrief graphs. Both are optional modules, so guard them.
    local rec = reo.recorder
    if rec then
        local recording = rec.status_text()
        if recording then
            rule()
            imgui.TextUnformatted(recording)
        elseif rec.has_result() then
            rule()
            imgui.TextUnformatted(rec.last_summary() or "Last event recorded.")
            if reo.debrief and imgui.Button("Show Debrief") then
                -- Only asks. The window is made on a later frame, outside this
                -- builder: creating one from in here crashed X-Plane (2026-11-27).
                reo.debrief.open()
            end
        end
    end

    gap(10)
    if imgui.Button("Hide Window") then
        want_close = true
    end
end

function M.open()
    if settings_wnd ~= nil then return end
    if type(float_wnd_create) ~= "function" or imgui == nil then
        logMsg("Random Engine Failure: this FlyWithLua build has no ImGui window API — GUI unavailable.")
        return
    end
    -- 420 x 740: wide enough for a whole row of radio buttons with the wider gaps,
    -- and tall enough for the practice section open without a scrollbar. It was
    -- 340 x 520, which the first real use found cramped.
    settings_wnd = float_wnd_create(420, 740, 1, true)
    float_wnd_set_title(settings_wnd, "Random Engine Failure Settings")
    float_wnd_set_imgui_builder(settings_wnd, "engine_failure_gui")
    float_wnd_set_onclose(settings_wnd, "on_settings_window_closed")
end

function M.close()
    want_close = false
    if settings_wnd ~= nil then
        float_wnd_destroy(settings_wnd)
        settings_wnd = nil
    end
end

-- FlyWithLua calls this when the user clicks the window's X. The window is
-- already gone by then, so just drop our handle — destroying it again crashes.
function M.on_closed(wnd)
    settings_wnd = nil
    want_close = false
end

-- Cheap per-frame check for the deferred teardown above.
function M.housekeeping()
    if want_close then M.close() end
    -- The debrief window has the same restriction (no window may be created or
    -- destroyed from inside a builder), so both of its buttons are serviced from
    -- this per-frame hook.
    if reo.debrief then reo.debrief.housekeeping() end
end

function M.init(context)
    reo = context
    cfg = context.cfg
    state = context.state
    util = context.util
    return M
end

return M
