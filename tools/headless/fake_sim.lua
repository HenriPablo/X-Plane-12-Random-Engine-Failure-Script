-- fake_sim.lua - a stand-in for FlyWithLua and X-Plane, just enough to load the
-- real src/main.lua and drive it frame by frame without the sim.
--
-- It supplies the globals FlyWithLua injects (logMsg, dataref, dataref_table, the
-- do_* schedulers, the float_wnd_* and imgui calls), a table of datarefs the test
-- can set, and a crude aircraft (on the ground / height above it) that writes the
-- datarefs the script reads. Nothing here is X-Plane's physics: it exists to prove
-- the script's LOGIC (arming, triggering, persistence), not the flying.
--
-- Kept Lua 5.1-compatible on purpose, so it runs under LuaJIT or 5.1 as well as 5.5.

local M = {}

local FT_PER_M = 3.28084
local loadstr = loadstring or load

-- Paths the script binds, with the value a freshly loaded sim would show.
local DEFAULTS = {
    ["sim/aircraft/engine/acf_num_engines"] = 2,
    ["sim/time/total_running_time_sec"] = 0,
    ["sim/time/paused"] = 0,
    ["sim/flightmodel/failures/onground_any"] = 1,
    ["sim/time/total_flight_time_sec"] = 0,
}

-- Globals the harness creates or main.lua leaks; removed again by uninstall().
local function snapshot_globals()
    local snap = {}
    for k, v in pairs(_G) do snap[k] = v end
    return snap
end

function M.new(root, prefix, opts)
    opts = opts or {}
    local sim = {
        root = root,
        prefix = prefix,            -- file-name prefix standing in for SCRIPT_DIRECTORY
        dt = opts.dt or 0.05,       -- 20 fps
        often_every = 1.0,          -- do_often cadence (s)
        sometimes_every = 5.0,      -- do_sometimes cadence (s), conservative
        t = 0,
        logs = {},
        vals = {}, names = {}, tables = {}, missing = {},
        frame_cbs = {}, often_cbs = {}, sometimes_cbs = {},
        often_acc = 0, sometimes_acc = 0,
        -- the crude aircraft
        ground = true, agl_ft = 0, ground_m = 1.6, -- y_agl reads ~1.6 m sitting on the runway
        failures = {},              -- values written through set(): failure datarefs by name
        set_calls = {},             -- every set() call, in order: { name = ..., value = ... }
        set_errors = {},            -- name -> true makes set() throw for it (a dataref that will not take)
        text = {},                  -- imgui text captured from the last GUI draw
        click = nil,                -- label of the imgui button to "press" on the next draw
        buttons = {},               -- labels of the buttons drawn since the last draw
        windows = {},               -- live float windows: handle -> { title, builder, onclose }
        next_window = 0,
        in_builder = 0,             -- above 0 while an imgui builder is running
        window_violations = {},     -- every window created or destroyed inside a builder
        bad_imgui = {},             -- imgui geometry calls given NaN or infinity
        imgui_calls = {},           -- name -> count, for the geometry calls
        saved = nil,
    }
    for path, v in pairs(DEFAULTS) do sim.vals[path] = v end

    function sim:log(line) self.logs[#self.logs + 1] = line end

    function sim:logged(pattern)
        for i = #self.logs, 1, -1 do
            if self.logs[i]:find(pattern) then return self.logs[i] end
        end
        return nil
    end

    function sim:count_logged(pattern)
        local n = 0
        for _, l in ipairs(self.logs) do if l:find(pattern) then n = n + 1 end end
        return n
    end

    -- Set a dataref by path: updates every global the script bound to it.
    function sim:set(path, v)
        self.vals[path] = v
        for _, name in ipairs(self.names[path] or {}) do _G[name] = v end
    end

    -- ------------------------------------------------------------------ install
    function sim:install()
        self.saved = snapshot_globals()
        local s = self
        self.windows, self.next_window, self.in_builder = {}, 0, 0

        _G.logMsg = function(line) s:log(tostring(line)) end
        _G.SCRIPT_DIRECTORY = self.prefix
        _G.PLANE_ICAO = opts.icao or "BE58"
        _G.AIRCRAFT_FILENAME = "no_such_aircraft.acf" -- so the .acf scan finds nothing
        _G.AIRCRAFT_PATH = self.prefix .. "no_such_dir/"

        _G.dataref = function(name, path, mode)
            if s.missing[path] then error("DataRef " .. path .. " not found", 2) end
            s.names[path] = s.names[path] or {}
            s.names[path][#s.names[path] + 1] = name
            local v = s.vals[path]
            if v == nil then v = 0; s.vals[path] = 0 end
            _G[name] = v
        end
        _G.dataref_table = function(path)
            if s.missing[path] then error("DataRef " .. path .. " not found", 2) end
            local t = s.tables[path]
            if not t then
                t = setmetatable({}, { __index = function() return 0 end })
                s.tables[path] = t
            end
            return t
        end

        local function reg(list)
            return function(src) list[#list + 1] = assert(loadstr(src)) end
        end
        -- FlyWithLua's set() / get() by dataref name. The script uses them only for
        -- the failure datarefs; nothing here models what X-Plane does with them.
        _G.set = function(name, value)
            if s.set_errors[name] then error("cannot set " .. name, 2) end
            s.failures[name] = value
            s.set_calls[#s.set_calls + 1] = { name = name, value = value }
        end
        _G.get = function(name)
            local v = s.failures[name]
            if v == nil then return 0 end
            return v
        end

        _G.do_every_frame = reg(self.frame_cbs)
        _G.do_often = reg(self.often_cbs)
        _G.do_sometimes = reg(self.sometimes_cbs)
        _G.do_every_draw = function() end
        _G.add_macro = function() end
        _G.draw_string = function() end
        -- Floating windows, modelled just far enough to enforce the one rule that
        -- matters. FlyWithLua keeps a single ImGui "current context" for all its
        -- windows, so creating or destroying a window while a builder is running
        -- leaves the wrong context current and the next ImGui call dereferences a
        -- null window: an access violation inside FlyWithLua.xpl, which is what the
        -- Show Debrief button did on 2026-11-27. The sim cannot be made to report
        -- that, so the fake does: every create/destroy made inside a builder is
        -- recorded in sim.window_violations.
        local function builder_violation(what)
            if s.in_builder > 0 then
                s.window_violations[#s.window_violations + 1] = what .. " called from inside an imgui builder"
            end
        end
        _G.float_wnd_create = function()
            builder_violation("float_wnd_create")
            s.next_window = s.next_window + 1
            s.windows[s.next_window] = {}
            return s.next_window
        end
        _G.float_wnd_set_title = function(w, t) if s.windows[w] then s.windows[w].title = t end end
        _G.float_wnd_set_imgui_builder = function(w, b) if s.windows[w] then s.windows[w].builder = b end end
        _G.float_wnd_set_onclose = function(w, c) if s.windows[w] then s.windows[w].onclose = c end end
        _G.float_wnd_destroy = function(w)
            builder_violation("float_wnd_destroy")
            s.windows[w] = nil
        end
        _G.float_wnd_get_dimensions = function() return 400, 400 end

        -- imgui: buttons return false unless the test queued a click on that label;
        -- everything else is a no-op. Text is captured so a test can read the panel.
        -- The geometry calls are counted and checked for NaN / infinity, which a real
        -- draw list would take without complaint and draw as garbage.
        local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end
        local function geometry(name)
            return function(...)
                for i = 1, select("#", ...) do
                    local v = (select(i, ...))
                    if not finite(v) then
                        s.bad_imgui[#s.bad_imgui + 1] = string.format("%s: argument %d is %s", name, i, tostring(v))
                    end
                end
                s.imgui_calls[name] = (s.imgui_calls[name] or 0) + 1
                return false
            end
        end
        local noop = function() return false end
        _G.imgui = setmetatable({
            Button = function(label)
                s.buttons[#s.buttons + 1] = label
                if s.click == label then s.click = nil; return true end
                return false
            end,
            -- The graphs anchor everything on the cursor position.
            GetCursorScreenPos = function() return 20, 40 end,
            Dummy = geometry("Dummy"),
            DrawList_AddLine = geometry("DrawList_AddLine"),
            DrawList_AddRect = geometry("DrawList_AddRect"),
            DrawList_AddRectFilled = geometry("DrawList_AddRectFilled"),
            TextUnformatted = function(text) s.text[#s.text + 1] = tostring(text) end,
            -- Shown as "(o) label" / "( ) label" so a test can read the selection;
            -- "pressed" if the test queued a click on that label.
            RadioButton = function(label, active)
                s.text[#s.text + 1] = (active and "(o) " or "( ) ") .. tostring(label)
                if s.click == label then s.click = nil; return true end
                return false
            end,
        }, { __index = function() return noop end })

        package.path = self.root .. "/src/modules/?.lua;" .. package.path
        for name in pairs(package.loaded) do
            if tostring(name):match("^reo_") then package.loaded[name] = nil end
        end
    end

    function sim:uninstall()
        if not self.saved then return end
        for k in pairs(_G) do
            if self.saved[k] == nil then _G[k] = nil end
        end
        for k, v in pairs(self.saved) do _G[k] = v end
        for name in pairs(package.loaded) do
            if tostring(name):match("^reo_") then package.loaded[name] = nil end
        end
        self.saved = nil
    end

    -- ------------------------------------------------------------- the script
    function sim:load_script(seed)
        local chunk, err = loadfile(self.root .. "/src/main.lua")
        assert(chunk, err)
        chunk()
        -- main.lua seeds the RNG from the clock; pin it so a failure reproduces.
        math.randomseed(seed or 12345)
        math.random(); math.random(); math.random()
    end

    -- main.lua keeps `state` and `cfg` as locals. Fish them out of the upvalues of
    -- a global function that uses them, so a test can look at what the script
    -- believes (this is a dev harness; it is allowed to know the internals).
    local function upvalue(fn, wanted)
        local i = 1
        while true do
            local name, value = debug.getupvalue(fn, i)
            if not name then return nil end
            if name == wanted then return value end
            i = i + 1
        end
    end
    function sim:state() return upvalue(_G.process_failure, "state") end
    function sim:cfg() return upvalue(_G.setup_random_failure, "cfg") end

    -- ---------------------------------------------------------------- time
    function sim:apply_aircraft()
        local agl_m = self.ground_m + (self.ground and 0 or (self.agl_ft / FT_PER_M))
        self:set("sim/flightmodel/failures/onground_any", self.ground and 1 or 0)
        self:set("sim/flightmodel/position/y_agl", agl_m)
        self:set("sim/flightmodel/position/elevation", 300 + agl_m)
        self:set("sim/cockpit2/gauges/indicators/airspeed_kts_pilot", self.ground and 0 or 90)
    end

    local function run_all(list)
        for i = 1, #list do list[i]() end
    end

    function sim:step()
        self:apply_aircraft()
        self.t = self.t + self.dt
        self.flight_t = (self.flight_t or 0) + self.dt
        self:set("sim/time/total_running_time_sec", self.t)
        self:set("sim/time/total_flight_time_sec", self.flight_t)

        self.often_acc = self.often_acc + self.dt
        if self.often_acc >= self.often_every then
            self.often_acc = self.often_acc - self.often_every
            run_all(self.often_cbs)
        end
        self.sometimes_acc = self.sometimes_acc + self.dt
        if self.sometimes_acc >= self.sometimes_every then
            self.sometimes_acc = self.sometimes_acc - self.sometimes_every
            run_all(self.sometimes_cbs)
        end
        run_all(self.frame_cbs)
    end

    function sim:run(seconds, stop_fn)
        local n = math.floor(seconds / self.dt + 0.5)
        for i = 1, n do
            self:step()
            if stop_fn and stop_fn() then return i * self.dt end
        end
        return seconds
    end

    -- ----------------------------------------------------------- the aircraft
    -- Climb (or descend, with a negative rate) at `fpm` for up to `seconds`.
    -- Airborne throughout. Stops early if stop_fn() says so.
    function sim:climb(fpm, seconds, stop_fn)
        self.ground = false
        local n = math.floor(seconds / self.dt + 0.5)
        for i = 1, n do
            self.agl_ft = self.agl_ft + (fpm / 60) * self.dt
            self:step()
            if stop_fn and stop_fn() then return i * self.dt end
        end
        return seconds
    end

    function sim:liftoff() self.ground = false; self.agl_ft = 0.5 end
    function sim:touch_down() self.ground = true; self.agl_ft = 0 end
    function sim:teleport(agl_ft) self.ground = false; self.agl_ft = agl_ft end

    -- A reposition / reload: the sim's flight timer restarts from zero.
    function sim:new_flight(airborne)
        self.flight_t = 0
        if airborne then self:teleport(2000) else self:touch_down() end
    end

    -- --------------------------------------------------------------- files
    local FILES = {
        "random_engine_out.cfg", "random_engine_out.state",
        "random_engine_out.history.csv", "random_engine_out.history.csv.old",
        "random_engine_out.lasttrace.csv",
    }
    function sim:path(name) return self.prefix .. name end
    function sim:write(name, text)
        local f = assert(io.open(self:path(name), "w"))
        f:write(text); f:close()
    end
    function sim:read(name)
        local f = io.open(self:path(name), "r")
        if not f then return nil end
        local s = f:read("*a"); f:close()
        return s
    end
    function sim:cleanup()
        for _, n in ipairs(FILES) do os.remove(self:path(n)) end
    end

    -- The history CSV as a list of {column = value} rows.
    function sim:history()
        local text = self:read("random_engine_out.history.csv")
        local rows, header = {}, nil
        if not text then return rows end
        for line in text:gmatch("[^\r\n]+") do
            local cells = {}
            for cell in (line .. ","):gmatch("([^,]*),") do cells[#cells + 1] = cell end
            if not header then
                header = cells
            else
                local row = {}
                for i, h in ipairs(header) do row[h] = cells[i] end
                rows[#rows + 1] = row
            end
        end
        return rows
    end

    -- The saved deck file as {key = value}; cards as raw comma strings.
    function sim:saved_state()
        local text = self:read("random_engine_out.state")
        local out = {}
        if not text then return out end
        for line in text:gmatch("[^\r\n]+") do
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k then out[k] = v end
        end
        return out
    end

    -- Count occurrences of `card` in a comma list such as the saved deck.
    function sim.count_card(list, card)
        local n = 0
        for c in (list or ""):gmatch("[^,]+") do if c == card then n = n + 1 end end
        return n
    end

    -- ------------------------------------------------------------------ GUI
    -- Draw the settings panel once (optionally pressing one button) and return its text.
    -- Run one builder the way the sim does: inside a frame, with the guard up.
    local function run_builder(sim_, fn, ...)
        sim_.in_builder = sim_.in_builder + 1
        local ok, err = pcall(fn, ...)
        sim_.in_builder = sim_.in_builder - 1
        if not ok then error(err, 0) end
    end

    function sim:draw_gui(click)
        self.text = {}
        self.buttons = {}
        self.click = click
        run_builder(self, _G.engine_failure_gui, 1, 0, 0)
        self.click = nil
        return table.concat(self.text, "\n")
    end

    -- Draw every live window that has a builder, as the sim does once per frame, and
    -- return the text drawn. `click` presses a button in whichever builder draws it.
    function sim:draw_windows(click)
        self.text = {}
        self.buttons = {}
        self.click = click
        local handles = {}
        for handle in pairs(self.windows) do handles[#handles + 1] = handle end
        table.sort(handles)
        for _, handle in ipairs(handles) do
            local w = self.windows[handle]
            if w and w.builder and _G[w.builder] then run_builder(self, _G[w.builder], handle, 0, 0) end
        end
        self.click = nil
        return table.concat(self.text, "\n")
    end

    -- How many live windows carry this title.
    function sim:windows_titled(title)
        local n = 0
        for _, w in pairs(self.windows) do if w.title == title then n = n + 1 end end
        return n
    end

    -- ----------------------------------------------------------------- boot
    -- o.cfg   = { key = value }   written to random_engine_out.cfg
    -- o.state = { key = value }   written to random_engine_out.state (optional)
    -- o.settle seconds to run after loading so try_initialize has armed (default 12)
    function sim:boot(o)
        o = o or {}
        self:cleanup()
        local cfg_lines = { "enabled = true" }
        for k, v in pairs(o.cfg or {}) do cfg_lines[#cfg_lines + 1] = k .. " = " .. tostring(v) end
        self:write("random_engine_out.cfg", table.concat(cfg_lines, "\n") .. "\n")
        if o.state then
            local lines = {}
            for k, v in pairs(o.state) do lines[#lines + 1] = k .. " = " .. tostring(v) end
            self:write("random_engine_out.state", table.concat(lines, "\n") .. "\n")
        end
        self:install()
        self:load_script(o.seed)
        self:run(o.settle or 12)
        return self
    end

    function sim:close()
        self:uninstall()
        self:cleanup()
    end

    return sim
end

return M
