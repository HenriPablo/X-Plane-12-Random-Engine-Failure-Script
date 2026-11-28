-- run.lua - run the whole project headless, with no X-Plane:
--   1. the in-sim self-test (src/selftest/reo_selftest.lua), unchanged;
--   2. the fake-sim scenarios (scenarios.lua), which load the REAL src/main.lua and
--      fly it frame by frame (arming, the takeoff trigger, persistence, ...).
--
--   lua tools/headless/run.lua            run everything, show failures + a summary
--   lua tools/headless/run.lua -v         also show every passing check
--   lua tools/headless/run.lua takeoff    only scenarios whose name contains "takeoff"
--
-- Exit status is 0 only if every check passed. Any Lua 5.1 - 5.5 or LuaJIT will do.
--
-- CAVEAT: this proves the script's LOGIC. It cannot prove FlyWithLua's own API
-- behaves the way fake_sim.lua assumes (dataref binding through pcall, callback
-- cadence, ImGui), or anything about X-Plane's flight model. TESTING.md still
-- decides whether it works in the sim.

local here = ((arg and arg[0]) or ""):gsub("\\", "/"):match("^(.*)/[^/]*$") or "."
local root = here .. "/../.."
package.path = here .. "/?.lua;" .. package.path

local verbose, filter = false, nil
for _, a in ipairs(arg or {}) do
    if a == "-v" then verbose = true else filter = a end
end

local tmp = (os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"):gsub("\\", "/"):gsub("/$", "")
local total_pass, total_fail = 0, 0

local function report(ok, text)
    if ok then
        total_pass = total_pass + 1
        if verbose then print("  [PASS] " .. text) end
    else
        total_fail = total_fail + 1
        print("  [FAIL] " .. text)
    end
end

-- -------------------------------------------------------------- 1. self-test
if not filter or ("selftest"):find(filter, 1, true) then
    print("== selftest (src/selftest/reo_selftest.lua)")
    local lines = {}
    local saved_log = _G.logMsg
    _G.logMsg = function(s) lines[#lines + 1] = tostring(s) end
    _G.MODULES_DIRECTORY = root .. "/src/modules/"
    -- A directory that does not exist: any file I/O the self-test must not do fails loudly.
    _G.SCRIPT_DIRECTORY = tmp .. "/reo_selftest_no_such_dir/"
    local ok, err = pcall(dofile, root .. "/src/selftest/reo_selftest.lua")
    _G.logMsg, _G.MODULES_DIRECTORY, _G.SCRIPT_DIRECTORY = saved_log, nil, nil
    if not ok then report(false, "selftest raised: " .. tostring(err)) end
    for _, l in ipairs(lines) do
        if l:find("[PASS]", 1, true) then report(true, l:gsub("^REO SELFTEST %[PASS%] ", ""))
        elseif l:find("[FAIL]", 1, true) then report(false, l:gsub("^REO SELFTEST %[FAIL%] ", "")) end
    end
end

-- ----------------------------------------------------------- 2. the scenarios
local scenarios = dofile(here .. "/scenarios.lua")
local fake = require("fake_sim")

for index, sc in ipairs(scenarios) do
    if not filter or sc.name:find(filter, 1, true) then
        print("== " .. sc.name)
        local sims = {}
        local h = {}
        function h.boot(o)
            o = o or {}
            local s = fake.new(root, string.format("%s/reo_hl_%d_", tmp, index))
            sims[#sims + 1] = s
            -- Set up the world before the script loads: aircraft already airborne,
            -- and/or datarefs that do not exist on this "build".
            if o.airborne then s.ground = false; s.agl_ft = 2000 end
            for _, path in ipairs(o.missing or {}) do s.missing[path] = true end
            if o.engines then s.vals["sim/aircraft/engine/acf_num_engines"] = o.engines end
            for _, name in ipairs(o.set_fails or {}) do s.set_errors[name] = true end
            return s:boot(o)
        end
        function h.check(cond, fmt, ...)
            report(cond and true or false, string.format(fmt, ...))
            return cond
        end
        local ok, err = pcall(sc.run, h)
        if not ok then report(false, "scenario raised an error: " .. tostring(err)) end
        -- Last in, first out: a scenario that boots a second sim snapshots the first one's
        -- globals, so closing them in creation order would put those globals back.
        for i = #sims, 1, -1 do pcall(sims[i].close, sims[i]) end
    end
end

print(string.format("\n%d passed, %d failed", total_pass, total_fail))
os.exit(total_fail == 0 and 0 or 1)
