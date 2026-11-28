# Test Card — Random Engine Failure

> **First time with the sim?** Use [OPERATIONAL-CHECK.md](OPERATIONAL-CHECK.md): the
> short, plain-language version of this card, written to be done side by side with
> Claude. This file is the long reference behind it.

Reusable procedures for verifying the script after a change. Work top to bottom;
the bench tests catch most things in five minutes without leaving the ramp.

> **Phases 0–2 have been flown** (stock Baron 58 and C172, Sep–Nov 2026): the
> module split, deck, throttle override, history CSV and desktop-shortcut launcher
> all worked. **The flight recorder and debrief (tests 17–20) and the takeoff
> cards (tests 21–25) are new and have never run in the sim** — they were written
> and run headless (see *Test 0*), but not flown. Start with test 0, then 17–19 and
> 21–23 on the ramp; 20, 24 and 25 are the real flights.

---

## Before you start

```cmd
:: 1. Deploy the current source (script + modules). Keep the leading .\ -
::    PowerShell, IntelliJ's default terminal on Windows, will not run
::    deploy.bat from the current folder without it; cmd is happy either way.
.\deploy.bat

:: 2. Confirm both halves landed
dir "C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\random_engine_out.lua"
dir "C:\X-Plane 12\Resources\plugins\FlyWithLua\Modules\reo_*.lua"
```

You should see seven modules: `reo_util`, `reo_deck`, `reo_scenarios`,
`reo_history`, `reo_gui`, `reo_recorder`, `reo_debrief`.

### Test 0 — run the logic self-test first

Before any of the sim tests, prove the pure logic. Deploy with the self-test
included, start X-Plane, and read the result:

```cmd
.\deploy.bat -SelfTest
:: start X-Plane, then:
findstr /C:"REO SELFTEST" "C:\X-Plane 12\Log.txt"
```

Expect every line to read `[PASS]` and the tally to say `0 failed`:

```
=== REO SELFTEST starting ===
REO SELFTEST [PASS] anti-adjacency: 10000 arrangements, 0 violations
REO SELFTEST [PASS] composition takeoff=true c=0.35: 12 cards (early=2 mid=2 late=2 low=1 climb=1 clean=4, expected clean=4)
...
=== REO SELFTEST --- 62 passed, 0 failed --- ===
```

This exercises the deck's guarantees — exact card ratios (with and without the
takeoff cards), no consecutive repeats across deck recycles, CSV escaping, the
deadline/quiet-time precedence, and the takeoff cards' height windows,
climb-through rule and skip-in-the-air behaviour (section I), and the practice-focus
draws (section J) — thousands of times
in about a second, plus (section H) the
flight recorder's scoring maths on a synthetic trace with hand-computed answers:
wrap-safe heading deviation through north, settle time, in-band percentage,
altitude lost, autopilot share, "turning at failure is not scored", and "no
reference speed leaves the speed metric blank". **A `[FAIL]` line names the broken property
outright, which is far cheaper than discovering it over a dozen flights.**

It loads a private copy of each module via `loadfile` and never calls
`load_state`/`save_state`, so it cannot disturb the live script or your real
deck. Confirm that: `random_engine_out.state`'s timestamp should be unchanged
(or the file still absent on a first run).

Remove it when you're done — it is not part of a normal install:

```cmd
del "C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\reo_selftest.lua"
```

It does **not** cover the history CSV's file I/O, the GUI, the throttle
enforcement loop, the flight clock, the trigger path, or the recorder's sampling,
input detection, trace file and debrief graphs. Those are tests 1–25.

### Test 0b — the same checks without X-Plane

The self-test above, plus a fake sim that loads the **real** `src/main.lua` and
flies it frame by frame, run under any plain Lua (5.1 to 5.5, or LuaJIT) — no
X-Plane needed, so use it after every edit and before you deploy:

```cmd
lua tools\headless\run.lua           :: add -v to list every passing check
lua tools\headless\run.lua takeoff   :: only scenarios whose name contains "takeoff"
```

Expect `0 failed` (168 checks when this was written). The scenarios cover arming,
the takeoff trigger, touch-and-go, an airborne start, held-over cards, the old-deck
reshuffle, a missing height dataref, timing cards being unchanged, and the practice
panel (what it deals, that the saved deck is left alone, the fall-back on a fault).

What it proves is the script's **logic**. What it cannot prove: that FlyWithLua
behaves the way `tools/headless/fake_sim.lua` assumes (binding a dataref through
`pcall`, callback cadence, ImGui), or anything about X-Plane's flight model. That
is what the sim tests below are for. Note that FlyWithLua runs Lua 5.1/LuaJIT: a
5.5 interpreter will accept 5.2+ syntax the sim would reject, so also keep to the
rules in `CLAUDE.md` (no `goto`, `//`, bit operators, `<const>`).

### Bench config — fires in ~15 seconds on the ramp

Put this in `<X-Plane>\Resources\plugins\FlyWithLua\Scripts\random_engine_out.cfg`:

```
enabled = true
require_airborne = false
session_minutes = 1
clean_flight_chance = 0.0
debug_reveal = true
```

`require_airborne = false` starts the clock immediately, `session_minutes = 1`
compresses every bucket into one minute, and `clean_flight_chance = 0.0` stops
clean cards wasting your time. **All four are test-only.**

One more thing the bench config does **not** switch off: a takeoff card (2 of
every 8 cards at `clean_flight_chance = 0.0`) ignores the clock and waits for a
climb, so on the ramp it never "fires in 15 seconds". Click **Draw New Scenario
Card** to reroll, or add `takeoff_cards = false` for pure bench work on the
timing cards. Tests 21–23 are the ones that want takeoff cards.

Reload with FlyWithLua → **Reload all Lua scripts** — no need to restart X-Plane
between code changes. (If a module edit ever seems not to take effect, *then*
restart X-Plane.)

### Restore before real practice

```
require_airborne = true
session_minutes = 25
clean_flight_chance = 0.35
failure_deadline_minutes = 18
debug_reveal = false
```

Or just re-run `tools\practice-launch.bat armed 0 25`, which rewrites the file.

---

## Reading the log

```cmd
findstr /C:"Random Engine Failure" "C:\X-Plane 12\Log.txt"
```

Expected sequence on a first-ever run:

| Order | Log line (fragment) |
| --- | --- |
| 1 | `script loaded successfully!` |
| 2 | `created training history at ...history.csv` (later runs: `training history has N entries`) |
| 3 | `config loaded from ... deadline=0.0min ...` |
| 4 | `no saved deck state — starting a fresh deck` (first run only) |
| 5 | `Initialized. Engines: 1, Throttles: [1: 0.00]` |
| 6 | `new timing deck shuffled \| 12 cards (8 failure incl. 2 takeoff, 4 clean = 33% clean)` |
| 7 | `new severity deck shuffled \| 6 cards.` |
| 8 | `Card drawn: EARLY/HEAVY \| engine=1, fires at 0.2 min ...` — or, for a takeoff card, `Card drawn: TAKEOFF_LOW/HEAVY \| engine=1, fires climbing through 85 ft AGL, ...` (and earlier, once, `takeoff cards=true (20 / 150 / 500 ft AGL)`) |
| 9 | `Airborne — flight clock started` (skipped when `require_airborne = false`) |
| 10 | `FAILURE TRIGGERED on engine 1 after 0.2 min of flight` (a takeoff card adds `at 87 ft AGL`) |
| 11 | `Clamp applied on engine 1` — **once**, not per frame |
| 12 | `recorder started \| N pre-failure samples \| window 120 s \| reference speed Vyse 100 kt` (BE58) or `... reference speed none` / `best glide 68 kt` (C172) |
| 13 | `history += C172/early/heavy outcome=fired` — **now written when the recording window closes**, preceded by `recorder finished (complete) \| N samples \| outcome=fired` |

With the bench config's `clean_flight_chance = 0.0`, line 6 should read
`8 cards (8 failure incl. 2 takeoff, 0 clean = 0% clean)`.

After upgrading from a build without takeoff cards, expect one extra line right
after the deck loads: `saved deck predates takeoff cards — reshuffling it once so
they join the rotation.` It appears once; the next save stamps the file
`deck_version = 2`.

### Red flags

| Log line | Meaning |
| --- | --- |
| `FATAL — could not load module` | The `Modules\reo_*.lua` files aren't deployed. Re-run `deploy.bat`. |
| `attempt to index a nil value` / `attempt to call a nil value` | A bug in the module split — note the file and line, that's the whole diagnosis. |
| `ImGui not available in this FlyWithLua build` | Should now be impossible on NG+ 2.8.14. If you see it, `float_wnd_create` went missing. |
| `FAILURE TRIGGERED` within seconds of loading a flight | The re-trigger bug is back. See test 9. |
| `WARNING could not write deck state` / `could not append to history` | File permissions on the Scripts folder. |
| `optional module 'reo_recorder' not loaded` | Expected only if you removed it on purpose (test 19). Otherwise the file is missing or has a syntax error — the log line carries the Lua message. The failure logic is unaffected. |
| `recorder switched off after an error` | The recorder threw. The failure logic is unaffected and that card's history row is still written; the message names the bug. |
| `could not bind sim/...` | A flight-data dataref is missing in this X-Plane build, so the recorder is disabled. Everything else is normal. |
| `could not bind sim/flightmodel/position/y_agl - takeoff cards disabled` | The height dataref could not be bound, so takeoff cards are left out of the deck. Timing cards are unaffected. If this appears together with the `could not bind` lines above, suspect binding a dataref through `pcall` itself (see *Unconfirmed details*). |
| `takeoff cards are switched off — dropped N from the deck` | Informational: the config turned takeoff cards off (or quiet minutes are set) while a saved deck still held some. They are removed, not dealt. |
| `debrief drawing failed (window disabled)` | The graph code threw. One log line; the window shows a notice instead of spamming errors. |

---

## Bench tests (on the ramp, engine running, parking brake set)

### 1. Cold load — C172

**Do:** Start X-Plane with the bench config, load a C172 at any airport.
**Pass:**
- A window titled **Random Engine Failure Settings** is visible.
- Status shows a card is armed (with `debug_reveal = true` you'll see the bucket,
  severity, countdown and target engine).
- These two files now exist in the Scripts folder:
  `random_engine_out.state` and `random_engine_out.history.csv`.

Both files being created is the single best signal the whole chain works — the
deck persisted and the history module initialised.

### 2. Ground fire

**Do:** Set ~50% throttle and wait for the countdown.
**Pass:** Power drops on one engine; `FAILURE TRIGGERED` then exactly one
`Clamp applied` line. Red `ENGINE FAILURE ACTIVE: ENGINE n` text appears on screen.
**Watch for:** `Clamp applied` repeating every frame — that would mean
`state.clamp_logged` isn't sticking.

### 3. Good-engine check — BE58 Baron (the important one)

**Do:** With a failure active, sweep **both** throttles full aft then full forward.
**Pass:** The failed engine is capped at its limit and never exceeds it; the
healthy engine tracks your input 1:1 all the way to full power. Pulling the
failed engine *below* its cap must still work — the clamp is a ceiling, not a
setting.

This is the test that caught the original override bug (commit `22e9f45`), so
it's worth doing every time the enforcement loop changes.

### 4. Clear Failure / Reset

**Do:** Click **Clear Failure / Reset**.
**Pass:** Override releases, the previously failed engine responds normally, and
the log shows a fresh `Card drawn`.

### 5. Draw New Scenario Card

**Do:** With a card armed but not fired, click **Draw New Scenario Card**.
**Pass:** Log shows `held-over card X/Y returned to the deck` followed by a new
`Card drawn:` line. The returned card is not lost — total deck count is preserved.

### 6. Disable / Enable

**Do:** Click **Disable (Normal Flight)**, wait past the countdown, then **Enable**.
**Pass:** Status reads `DISABLED (normal flight)`; no failure occurs while
disabled; any active override is released immediately; enabling draws a new card.

### 7. Window lifecycle

**Do:** Click **Hide Window**. Then reopen from FlyWithLua → **Macros** →
*Random Engine Failure Settings*. Then close it with the window's **X** instead.
**Pass:** No crash, no frozen sim, reopens cleanly each time.
**Why it matters:** destroying a window from inside its own ImGui builder is
unsafe; the Hide button defers it by a frame deliberately.

### 8. Held-over card

**Do:** Set `session_minutes = 60`, `require_airborne = false`, reload, and note
the drawn card (e.g. `LATE/TOTAL`, firing at ~50 min). Don't wait for it — load a
new flight.
**Pass:**
- Log: `New flight detected — re-arming for the next one`.
- Log: `Card RE-ARMED (held over): LATE/TOTAL` — **same bucket and severity**,
  but a freshly rolled firing time. The target engine is re-rolled too, so in a
  twin it may differ; in the C172 it is always engine 1, which is not a failure.
- `history.csv` gains exactly one row with `outcome = expired`, whose `notes`
  read `scheduled 50.0 min; flight reached 0.4 min`.
- `random_engine_out.state` still shows `pending_bucket = late`.

The `expired` row and the held-over card must **both** happen. They are not
alternatives: the row records that the flight wasted the card, the pending entry
ensures the deck doesn't lose it.

### 9. Reposition after a fired card ← regression test

A bug found by code reading on 2026-09-21 and fixed before first flight: the
new-flight handler released the trigger but left the card armed with a stale
clock, so a flight following one that had already fired re-fired the failure
within a frame of loading — on the ramp.

**Do:** Bench config. Let the failure fire (test 2). Then load a new flight.
**Pass:** Between `New flight detected` and the next `Card drawn`/`Card RE-ARMED`
there is **no** `FAILURE TRIGGERED` line, and the engine is not clamped while you
sit on the ramp.
**Also check:** `history.csv` has exactly **one** row for that original card
(`outcome = fired`), not two.

### 10. Deadline backstop

**Do:** `session_minutes = 60`, `failure_deadline_minutes = 5`, reload until you
draw a `late` card.
**Pass:** The log reads `fires at 5.0 min` — the late window (0.65–1.00 × 60 min
= 39–60 min) is pulled back to the 5-minute deadline.
**Then:** add `start_delay_minutes = 10` with the deadline still at 5.
**Pass:** `fires at 10.0 min` — the quiet period wins the conflict, by design.

### 11. Clean card

**Do:** `clean_flight_chance = 0.5`, reload until `Card drawn: CLEAN`.
**Pass:** No failure that flight; one `history.csv` row with `outcome = clean`
and an empty `engine`/`severity`.

### 12. History file integrity

**Do:** Accumulate a handful of events, then open `random_engine_out.history.csv`
in Excel.
**Pass:** Header row plus one row per event; columns line up; `icao` reads `C172`
/ `BE58`; `engine` is 1-based (matching the log and the GUI, not the 0-based
dataref); `clean` and `expired` rows read `grade = unscored` with the grading
columns empty, while recorded `fired` rows read `scored` with them filled (test 17).
**Watch for:** any row where a value has shifted a column — that means a comma
got through `csv_field()`.

### 13. Deck reset isolation

**Do:** Delete `random_engine_out.state`. Reload.
**Pass:** Log says `no saved deck state — starting a fresh deck`, and
`history.csv` is **untouched** — same row count as before. Your training record
must survive a deck reshuffle.

### 16. Disable on a clean card ← regression test

A crash found by code reading on 2026-09-21 and fixed before first flight. A
clean card's event carries `scenario = ""`, and because the empty string is
truthy in Lua it slipped past the `or "engine_out"` fallback in
`current_scenario()`, which then returned `nil` and was indexed.

**Do:** Set `clean_flight_chance = 0.8` (the maximum) and reload until the log
reads `Card drawn: CLEAN`. Then click **Disable (Normal Flight)**.
**Pass:** Status switches to `DISABLED (normal flight)`, the log shows
`disabled (normal flight — no failure will occur)`, and there is **no**
`attempt to index a nil value` anywhere in `Log.txt`.
**Then:** click **Enable (Arm Failure)** and confirm a fresh card is drawn.

### 17. Recorder on the ramp

**Do:** Bench config plus `grade_window_seconds = 20`. Reload. While the countdown
runs, wiggle the rudder and yoke; when the failure fires, move the rudder again
and — in the Baron — cut **one** engine's mixture, then wait out the window.
**Pass:**
- The settings window reads `Recording your response... n / 20 s` while it counts.
- The log shows `recorder finished (complete)` and a `history +=` line **after**
  the window — not at `FAILURE TRIGGERED`.
- The history row has `reaction_s`, `ias_min`, `max_bank`, `max_slip`,
  `alt_loss_ft`, `hdg_dev`, `ap_pct` filled, `grade = scored`, and `notes` like
  `ref_hdg=...; hdg_avg=...; settle_s=...; first=rudder; cut=eng2@7.5s;
  ended=complete; window=20s; trace=random_engine_out.lasttrace.csv`.
- `ias_target` reads **100** in the stock Baron (Vyse) and **68** in the stock
  C172 (best glide). Blank means the speed lookup failed — see *Unconfirmed
  details*.
- `correct_engine` is `1` if you cut the failed engine's mixture and `0` if you cut
  the other; blank in the C172.
- `random_engine_out.lasttrace.csv` exists: a header and roughly 100–160 rows
  (4 Hz over 20 s, plus whatever pre-failure history was buffered), `t_s` negative
  at the top and `0.00` at the failure.
- The window did **not** end early. On the ramp with `require_airborne = false`
  touchdown must not end it — that rule only applies once you have been airborne
  since the failure.

### 18. Debrief window

**Do:** After test 17, click **Show Debrief** in the settings window.
**Pass:** A second window opens with the numbers and three graphs — heading
deviation (green ±band, grey zero line), airspeed (blue Vyse band and red Vmca in
the Baron), height above ground — each with a red vertical line at the failure
and cyan lines for your actions, with the same actions listed underneath.
**Close Debrief** and the window's **X** both close it without a crash, it reopens
cleanly, and a second recorded failure updates it in place.
**Watch for:** blank graphs, lines drawn outside their boxes, or a
`debrief drawing failed` log line — the `DrawList_*` calls and colour format were
copied from the FlyWithLua demo scripts but never seen running.
**On the ramp** the heading and height traces are flat lines. That is correct: the
test is that the plumbing draws, not that the graph is interesting.

### 19. Recorder isolation ← the safety net

The recorder must never be able to cost you the failure logic you have already
flown with.

**Do:** Rename `Modules\reo_recorder.lua` to `reo_recorder.lua.off`, reload the
scripts, run the bench config.
**Pass:** The log reads `optional module 'reo_recorder' not loaded - continuing
without it`; the card arms and the failure fires and clamps exactly as before;
`history +=` appears **at** `FAILURE TRIGGERED` (the old behaviour) with the
grading columns empty; the settings window has no recorder lines. Rename it back.
**Variant:** put a deliberate syntax error in `reo_recorder.lua` (`local x = = 1`)
and reload. Same result, with Lua's error message in that log line. Restore it.

### 21. Takeoff card on the ramp

Takeoff cards are `takeoff_low` (fires climbing through 20–150 ft AGL) and
`takeoff_climb` (150–500 ft). They are in the deck whenever
`start_delay_minutes = 0` (the launcher default) and `takeoff_cards` is not
`false`. There is one of each per 12-card deck, so reroll until you get one.

**Do:** `debug_reveal = true`, `clean_flight_chance = 0.0`, **leave
`require_airborne = true`** (so a timing card cannot fire during the ground roll),
reload. On the ground, click **Draw New Scenario Card** until the debug panel
reads `Card: takeoff_low / ...` or `takeoff_climb`.
**Pass:**
- The panel shows `Fires climbing through NNN ft AGL` and `Height now: 0 ft AGL`,
  with **no** countdown. The log has `Card drawn: TAKEOFF_LOW/... fires climbing
  through NNN ft AGL` with NNN inside the card's band.
- Taxi, run up and do a full-length ground roll: **nothing fires**, however long.
- With `debug_reveal = false` the panel says `Takeoff failures: on` but not what
  is armed or at what height.
**Then:** take off. `Height now` should track your radar altimeter (to within a
few feet: it is height above where the wheels last touched, not above sea level
or the datum), and the failure should arrive as you pass NNN. The log line is
`FAILURE TRIGGERED ... at NNN ft AGL`.

### 22. Takeoff cards and the air

A takeoff card is measured from the ground you left, so it cannot be dealt when
there is no ground to measure from.

**Do (a):** With a takeoff card armed on the ramp (test 21), take off and climb
to about 60 ft (under a `takeoff_climb` card's floor), then click **Draw New
Scenario Card** in the air.
**Pass (a):** The new card is not a takeoff card, and the log says
`held-over card takeoff_climb/... returned to the deck`. Land and click **Draw New
Scenario Card** on the ground: takeoff cards are possible again.
**Do (b):** With a takeoff card armed, make a touch-and-go (or a low pass that
never exceeds the card's height).
**Pass (b):** Nothing fires at the touch or on the roll-out, and the card is still
armed (`Held over: takeoff_... ` in the debug panel). It fires on the next
takeoff when you climb through its height.
**Do (c):** With a takeoff card armed, load a new flight from the ramp.
**Pass (c):** `history.csv` gains an `expired` row whose notes read `takeoff card
at NNN ft AGL; never climbed through it`, and the next flight re-arms the same
bucket as `RE-ARMED (held over)` with a **different** height.

### 23. Takeoff cards off, and the upgrade

**Do (a):** `takeoff_cards = false`, delete `random_engine_out.state`, reload.
**Pass (a):** `new timing deck shuffled | 9 cards (6 failure incl. 0 takeoff, 3
clean ...)`, the panel says `Takeoff failures: off`, and no card is ever
`takeoff_*`.
**Do (b):** Remove that line, set `start_delay_minutes = 5`, reload.
**Pass (b):** The same: `Takeoff failures: off`. Quiet minutes promise no failure
right after liftoff, so they switch takeoff cards off.
**Do (c):** Restore the config, then reload with a `random_engine_out.state` from
before this feature (no `deck_version` line).
**Pass (c):** One `saved deck predates takeoff cards` line, a new 12-card deck, and
a `deck_version = 2` line in the state file afterwards.

### 26. Practice focus panel

**Do:** `debug_reveal = true`, reload (or start with `tools\practice-launch.bat check`,
which also sets `clean_flight_chance = 0`). In the settings window click **Practice
focus...**, then try each choice in turn.
**Pass:**
- The window shows `Practice: Surprise me`, and the section lists *Surprise me*,
  *Takeoff & climb-out*, *Cruise*, *Descent & pattern*, *Either engine / Engine 1 /
  Engine 2* (twin only) and *Any severity / Light / Heavy / Total*, with a filled
  circle on the current choice. Every radio button responds to a click and none
  moves another (ImGui identifies a widget by its label, so a duplicate label would).
- Picking **Cruise** replaces the card at once: the debug panel reads `Card: mid / ...`.
  **Descent & pattern** gives `late`. **Takeoff & climb-out** gives `takeoff_low`,
  `takeoff_climb` or `early`. **Engine 2** makes `Target engine: 2` every time you click
  **Draw New Scenario Card**; **Total** makes every card total.
- The summary line follows: `Practice: Cruise, engine 2, total`.
- **Surprise me** goes back to the deck: `random_engine_out.state` has one card fewer in
  `deck` than it had before you left, and `pending_bucket` is set again.
- Log: `practice choices now focus=... engine=... severity=...`; no `practice panel
  failed` and no `practice card failed`.
**Also check:** with a failure already running, changing a choice does **not** clear it.
The window keeps reading `FAILURE ACTIVE` and the choice applies to the next card.
**Watch for:** the section running off the bottom of the window (it is resizable; tell
Claude the size you needed), or `?` characters where text should be.

### 27. Launcher test modes

**Do:** `tools\practice-launch.bat bench`, then (separately) `check`, then `armed 0 25
takeoff`, and read `random_engine_out.cfg` after each.
**Pass:** `bench` writes `session_minutes = 1`, `require_airborne = false`,
`clean_flight_chance = 0`, `debug_reveal = true`, `grade_window_seconds = 20`,
`takeoff_cards = false`; `check` writes `clean_flight_chance = 0`, `debug_reveal = true`
and `practice_focus = takeoff`; the third writes `practice_focus = takeoff` only. A typo
(`... armed 0 25 bogus` or a nonsense mode) prints an error and writes **nothing**. The
next ordinary launch rewrites the file with the normal settings.

### 28. Dead engine (real engine failure)

**Do:** Baron, both engines running, parking brake on. Make the next card a total
failure and the mode dead: `set PRACTICE_SEVERITY=total`, `set TOTAL_FAILURE_MODE=dead`,
then `tools\practice-launch.bat bench` (or, with the window open: **Practice focus...**
then **Total** and **Dead engine**).
**Pass:**
- The log has `REAL engine failure on engine N (sim/operation/failures/rel_engfaiM set
  to 6, reads back 6)` and `random_engine_out.state` says `dead_engine = M`.
- The engine **stops without you touching the mixture**. Its alternator annunciator
  comes on by itself, and so does that side's vacuum warning (the suction needle
  follows the other pump, so it may not drop). It cannot be restarted while the
  failure is held.
- **Clear Failure / Reset**: the log says `engine N failure released (it stays
  stopped until you restart it)`, the state file says `dead_engine = none`, and the
  engine is still stopped until you start it yourself. Then start it.
- Each other way out releases it too: **Draw New Scenario Card**, **Disable (Normal
  Flight)** and loading a new flight while the failure is active. And with a failure
  active, FlyWithLua -> **Reload all Lua scripts**: at load the log says `engine N failure released`, and the engine can be restarted.
- A light or heavy failure in the same mode is still a throttle failure (no `REAL
  engine failure` line).
**Watch for:** `could not set sim/operation/failures/rel_engfai...` (the failure was
flown as idle power instead), an engine that keeps running after the log said the
failure was set, or one that is still unstartable after a release. Each means the
dataref does not behave the way the script assumes.

---

## Flight tests

Restore the real config first. These are the ones that tell you whether the
thing is actually useful, rather than merely working.

### 14. C172 — 25-minute block

```cmd
set FAILURE_DEADLINE=18
tools\practice-launch.bat armed 0 25
```

**Fly:** A normal circuit or a departure to the practice area.
**Pass:** The failure arrives at a plausible point in the flight, the aircraft
remains flyable, and you can run the checklist against it. Afterwards the log
should show the card firing within your actual airborne time, and `history.csv`
should have an `outcome = fired` row with a sensible `fired_at_min`.
**Note:** with `session_minutes = 25` and a real 15–18 min airborne time, the
`failure_deadline_minutes = 18` is doing the work here. Without it, late cards
land past your landing.

### 15. BE58 Baron — asymmetric

**Fly:** Same, in the twin.
**Pass:** The log names which engine failed; confirm that's the one that actually
lost power, and that the live engine stays fully controllable. Fly it as a real
engine-out: identify, verify, blue line, secure.
**Worth noting for yourself:** whether you reached for the correct engine first.
The recorder now measures that (`correct_engine`), and it's the metric most worth
having in a twin.

### 20. BE58 Baron — hold a heading through an engine loss

**Fly:** At cruise, hand-flown (autopilot **off**), on any steady heading (a cardinal one
is only easier to read), with a normal `armed` session. When it fails, hold the heading
and fly the securing flow; then keep flying (or land) until two minutes have passed.
[OPERATIONAL-CHECK.md](OPERATIONAL-CHECK.md) Part 5 is the guided version: a short VFR
flight in VR, with the failure timed into the first minutes of the flight.
**Pass:**
- The history row has a plausible `hdg_dev` — the worst the nose strayed from the
  heading you had at the failure — and `grade = scored`. Cross-check it against what you remember of the swing.
- **Show Debrief**: the heading trace starts flat at 0, leaves 0 when the engine
  fails, and your correction is visible. Cyan markers sit where you moved the
  rudder and cut the mixture; `correct_engine = 1` if you secured the right one.
- Re-run with the autopilot **on**: `ap_pct` is high and the row reads
  `outcome = ap_flown`, `grade = unscored`.
  (Parked 2026-11-27: not flown yet, and the `ap_flown` branch has no headless test.)
**If `reaction_s` is ~0.0–0.3 s:** a hardware axis is jittering past the 0.10
threshold. Open `random_engine_out.lasttrace.csv` and look at the `rudder` and
`yoke_*` columns before `t_s = 0`.
**If a failure is hand-flown at a turn:** the debrief should say heading was not
scored (you were turning), not show a meaningless trace.

### 24. C172 — a takeoff failure

The point of the takeoff cards: the failure you cannot practise by waiting for a
timing card, because even `early` is minutes after liftoff.

```cmd
tools\practice-launch.bat armed 0 25
```

**Fly:** Departures from a short field (or the runway your own scenario needs),
with `debug_reveal = true` for the first few so you can see which card is armed.
Press **Draw New Scenario Card** on the ramp until it is a takeoff card. Take off,
fly it the way you would, and when the engine goes fly the airplane.
**Pass:**
- The failure arrives as you climb through the card's height (check the log's
  `at NNN ft AGL` against your altimeter or radar altimeter).
- The history row reads `bucket = takeoff_low` (or `takeoff_climb`) with a `fired`
  outcome; `fired_at_min` is minutes since liftoff, so it is small (about 0.1–0.5).
- **Show Debrief**: the height graph is above ground (the failure came below
  1000 ft) and starts near the card's height, with your descent after it.
  `alt_loss_ft` and the speed band against best glide are the numbers to read.
  A landing straight ahead ends the window at touchdown, so expect a short trace
  and fewer samples than a cruise failure.
**Judge for yourself:** whether 20–150 and 150–500 ft are the right bands for the
way you fly. They are three config keys (`takeoff_min_ft`, `takeoff_split_ft`,
`takeoff_max_ft`), so change them rather than putting up with a band that is wrong.

### 25. BE58 Baron — a takeoff failure in the twin

**Fly:** Same, in the twin. Gear down and a prop that is not yet feathered is what
makes a low failure dangerous, which is why `takeoff_climb` reaches up to 500 ft.
**Pass:** As test 24, plus: `correct_engine` is recorded if you cut a mixture, the
reference speed is Vyse, and the debrief marks `Vmca` (84 kt in the stock Baron).
**Worth noting for yourself:** whether the speed you held after the failure was
above Vmca. The debrief's one physical check (lowest speed against Vmca) matters
more here than at cruise.

---

## Pilot notes

- **`Log.txt` is a full spoiler.** It logs the drawn card, its target time and the
  target engine at draw time. Read it after landing, or treat a session as
  debugging rather than practice.
- **`history.csv` is spoiler-free** — it only records what already resolved. Safe
  to open any time, including mid-session.
- **`debug_reveal = true` is for testing only.** It puts the countdown and target
  engine in the GUI, which removes the entire point of the deck.

## Known quirks — not bugs, don't chase them

- Each manual **Draw New Scenario Card** increments the GUI's "Flights flown"
  counter. Rapid reroll testing inflates it.
- A manually rerolled card that was armed leaves **no** history row. The card
  goes back into the deck, so nothing is lost — it just isn't training data.
- Rapid reroll testing legitimately piles up `clean` rows.
- If FlyWithLua reloads all scripts mid-flight with a card still armed, no
  `expired` row is written — the Lua state is destroyed first. The card itself
  survives in `.state`.
- The same applies to a failure that is still being recorded: a script reload, or
  closing X-Plane, inside the window loses that row (and its trace). The card is
  spent either way.
- `random_engine_out.lasttrace.csv` is overwritten by each recorded failure; only
  the latest trace is kept. The per-event numbers accumulate in the history CSV.
- A takeoff card fires on a *climb through* its height, measured from where the
  wheels last touched the ground. A balloon on a landing that rises above a low
  card's height (20–150 ft) while that card is still armed counts as a climb and
  fires it. Rare, and it does mean an engine failure on short final.
- A takeoff card dropped 3000 ft up by a reposition is deliberately **not** fired:
  it never crossed the height. It waits for the next real takeoff instead.
- A dead-engine failure is released, not undone: the engine stays stopped after Clear,
  Draw New or a new flight, and starting it is up to you. A script reload while one is
  active releases it as soon as it loads (the state file's `dead_engine` line is how the
  new run knows).
- Practice cards (a focus or a fixed severity) are not held over and leave the saved
  deck alone: one that never fires is just an `expired` row, and going back to
  **Surprise me** deals from the deck again. Choosing anything in the practice
  section re-deals at once, which counts like **Draw New Scenario Card** (the flights
  counter goes up, and the replaced armed card leaves no history row).

## Unconfirmed details — verify on first run

- `float_wnd_create(340, 320, 1, true)` passes decoration `1`. The function
  exists in `FlyWithLua.xpl`, but that argument's visual meaning was never
  confirmed. If the window looks wrong (no title bar, odd chrome, wrong size),
  that argument is the first thing to change.
- `do_sometimes`' cadence is believed to be ~10 s but wasn't verifiable from the
  local docs. It bounds how long the gap in test 9 lasts, so read it off the
  first run's log timestamps.
- **Recorder:** `AIRCRAFT_PATH` is handled whether FlyWithLua sets it to the
  aircraft folder or to the `.acf` file, but which one it is was not confirmed.
  If `ias_target` is blank for the C172, that is the first suspect.
- **Recorder:** `sim/aircraft/overflow/acf_Vyse` is assumed to be knots (its
  `DataRefs.txt` unit is `???`). It is sanity-bounded to 30–400 and falls back to
  the `.acf`'s `_Vyse_kts`.
- **Recorder:** "mixture cut" means a mixture lever below 0.15 and "prop moved"
  means a change over 0.20. Those are guesses at how the Baron's levers map onto
  0–1. The trace file's `mix_failed`/`mix_good_min`/`prop_failed` columns show the
  real values if a marker looks wrong.
- **Takeoff cards:** `sim/flightmodel/position/y_agl` is assumed to be metres
  above the terrain under the aircraft (`DataRefs.txt` says so), reading roughly
  1–2 m sitting on the runway. The script subtracts the last on-ground reading, so
  the height it uses should match your radar altimeter. The debug panel's
  `Height now` is that number. If it disagrees by more than a few feet, that is
  the first thing to look at.
- **Takeoff cards:** the new height dataref is bound with `pcall(dataref, ...)`,
  exactly like the recorder's. That pattern has not been seen running in
  FlyWithLua. If `Log.txt` shows `could not bind` lines for *both*, suspect the
  `pcall` rather than the datarefs; takeoff cards and the recorder would both be
  off, and everything else would be normal.
- **Takeoff cards:** `onground_any` is assumed to read `0` from the moment the
  wheels leave the runway (the flight clock already relies on that). If a card
  never fires although `Height now` climbs, check that first.
- **Dead engine:** `rel_engfai<N>` = 6 is assumed to stop the engine at once and 0 to
  allow a restart (Laminar's own scripts treat 6 as active for every failure dataref,
  and the dataref is described as "loss of power without smoke"). That the prop then
  windmills, that feathering works, and what the stock Baron's alternator and vacuum do
  are exactly what test 28 is for. The script writes it with `set()` and reads it back
  with `get()` by name; nothing new is bound at load.
- **Practice panel:** `imgui.RadioButton` returning true on a click, and `SameLine`,
  are used as the bundled demo scripts use them. The section was seen drawn on
  2026-11-21 and worked, but looked a little cramped at 340x520. Since 2026-11-24 the
  window opens at 420x740, with space between the groups (`imgui.Dummy`, the one
  spacing call the bundled demo uses) and a wider gap between radio buttons on a row.
  The new layout has not been seen yet: say if it is still too tight, or too tall.
- **Debrief:** window size (540×720) and plot width (taken from
  `float_wnd_get_dimensions`) were not seen on screen; both are the first things to
  adjust if it looks wrong.
