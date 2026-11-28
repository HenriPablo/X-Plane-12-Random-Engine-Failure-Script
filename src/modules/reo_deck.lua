-- reo_deck.lua — the scenario deck and its persistent memory.
--
-- Rather than rolling fresh dice every flight, the script deals from a deck and
-- writes the remaining cards to disk. A spent card cannot come back until the
-- deck recycles, which turns "it probably won't be early again" into "it can't
-- be early again yet".
--
-- There are two kinds of failure card. A TIMING card (early / mid / late) fires
-- at a point in the session's flying time. A HEIGHT card (takeoff_low /
-- takeoff_climb) fires when the aircraft climbs through a drawn height above the
-- ground after takeoff: the low-level departure failures a timing card can never
-- reach, because even the earliest "early" card lands minutes after liftoff.
--
-- Loaded with require("reo_deck"); call M.init(reo) once with the shared context
-- table so the module can see cfg, mutable state and the util helpers.

local M = {}

local reo, cfg, state, util

-- =============================================================================
-- CARD DEFINITIONS
-- =============================================================================
-- Timing buckets, expressed as a fraction of session_minutes of *flying* time.
-- "clean" is handled separately: it has no window because nothing fires.
M.BUCKET_WINDOWS = {
    early = { 0.05, 0.25 }, -- climb-out / departure
    mid   = { 0.25, 0.65 }, -- cruise / practice area
    late  = { 0.65, 1.00 }, -- descent / pattern
}
M.BUCKET_ORDER = { "early", "mid", "late" }

-- Height buckets: feet above the ground the aircraft took off from. The edges are
-- config keys (takeoff_min_ft / takeoff_split_ft / takeoff_max_ft); these are the
-- defaults. 20-150 ft is the regime where a single lands straight ahead and a
-- twin has no time to do anything but fly the airplane; 150-500 ft is where a
-- single's turn-back decision lives and a twin is still critical until the gear
-- is up, the prop is feathered and it is at Vyse and climbing.
M.HEIGHT_BUCKET_ORDER = { "takeoff_low", "takeoff_climb" }
M.HEIGHT_DEFAULTS = { min_ft = 20, split_ft = 150, max_ft = 500 }
M.CARDS_PER_HEIGHT_BUCKET = 1 -- one each per deck: rare enough to stay a surprise

-- A climb is "through" a height only if it got there in a plausible step. A
-- reposition or teleport that lands the aircraft hundreds of feet up in one frame
-- is not a climb, and must not fire the card.
M.MAX_CLIMB_STEP_FT = 250

-- Severity bands as absolute throttle-loss fractions. Each is clamped to the
-- configured [min_reduction, max_reduction] range so the config still governs.
M.SEVERITY_BANDS = {
    light = { 0.30, 0.55 }, -- noticeable partial loss, still climbing/level-able
    heavy = { 0.55, 0.85 }, -- serious partial loss, descent inevitable
    total = { 1.00, 1.00 }, -- driven to idle
}
M.SEVERITY_ORDER = { "light", "heavy", "total" }

M.CARDS_PER_BUCKET = 2 -- 2 each of early/mid/late (and of light/heavy/total) per deck

-- Bumped when the composition of the timing deck changes. A state file written
-- by an older version is reshuffled once on load (see load_state).
--   1 = early/mid/late only    2 = plus the takeoff height cards
local DECK_VERSION = 2

local HEIGHT_SET = {}
for _, b in ipairs(M.HEIGHT_BUCKET_ORDER) do HEIGHT_SET[b] = true end

function M.is_height_bucket(name)
    return HEIGHT_SET[name] == true
end

-- A card that can actually fire: it has a time window or a height window.
function M.is_failure_bucket(name)
    return M.BUCKET_WINDOWS[name] ~= nil or HEIGHT_SET[name] == true
end

function M.is_valid_bucket(name)
    return name == "clean" or M.is_failure_bucket(name)
end

function M.is_valid_severity(name)
    return M.SEVERITY_BANDS[name] ~= nil
end

local function cfgnum(name, default)
    local v = cfg and cfg[name]
    if type(v) == "number" then return v end
    return default
end

-- Do takeoff cards belong in the deck under the current config?
--   * takeoff_cards = false is the explicit opt-out;
--   * start_delay_minutes > 0 promises quiet time after liftoff, which a
--     failure at 100 ft would break;
--   * reo.height_available == false means the height dataref could not be bound,
--     so a takeoff card could never fire. (nil counts as available, so a bare
--     test context behaves like the default.)
function M.takeoff_enabled()
    if cfg.takeoff_cards == false then return false end
    if (cfg.start_delay_minutes or 0) > 0 then return false end
    if reo and reo.height_available == false then return false end
    return true
end

-- The height window (feet AGL) of a takeoff bucket as lo, hi. nil for any other
-- card. The two buckets share the split, so they tile the band exactly.
function M.height_window(bucket)
    local lo = cfgnum("takeoff_min_ft", M.HEIGHT_DEFAULTS.min_ft)
    local split = cfgnum("takeoff_split_ft", M.HEIGHT_DEFAULTS.split_ft)
    local hi = cfgnum("takeoff_max_ft", M.HEIGHT_DEFAULTS.max_ft)
    if bucket == "takeoff_low" then return lo, split end
    if bucket == "takeoff_climb" then return split, hi end
    return nil
end

-- Where in its window a takeoff card fires. `roll` is a uniform [0, 1) number;
-- it is a parameter so a test can pin it.
function M.pick_height_ft(bucket, roll)
    local lo, hi = M.height_window(bucket)
    if lo == nil then return nil end
    return lo + ((roll or math.random()) * (hi - lo))
end

-- True on the frame a climb passes up through `target_ft`: it was below the
-- target on the previous frame, is at or above it now, and covered a plausible
-- distance to get there. Pure, so the self-test can exercise the shipped rule.
function M.climbed_through(prev_ft, now_ft, target_ft)
    return prev_ft < target_ft
        and now_ft >= target_ft
        and (now_ft - prev_ft) <= M.MAX_CLIMB_STEP_FT
end

-- Seconds of flying time at which a timing card fires: a random point inside the
-- bucket's slice of the session, floored by start_delay_minutes so a launcher can
-- still guarantee quiet time, then capped by the failure deadline. The deadline
-- is a backstop for a "late" card scheduled past the end of your real airborne
-- time, but it never reaches inside the guaranteed-quiet period, which wins if
-- the two conflict. `roll` is a uniform [0, 1) number (a parameter for tests).
function M.target_seconds(bucket, roll)
    local window = M.BUCKET_WINDOWS[bucket]
    if window == nil then return nil end

    local session_seconds = cfg.session_minutes * 60
    local fraction = window[1] + ((roll or math.random()) * (window[2] - window[1]))
    local target = math.max(fraction * session_seconds, cfg.start_delay_minutes * 60)

    if cfg.failure_deadline_minutes > 0 then
        local deadline = math.max(cfg.failure_deadline_minutes * 60, cfg.start_delay_minutes * 60)
        if target > deadline then target = deadline end
    end
    return target
end

-- =============================================================================
-- PERSISTENT STATE (the "learning" memory)
-- =============================================================================
-- The deck lives in a small key=value file next to the config. Because the
-- remaining cards are written back after every draw, a failure that has already
-- been used cannot come back until the whole deck recycles.

local function state_path()
    return (SCRIPT_DIRECTORY or "") .. "random_engine_out.state"
end

M.state_path = state_path

-- Splits "a,b,c" into a list, discarding tokens that fail the validator.
local function parse_card_list(v, validator)
    local out = {}
    for token in string.gmatch(v, "[^,]+") do
        local card = string.lower(util.trim(token))
        if validator(card) then
            out[#out + 1] = card
        end
    end
    return out
end

function M.load_state()
    local f = io.open(state_path(), "r")
    if not f then
        logMsg("Random Engine Failure: no saved deck state — starting a fresh deck.")
        return
    end

    local file_version = 1 -- files written before the version key existed
    for raw in f:lines() do
        local line = util.trim(raw)
        if line ~= "" and line:sub(1, 1) ~= "#" then
            local k, v = line:match("^([%w_]+)%s*=%s*(.*)$")
            if k then
                k = string.lower(k)
                v = util.trim(v)
                if k == "deck" then
                    state.deck = parse_card_list(v, M.is_valid_bucket)
                elseif k == "severity_deck" then
                    state.severity_deck = parse_card_list(v, M.is_valid_severity)
                elseif k == "last_bucket" then
                    if M.is_valid_bucket(v) then state.last_bucket = v end
                elseif k == "last_severity" then
                    if M.is_valid_severity(v) then state.last_severity = v end
                elseif k == "pending_bucket" then
                    if M.is_failure_bucket(v) then state.pending_bucket = v end
                elseif k == "pending_severity" then
                    if M.is_valid_severity(v) then state.pending_severity = v end
                elseif k == "flights" then
                    state.flights_flown = tonumber(v) or 0
                elseif k == "deck_version" then
                    file_version = tonumber(v) or 1
                elseif k == "dead_engine" then
                    -- A real engine failure the previous run set and never released.
                    -- main.lua lets go of it at the first arming.
                    local n = tonumber(v)
                    if n ~= nil and n >= 0 and n <= 7 and n == math.floor(n) then
                        state.dead_engine = n
                    end
                end
            end
        end
    end
    f:close()

    -- A deck saved before takeoff cards existed cannot deal one until it runs out,
    -- which could be many flights away. Reshuffle it once so they join the
    -- rotation now. The severity deck and the held-over card are left alone.
    if file_version < DECK_VERSION and M.takeoff_enabled() and #state.deck > 0 then
        logMsg("Random Engine Failure: saved deck predates takeoff cards — reshuffling it once so they join the rotation.")
        state.deck = {}
    end

    logMsg(string.format(
        "Random Engine Failure: deck state loaded | flights=%d, timing_cards_left=%d, severity_cards_left=%d, last=%s/%s, pending=%s/%s",
        state.flights_flown, #state.deck, #state.severity_deck,
        state.last_bucket, state.last_severity,
        state.pending_bucket, state.pending_severity))
end

function M.save_state()
    local path = state_path()
    local f = io.open(path, "w")
    if not f then
        logMsg("Random Engine Failure: WARNING could not write deck state to " .. path)
        return
    end
    f:write("# Random Engine Failure — auto-generated deck state. Delete to reset.\n")
    f:write("# 'deck' is consumed from the END of the list.\n")
    f:write("deck_version = " .. DECK_VERSION .. "\n")
    f:write("deck = " .. table.concat(state.deck, ",") .. "\n")
    f:write("severity_deck = " .. table.concat(state.severity_deck, ",") .. "\n")
    f:write("last_bucket = " .. state.last_bucket .. "\n")
    f:write("last_severity = " .. state.last_severity .. "\n")
    f:write("# A card armed but not yet fired. Re-armed next flight, not spent.\n")
    f:write("pending_bucket = " .. state.pending_bucket .. "\n")
    f:write("pending_severity = " .. state.pending_severity .. "\n")
    f:write("flights = " .. tostring(state.flights_flown) .. "\n")
    f:write("# A real engine failure this script set and has not released. A reload releases it.\n")
    f:write("dead_engine = " ..
        (state.dead_engine ~= nil and string.format("%d", state.dead_engine) or "none") .. "\n")
    f:close()
end

-- =============================================================================
-- DECK LOGIC
-- =============================================================================

local function shuffle(t)
    for i = #t, 2, -1 do
        local j = math.random(i)
        t[i], t[j] = t[j], t[i]
    end
end

-- One shuffled pass, taking the first admissible card each time. `previous` is
-- the card played before this deck. Returns the cards in the order they will be
-- PLAYED (the caller reverses them for storage).
local function greedy_order(cards, previous, free_card)
    local pool = {}
    for _, c in ipairs(cards) do pool[#pool + 1] = c end
    shuffle(pool)

    local ordered = {}
    local prev = previous
    while #pool > 0 do
        local pick
        for i = 1, #pool do
            if pool[i] == free_card or pool[i] ~= prev then
                pick = i
                break
            end
        end
        pick = pick or 1
        prev = pool[pick]
        ordered[#ordered + 1] = prev
        table.remove(pool, pick)
    end
    return ordered
end

-- Back-to-back repeats in a play order, counting the join with `previous`.
local function count_repeats(ordered, previous, free_card)
    local n, prev = 0, previous
    for i = 1, #ordered do
        if ordered[i] ~= free_card and ordered[i] == prev then n = n + 1 end
        prev = ordered[i]
    end
    return n
end

-- A single greedy pass can strand duplicates at the tail: if the last two cards
-- left in the pool are both "mid", nothing admissible remains and a repeat is
-- forced. That is not a corner case: the first headless run of the self-test
-- measured it in 7% of timing decks and 19% of severity decks.
local MAX_ARRANGE_TRIES = 64

-- Arranges a shuffled deck so no two consecutive cards share a bucket, also
-- honouring the card we flew last. Back-to-back "early" is precisely what made
-- the old script predictable, and a plain shuffle still produces it ~15% of the
-- time. `free_card` (if given) is exempt: clean flights are allowed to repeat,
-- because forbidding that would force clean and failure flights to alternate —
-- its own, worse, kind of predictable.
--
-- Shuffling and taking the first admissible card keeps the ordering random
-- rather than patterned; a pass that strands a repeat is thrown away and redone.
-- If no clean pass turns up (only possible when none exists, e.g. a deck that is
-- nothing but the card we just flew) the best one seen is used rather than
-- looping forever.
local function arrange_no_adjacent(cards, previous, free_card)
    local best, best_repeats
    for _ = 1, MAX_ARRANGE_TRIES do
        local ordered = greedy_order(cards, previous, free_card)
        local repeats = count_repeats(ordered, previous, free_card)
        if best == nil or repeats < best_repeats then
            best, best_repeats = ordered, repeats
        end
        if repeats == 0 then break end
    end

    -- best[1] should be played first, but the deck is consumed from the end.
    local reversed = {}
    for i = #best, 1, -1 do reversed[#reversed + 1] = best[i] end
    return reversed
end

M.arrange_no_adjacent = arrange_no_adjacent

-- Builds a fresh timing deck: CARDS_PER_BUCKET of each timing bucket, one of each
-- takeoff bucket when those are enabled, plus however many "clean" cards are
-- needed to hit clean_flight_chance. Solving clean / (clean + failures) = chance
-- gives clean = failures * c / (1 - c).
local function build_deck()
    local fresh = {}
    for _, bucket in ipairs(M.BUCKET_ORDER) do
        for _ = 1, M.CARDS_PER_BUCKET do
            fresh[#fresh + 1] = bucket
        end
    end
    local takeoff_cards = 0
    if M.takeoff_enabled() then
        for _, bucket in ipairs(M.HEIGHT_BUCKET_ORDER) do
            for _ = 1, M.CARDS_PER_HEIGHT_BUCKET do
                fresh[#fresh + 1] = bucket
                takeoff_cards = takeoff_cards + 1
            end
        end
    end

    local failure_cards = #fresh
    local c = cfg.clean_flight_chance
    local clean_cards = 0
    if c > 0 then
        clean_cards = math.floor((failure_cards * c / (1 - c)) + 0.5)
        -- Three clean cards per failure card at most (an effective ceiling of 75%
        -- clean however high the config asks), so the deck stays a sane length.
        clean_cards = util.clamp(clean_cards, 0, failure_cards * 3)
    end
    for _ = 1, clean_cards do
        fresh[#fresh + 1] = "clean"
    end

    local arranged = arrange_no_adjacent(fresh, state.last_bucket, "clean")
    logMsg(string.format(
        "Random Engine Failure: new timing deck shuffled | %d cards (%d failure incl. %d takeoff, %d clean = %.0f%% clean)",
        #arranged, failure_cards, takeoff_cards, clean_cards, (clean_cards / #arranged) * 100))
    return arranged
end

local function build_severity_deck()
    local fresh = {}
    for _, sev in ipairs(M.SEVERITY_ORDER) do
        for _ = 1, M.CARDS_PER_BUCKET do
            fresh[#fresh + 1] = sev
        end
    end
    local arranged = arrange_no_adjacent(fresh, state.last_severity, nil)
    logMsg(string.format("Random Engine Failure: new severity deck shuffled | %d cards.", #arranged))
    return arranged
end

-- Removes every takeoff card from `list` in place; returns how many went.
local function strip_height_cards(list)
    local kept, dropped = {}, 0
    for _, c in ipairs(list) do
        if HEIGHT_SET[c] then dropped = dropped + 1 else kept[#kept + 1] = c end
    end
    if dropped > 0 then
        for i = #list, 1, -1 do list[i] = nil end
        for i = 1, #kept do list[i] = kept[i] end
    end
    return dropped
end

-- Deals the next timing card.
--
-- `allow_height` says whether a takeoff card can be flown from where the
-- aircraft is right now (the caller knows: it must be on the ground, with a
-- ground height to measure from). Omitted, it means yes. When it is false the
-- takeoff cards are skipped, not spent: they keep their place in the deck for a
-- later ground start, and the next card that is not one is dealt instead.
-- Returns nil if nothing but takeoff cards is left; the caller then flies a quiet
-- flight and the takeoff cards stay for next time.
function M.draw_timing_card(allow_height)
    if allow_height == nil then allow_height = true end

    -- Cards the config no longer allows must not linger. With takeoff cards
    -- switched off, a persisted deck that still held some would end up as
    -- nothing but them, and every flight after that would be quiet.
    if not M.takeoff_enabled() then
        local dropped = strip_height_cards(state.deck)
        if dropped > 0 then
            logMsg(string.format(
                "Random Engine Failure: takeoff cards are switched off — dropped %d from the deck.", dropped))
        end
    end

    if #state.deck == 0 then state.deck = build_deck() end
    local deck = state.deck
    if allow_height then return table.remove(deck) end

    -- Two passes: first a card that does not repeat the bucket just flown (clean
    -- is exempt, as in the arrangement), then anything that is not a takeoff card.
    for pass = 1, 2 do
        for i = #deck, 1, -1 do
            local c = deck[i]
            if not HEIGHT_SET[c]
                and (pass == 2 or c == "clean" or c ~= state.last_bucket) then
                return table.remove(deck, i)
            end
        end
    end
    return nil
end

function M.draw_severity_card()
    if #state.severity_deck == 0 then state.severity_deck = build_severity_deck() end
    return table.remove(state.severity_deck)
end

-- Puts a held-over card back into the decks so an explicit manual reroll does
-- not quietly destroy it. Inserted at the front (decks are consumed from the
-- end) so it resurfaces later in the rotation rather than immediately.
function M.return_pending_to_deck()
    if state.pending_bucket == "none" then return end
    table.insert(state.deck, 1, state.pending_bucket)
    if state.pending_severity ~= "none" then
        table.insert(state.severity_deck, 1, state.pending_severity)
    end
    logMsg(string.format(
        "Random Engine Failure: held-over card %s/%s returned to the deck.",
        state.pending_bucket, state.pending_severity))
    state.pending_bucket = "none"
    state.pending_severity = "none"
end

-- =============================================================================
-- PRACTICE FOCUS
-- =============================================================================
-- "Surprise me" with every choice left at its default is the deck above, exactly
-- as it always was. Picking a focus (a part of the flight to work on) or a fixed
-- severity switches to PRACTICE cards instead: dealt at random from the chosen
-- buckets, with the saved decks untouched and nothing held over. The deck's whole
-- point is exact rates over a cycle, and a deliberate choice is not part of that
-- cycle, so practice neither spends the deck's cards nor feeds cards back to it.
-- (The engine choice does not need this: it only overrides a roll made at arming.)
--
-- The focus names are the deck's own buckets, grouped. takeoff_* fire on a climb
-- through a height; early / mid / late fire at a point in the SESSION's flying
-- time, so "Cruise" and "Descent & pattern" are by time in the session, not a
-- detected phase of flight.

M.FOCUS_ORDER = { "any", "takeoff", "cruise", "arrival" }
M.FOCUS = {
    any     = { label = "Surprise me" },
    takeoff = { label = "Takeoff & climb-out", buckets = { "takeoff_low", "takeoff_climb", "early" } },
    cruise  = { label = "Cruise", buckets = { "mid" } },
    arrival = { label = "Descent & pattern", buckets = { "late" } },
}

function M.is_valid_focus(id)
    return type(id) == "string" and M.FOCUS[id] ~= nil
end

-- "any" or one of the severity bands.
function M.is_valid_severity_pref(id)
    return id == "any" or (type(id) == "string" and M.SEVERITY_BANDS[id] ~= nil)
end

-- How a "total" failure is made: held at idle power (the original behaviour, and the
-- default), or as a real engine failure that X-Plane carries out itself. Not a deck
-- matter, but it is chosen next to the practice choices and validated the same way.
M.TOTAL_MODE_ORDER = { "idle", "dead" }

function M.is_valid_total_mode(id)
    return id == "idle" or id == "dead"
end

-- Does this choice mean practice cards rather than the deck?
function M.practice_custom(focus, severity)
    return (focus or "any") ~= "any" or (severity or "any") ~= "any"
end

-- Index into a list from a uniform [0, 1) roll, safe against a roll of exactly 1.
local function pick_index(n, roll)
    return math.min(n, math.floor(roll * n) + 1)
end

-- One practice card for `focus`: a bucket from its set, or "clean" at the
-- configured clean_flight_chance (a practice session is still not a guarantee).
-- A takeoff card is a candidate only when allow_height is true and takeoff cards
-- are enabled (the same rule the deck uses). The bucket just flown is avoided if
-- there is a choice. `rng` returns a uniform [0, 1); a parameter so tests can pin
-- it. Returns "clean" if nothing in the set can be flown from here.
function M.draw_practice_card(focus, allow_height, rng)
    rng = rng or math.random
    local def = M.FOCUS[focus]
    local buckets = (def and def.buckets) or nil
    if buckets == nil then
        -- A fixed severity with no focus: any bucket the deck knows.
        buckets = {}
        for _, b in ipairs(M.BUCKET_ORDER) do buckets[#buckets + 1] = b end
        for _, b in ipairs(M.HEIGHT_BUCKET_ORDER) do buckets[#buckets + 1] = b end
    end

    local flyable = {}
    for _, b in ipairs(buckets) do
        if not HEIGHT_SET[b] or (allow_height and M.takeoff_enabled()) then
            flyable[#flyable + 1] = b
        end
    end
    if #flyable == 0 then return "clean" end
    if rng() < (cfg.clean_flight_chance or 0) then return "clean" end

    local fresh = {}
    for _, b in ipairs(flyable) do
        if b ~= state.last_bucket then fresh[#fresh + 1] = b end
    end
    local from = (#fresh > 0) and fresh or flyable
    return from[pick_index(#from, rng())]
end

-- The severity of a practice card: the fixed choice, or a random band that is not
-- the one just flown.
function M.draw_practice_severity(pref, rng)
    if pref ~= nil and pref ~= "any" and M.SEVERITY_BANDS[pref] ~= nil then return pref end
    rng = rng or math.random
    local fresh = {}
    for _, s in ipairs(M.SEVERITY_ORDER) do
        if s ~= state.last_severity then fresh[#fresh + 1] = s end
    end
    return fresh[pick_index(#fresh, rng())]
end

function M.init(context)
    reo = context
    cfg = context.cfg
    state = context.state
    util = context.util
    return M
end

return M
