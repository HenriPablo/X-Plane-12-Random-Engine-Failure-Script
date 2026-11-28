-- reo_debrief.lua — the in-sim debrief window: graphs and numbers for the last
-- recorded failure (see reo_recorder.lua for how the data is captured).
--
-- It is a second floating window, opened from a button in the settings window.
-- It is never opened automatically: the pilot may be busy landing a crippled
-- aeroplane when the scoring window closes.
--
-- Graphs are drawn with imgui.DrawList_* primitives. Only calls that the
-- FlyWithLua demo scripts (imgui_demo.lua) use are used here: GetCursorScreenPos,
-- Dummy, DrawList_AddLine / AddRect / AddRectFilled, TextUnformatted. Text is
-- plain ASCII — the default ImGui font has no glyphs for anything fancier.
--
-- Like the settings window, the builder must not call imgui.Begin/End. Nor may a
-- window be CREATED or DESTROYED from inside any builder: the Show Debrief button
-- lives in the settings window's builder, and calling float_wnd_create from there
-- took X-Plane down on 2026-11-27 (an access violation inside FlyWithLua.xpl, the
-- instant the button was clicked). So the buttons only set want_open / want_close,
-- and housekeeping(), which runs from do_every_frame, does the work.
-- A drawing fault disables only this window, with one log line, rather than
-- throwing every frame.

local M = {}

local reo, cfg, state, util

local wnd = nil
local want_open = false
local want_close = false
local broken = false
local first_frame = false -- set when the window is made; see crumb()

-- ImGui packs colours as 0xAABBGGRR.
local COL = {
    bg = 0xFF1A1A1A,
    frame = 0xFF707070,
    zero = 0xFF909090,
    line = 0xFF40C0FF,   -- amber: the trace
    band = 0xFF40C040,   -- green: the standard band
    fail = 0xFF4040FF,   -- red: the moment of failure / Vmca
    event = 0xFFFFC840,  -- cyan: your actions
    ref = 0xFFFFA040,    -- blue: reference speed
}

local PLOT_HEIGHT = 90

-- One graph. o = { w, h, t, v, tmin, tmax, ymin, ymax, hlines, vlines }
-- hlines: { { v = value, col = colour }, ... }; vlines: { { t = time, col = colour }, ... }
local function plot(o)
    local x0, y0 = imgui.GetCursorScreenPos()
    imgui.Dummy(o.w, o.h)
    local x1, y1 = x0 + o.w, y0 + o.h
    local xs = o.w / (o.tmax - o.tmin)
    local ys = o.h / (o.ymax - o.ymin)

    local function px(t) return x0 + (t - o.tmin) * xs end
    local function py(v)
        if v < o.ymin then v = o.ymin elseif v > o.ymax then v = o.ymax end
        return y1 - (v - o.ymin) * ys
    end

    imgui.DrawList_AddRectFilled(x0, y0, x1, y1, COL.bg, 0)

    for _, hl in ipairs(o.hlines or {}) do
        if hl.v >= o.ymin and hl.v <= o.ymax then
            imgui.DrawList_AddLine(x0, py(hl.v), x1, py(hl.v), hl.col, 1)
        end
    end
    for _, vl in ipairs(o.vlines or {}) do
        if vl.t >= o.tmin and vl.t <= o.tmax then
            imgui.DrawList_AddLine(px(vl.t), y0, px(vl.t), y1, vl.col, 1)
        end
    end

    -- Decimate long traces so a 4 Hz, 140 s recording costs ~240 segments.
    local n = #o.t
    local stride = math.max(1, math.ceil(n / 240))
    local prev_x, prev_y
    for i = 1, n, stride do
        local cx, cy = px(o.t[i]), py(o.v[i])
        if prev_x then
            imgui.DrawList_AddLine(prev_x, prev_y, cx, cy, COL.line, 2)
        end
        prev_x, prev_y = cx, cy
    end

    imgui.DrawList_AddRect(x0, y0, x1, y1, COL.frame, 0)
end

local function series(samples, fn)
    local ts, vs = {}, {}
    for i = 1, #samples do
        ts[i] = samples[i].rel
        vs[i] = fn(samples[i])
    end
    return ts, vs
end

local function extent(vs)
    local lo, hi = vs[1], vs[1]
    for i = 2, #vs do
        if vs[i] < lo then lo = vs[i] end
        if vs[i] > hi then hi = vs[i] end
    end
    return lo, hi
end

local function event_label(e)
    if e.kind == "first_input" then return "first input: " .. (e.detail or "?") end
    if e.kind == "mixture_cut" then return string.format("mixture cut, engine %d", (e.engine or 0) + 1) end
    if e.kind == "prop_moved" then return string.format("prop lever moved, engine %d", (e.engine or 0) + 1) end
    if e.kind == "gear_up" then return "gear up" end
    if e.kind == "touchdown" then return "touchdown" end
    return e.kind
end

local function mark(ok)
    if ok then return "[ok]" end
    return "[MISS]"
end

-- Breadcrumbs for the first frame of each opening. A native crash cannot be caught
-- by pcall and leaves nothing behind but the log, so the last of these lines says
-- how far the drawing got.
local function crumb(what)
    if first_frame then logMsg("Random Engine Failure: debrief first frame: " .. what) end
end

local function draw_body(wnd_, res)
    local m = res.metrics
    if not m or m.n < 2 then
        imgui.TextUnformatted("The last event was too short to score (ended: " ..
            tostring(res.reason) .. ").")
        return
    end

    crumb("numbers")
    local width = 480
    local okd, dw = pcall(float_wnd_get_dimensions, wnd_)
    if okd and type(dw) == "number" then width = math.max(300, dw - 30) end

    local ev = res.ev or {}
    local band = res.params.hdg_band
    local ias_band = res.params.ias_band

    imgui.TextUnformatted(string.format("Engine %d failure (%s) in %s - recorded %.0f s, ended: %s",
        (res.failed_engine or 0) + 1, ev.severity or "?", ev.icao or "?", m.duration or 0,
        tostring(res.reason)))
    if res.outcome == "ap_flown" then
        imgui.TextUnformatted(string.format(
            "Autopilot was engaged for %.0f%% of the window - this event is NOT graded.", m.ap_pct))
    end
    imgui.Separator()

    -- ---- numbers ------------------------------------------------------------
    if m.hdg_dev_max then
        imgui.TextUnformatted(string.format("Heading: worst %.0f deg off %.0f, average %.1f deg  %s",
            m.hdg_dev_max, m.ref_hdg, m.hdg_dev_avg, mark(m.hdg_dev_max <= band)))
        if m.hdg_settled then
            imgui.TextUnformatted(string.format("   back within +/-%.0f deg after %.1f s and stayed there",
                band, m.hdg_settle_s or 0))
        else
            imgui.TextUnformatted(string.format("   still outside +/-%.0f deg at the end of the window", band))
        end
    else
        imgui.TextUnformatted("Heading: not scored - you were turning when the failure hit.")
    end

    if res.reaction_t then
        imgui.TextUnformatted(string.format("Reaction: first input %.1f s after the failure (%s)",
            res.reaction_t, res.first_action or "?"))
        if res.rudder_t then
            imgui.TextUnformatted(string.format("   first rudder input at %.1f s", res.rudder_t))
        end
    else
        imgui.TextUnformatted("Reaction: no control input detected in the window.")
    end

    if res.engines > 1 then
        if res.cut_engine ~= nil then
            if res.correct_engine then
                imgui.TextUnformatted("Mixture cut: the failed engine, first  [ok]")
            else
                imgui.TextUnformatted(string.format(
                    "Mixture cut: engine %d first - the failed engine was %d  [WRONG ENGINE]",
                    res.cut_engine + 1, (res.failed_engine or 0) + 1))
            end
        else
            imgui.TextUnformatted("Mixture cut: none seen in the window.")
        end
    end

    local speed = string.format("Airspeed: lowest %.0f kt", m.ias_min)
    if res.vmca then
        speed = speed .. string.format(" (Vmca %.0f kt  %s)", res.vmca, mark(m.ias_min >= res.vmca))
    end
    imgui.TextUnformatted(speed)
    if m.ias_target then
        if m.ias_in_band_pct then
            imgui.TextUnformatted(string.format(
                "   %s %.0f kt: reached at %.1f s, then %.0f%% of the time within +/-%.0f kt",
                res.ref_speed_source or "reference", m.ias_target, m.ias_reach_s or 0,
                m.ias_in_band_pct, ias_band))
        else
            imgui.TextUnformatted(string.format("   never got within +/-%.0f kt of %s %.0f kt",
                ias_band, res.ref_speed_source or "reference", m.ias_target))
        end
    else
        imgui.TextUnformatted("   no reference speed for this aircraft - speed discipline not scored.")
    end

    imgui.TextUnformatted(string.format("Altitude lost: %.0f ft   Bank: max %.0f deg   Ball: max %.1f",
        m.alt_loss_ft, m.max_bank, m.max_slip))
    imgui.Separator()

    -- ---- graphs -------------------------------------------------------------
    local samples = res.samples
    local tmin, tmax = samples[1].rel, samples[#samples].rel
    if tmax <= tmin then tmax = tmin + 1 end

    local vlines = { { t = 0, col = COL.fail } }
    for _, e in ipairs(res.events) do
        vlines[#vlines + 1] = { t = e.t, col = COL.event }
    end
    local span_text = string.format("%.0f s ... +%.0f s", tmin, tmax)

    -- 1. Heading deviation
    if m.hdg_valid and m.ref_hdg then
        crumb("heading graph")
        local ts, vs = series(samples, function(s) return reo.recorder.wrap180(s.hdg - m.ref_hdg) end)
        local lim = math.max(20, math.ceil(((m.hdg_dev_max or 0) + 5) / 5) * 5)
        imgui.TextUnformatted(string.format(
            "Heading deviation from %.0f (green = +/-%.0f deg; red = failure; cyan = your actions)",
            m.ref_hdg, band))
        plot({ w = width, h = PLOT_HEIGHT, t = ts, v = vs, tmin = tmin, tmax = tmax,
            ymin = -lim, ymax = lim, vlines = vlines,
            hlines = { { v = 0, col = COL.zero }, { v = band, col = COL.band }, { v = -band, col = COL.band } } })
        imgui.TextUnformatted(string.format("%s   scale +/-%d deg", span_text, lim))
    end

    -- 2. Airspeed
    do
        crumb("airspeed graph")
        local ts, vs = series(samples, function(s) return s.ias end)
        local lo, hi = extent(vs)
        local hlines = {}
        if m.ias_target then
            lo = math.min(lo, m.ias_target - ias_band)
            hi = math.max(hi, m.ias_target + ias_band)
            hlines[#hlines + 1] = { v = m.ias_target, col = COL.ref }
            hlines[#hlines + 1] = { v = m.ias_target + ias_band, col = COL.band }
            hlines[#hlines + 1] = { v = m.ias_target - ias_band, col = COL.band }
        end
        if res.vmca then
            lo = math.min(lo, res.vmca)
            hlines[#hlines + 1] = { v = res.vmca, col = COL.fail }
        end
        local ymin = math.floor((lo - 5) / 10) * 10
        local ymax = math.ceil((hi + 5) / 10) * 10
        local key = ""
        if m.ias_target then key = key .. string.format(" blue = %s", res.ref_speed_source or "reference") end
        if res.vmca then key = key .. " red = Vmca" end
        imgui.TextUnformatted("Indicated airspeed (kt)" .. (key ~= "" and (" -" .. key) or ""))
        plot({ w = width, h = PLOT_HEIGHT, t = ts, v = vs, tmin = tmin, tmax = tmax,
            ymin = ymin, ymax = ymax, vlines = vlines, hlines = hlines })
        imgui.TextUnformatted(string.format("%s   scale %d to %d kt", span_text, ymin, ymax))
    end

    -- 3. Height. Close to the ground the interesting number is height above the
    -- ground; at altitude it is how much you gave away.
    do
        crumb("height graph")
        local base_agl = 0
        for i = #samples, 1, -1 do
            if samples[i].rel <= 0 then
                base_agl = samples[i].agl
                break
            end
        end
        local low = base_agl < 1000
        local alt_ref = samples[1].alt
        for i = #samples, 1, -1 do
            if samples[i].rel <= 0 then
                alt_ref = samples[i].alt
                break
            end
        end
        local ts, vs
        if low then
            ts, vs = series(samples, function(s) return s.agl end)
        else
            ts, vs = series(samples, function(s) return s.alt - alt_ref end)
        end
        local lo, hi = extent(vs)
        lo = math.min(lo, 0)
        hi = math.max(hi, 0)
        local ymin = math.floor((lo - 10) / 50) * 50
        local ymax = math.ceil((hi + 10) / 50) * 50
        imgui.TextUnformatted(low and "Height above ground (ft)" or "Altitude change from the moment of failure (ft)")
        plot({ w = width, h = PLOT_HEIGHT, t = ts, v = vs, tmin = tmin, tmax = tmax,
            ymin = ymin, ymax = ymax, vlines = vlines,
            hlines = { { v = 0, col = COL.zero } } })
        imgui.TextUnformatted(string.format("%s   scale %d to %d ft", span_text, ymin, ymax))
    end

    -- ---- what the cyan lines are --------------------------------------------
    if #res.events > 0 then
        imgui.Separator()
        imgui.TextUnformatted("Your actions:")
        for _, e in ipairs(res.events) do
            imgui.TextUnformatted(string.format("  +%.1f s  %s", e.t, event_label(e)))
        end
    end
    if res.trace_path then
        imgui.Separator()
        imgui.TextUnformatted("Raw data: random_engine_out.lasttrace.csv (Scripts folder)")
    end
    crumb("complete")
end

-- Called by FlyWithLua via the global shim engine_debrief_gui().
function M.build(wnd_, x, y)
    crumb("begins")
    if broken then
        imgui.TextUnformatted("Debrief unavailable - see Log.txt.")
    else
        local res = reo.recorder and reo.recorder.get_result()
        if not res then
            imgui.TextUnformatted("No failure has been recorded yet.")
        else
            local ok, err = pcall(draw_body, wnd_, res)
            if not ok then
                broken = true
                logMsg("Random Engine Failure: debrief drawing failed (window disabled): " .. tostring(err))
            end
        end
    end
    imgui.Separator()
    if imgui.Button("Close Debrief") then
        want_close = true
    end
    crumb("window complete")
    first_frame = false
end

-- All the Show Debrief button may do is ask (see the header): the window is made by
-- housekeeping() on a later frame, never from inside a builder.
function M.open()
    if wnd ~= nil or want_open then return end
    want_open = true
    logMsg("Random Engine Failure: debrief: window requested (it opens on the next frame)")
end

local function create_window()
    if wnd ~= nil then return end
    if type(float_wnd_create) ~= "function" or imgui == nil then
        logMsg("Random Engine Failure: this FlyWithLua build has no ImGui window API - debrief unavailable.")
        return
    end
    broken = false
    first_frame = true
    wnd = float_wnd_create(540, 720, 1, true)
    float_wnd_set_title(wnd, "Engine Failure Debrief")
    float_wnd_set_imgui_builder(wnd, "engine_debrief_gui")
    float_wnd_set_onclose(wnd, "on_debrief_window_closed")
    logMsg("Random Engine Failure: debrief: window created")
end

function M.close()
    want_close = false
    if wnd ~= nil then
        float_wnd_destroy(wnd)
        wnd = nil
    end
end

-- The window is already gone when FlyWithLua reports the X click; destroying it
-- again would crash, so just drop the handle.
function M.on_closed(w)
    wnd = nil
    want_close = false
end

-- Called every frame from the settings window's housekeeping (do_every_frame, so
-- outside every builder). Cheap when idle. It runs at the top of the failure
-- path's frame, so a fault here is swallowed and logged: the debrief must never be
-- able to take the failure logic down with it.
function M.housekeeping()
    if not (want_open or want_close) then return end
    local ok, err = pcall(function()
        if want_close then M.close() end
        if want_open then
            want_open = false
            create_window()
        end
    end)
    if not ok then
        want_open, want_close = false, false
        logMsg("Random Engine Failure: debrief window housekeeping failed (ignored): " .. tostring(err))
    end
end

function M.init(context)
    reo = context
    cfg = context.cfg
    state = context.state
    util = context.util
    return M
end

return M
