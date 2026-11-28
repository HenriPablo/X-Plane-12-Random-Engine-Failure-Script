# X‑Plane 12 — Random Engine Failure (FlyWithLua)

A FlyWithLua script for X‑Plane 12 that randomly schedules and triggers a throttle reduction on one engine of single- or multi-engine aircraft. Includes an ImGui settings window and structured logging.

Failure timing is driven by a **shuffled scenario deck** that remembers what it dealt you last flight, so failures are spread across the session instead of always landing in the first two minutes — and a configurable share of flights get no failure at all. Two of the cards are **takeoff failures** that fire as you climb through a height between 20 and 500 ft: the low-level departure failure that no timing card can reach.

> **Just want to fly?** See **[QUICKSTART.md](QUICKSTART.md)** — install, launch, options, and a
> "nothing is happening" checklist. This document is the deep dive: design rationale,
> datarefs, and how the deck is built.
>
> **Testing a change?** [TESTING.md](TESTING.md) is the test card.

## Files
- `QUICKSTART.md` — Short how-to: deploy, launch, the options that matter.
- `OPERATIONAL-CHECK.md` — Plain-language walk-through for the first time the new version meets the sim: who does what, what to look for, what to tell Claude. Start here for testing.
- `TESTING.md` — Test card: bench procedures, log lines to expect, flight tests.
- `src/main.lua` — The loader (install this into FlyWithLua Scripts as `random_engine_out.lua`).
- `src/modules/reo_*.lua` — The deck, emergency catalog, history, GUI, flight recorder, debrief and helpers (install into FlyWithLua `Modules/`). **The script will not run without the core ones** (`reo_recorder` and `reo_debrief` are optional — the script flies on without them) — use the deploy scripts, which copy them all.
- `src/random_engine_out.cfg.example` — Sample per-flight config file (see “Configuring per flight”).
- `tools/practice-launch.bat` / `tools/practice-launch.sh` — One-command launcher that writes the config, then starts X‑Plane (Windows / Linux‑macOS).
- `tools/headless/` — Runs the self-test plus a fake-sim scenario suite against the real `main.lua` under plain Lua, with no X-Plane (`lua tools/headless/run.lua`). Dev tooling: the deploy scripts never copy it.
- `deploy.ps1` — PowerShell deployment helper for Windows.
- `deploy.bat` — Convenience wrapper to run `deploy.ps1` even if PowerShell execution policy is restricted.
- `deploy.sh` — Bash deployment helper for Linux/macOS.

## Quick deploy (Windows)
- Default X‑Plane path assumed: `C:\X-Plane 12`
- Default installed name: `random_engine_out.lua`

From a terminal in the project root:

```powershell
# Option A: With defaults (C:\X-Plane 12)
./deploy.ps1

# Option B: Provide a custom install path
./deploy.ps1 -XPlanePath "D:\Games\X-Plane 12"

# Option C: Change the installed filename
./deploy.ps1 -ScriptName random_engine_out.lua

# Optional flags
./deploy.ps1 -DryRun        # Show what would happen without changing files
./deploy.ps1 -Force         # Overwrite without creating a .bak timestamped backup
```

If PowerShell script execution is blocked, use the batch wrapper:

```cmd
.\deploy.bat -XPlanePath "D:\Games\X-Plane 12"
```

Keep the leading `.\`: PowerShell (the default terminal in IntelliJ on Windows) will not run a script from the current folder by its bare name, while `.\deploy.bat` works in `cmd` as well.

## Quick deploy (Linux / macOS)

```bash
./deploy.sh                                    # defaults (~/X-Plane 12)
./deploy.sh --xplane-path "/games/X-Plane 12"  # custom install path
./deploy.sh --script-name random_engine_out.lua
./deploy.sh --dry-run                          # show actions, change nothing
./deploy.sh --force                            # overwrite without a .bak backup
```

## Manual install (if you prefer)
Copy `src/main.lua` to:

```
C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\random_engine_out.lua
```

…and every `src/modules/reo_*.lua` to:

```
C:\X-Plane 12\Resources\plugins\FlyWithLua\Modules\
```

FlyWithLua puts its `Modules` folder on `package.path` (see `Internals/FlyWithLua.ini`), which is how `require("reo_deck")` resolves. Miss this step and `Log.txt` says `FATAL — could not load module`.

## Using the script in X‑Plane
1. Start X‑Plane and load an aircraft with at least one engine.
2. The “Random Engine Failure Settings” window opens automatically; reopen it from the FlyWithLua **Macros** menu if you hide it.
3. It draws a scenario card automatically once engines are detected. Use **Disable (Normal Flight)** to fly without a failure, **Enable (Arm Failure)** to re‑arm, or **Draw New Scenario Card** to reroll immediately.
4. Take off. The clock only starts at liftoff and only runs while the sim is unpaused, so taxi time and coffee breaks never burn the window.
5. Watch `Log.txt` for lines prefixed with `Random Engine Failure:` to see the card drawn, the liftoff timestamp, the trigger, and the one‑time clamp message.

The settings window deliberately does **not** show a countdown — knowing the number is what made the old behaviour predictable. Set `debug_reveal = true` in the config to get the spoilers back while testing.

## How the scenario deck works

Rather than rolling fresh dice every flight, the script deals from a deck and writes the remaining cards to disk. A card that has been spent cannot come back until the deck recycles, which is what turns *"it probably won't be early again"* into *"it can't be early again yet."*

**Timing deck** — two cards each of `early` (5–25% into the session), `mid` (25–65%) and `late` (65–100%), one each of `takeoff_low` and `takeoff_climb` (see *Takeoff cards* below), plus enough `clean` cards to hit `clean_flight_chance`. At the default 0.35 that is a 12‑card deck: 4 clean, 2 early, 2 mid, 2 late, 1 takeoff_low, 1 takeoff_climb.

**Severity deck** — two cards each of `light` (30–55% power loss), `heavy` (55–85%) and `total` (driven to idle), drawn separately so the mix stays even regardless of timing.

Both decks are arranged so consecutive flights never repeat the same bucket. Clean cards are exempt — forbidding *those* from repeating would make clean and failure flights alternate, which is its own kind of predictable.

Percentages over a full deck are exact **per card dealt**, not merely average: with the defaults, exactly 1 in 3 cards dealt is a clean card, and you never get two `early` failures back to back.

Note the distinction between cards and flights. A clean card resolves the moment it is dealt, so it costs one card and one flight. A failure card that never fires is re-armed next flight *without* a new card being dealt — one card, two or more flights. So with `E` expiries per deck:

```
flights per deck         = 12 + E
flights with no failure  = 4 clean + E expired
quiet-flight rate        = (4 + E) / (12 + E)
```

At `E = 0` that's the advertised 33%. At `E = 3` it's 7 in 15, about 47%. **This is the number that matters if failures feel too rare** — and the knob that fixes it is `failure_deadline_minutes`, not the deck. Carry-over guarantees you never *lose* a card; it does nothing to stop a card being scheduled past the end of your flight in the first place.

`E` is not guesswork: it is the number of `outcome = expired` rows in `random_engine_out.history.csv`. Count them, and if there are more than a couple, lower `failure_deadline_minutes` to match your real airborne time.

### Takeoff cards

The earliest a timing card can fire is `early`: 5% of a 25-minute session, 75 seconds after liftoff and well clear of the runway. The failure that matters most on departure never gets dealt. So the deck also holds two **takeoff cards**, one of each per deck, which fire when you climb through a height instead of at a time:

| Card | Fires as you climb through | Why that band |
| --- | --- | --- |
| `takeoff_low` | 20–150 ft above the ground you took off from | A single lands straight ahead; a twin has no time for anything but flying the airplane |
| `takeoff_climb` | 150–500 ft | A single's turn-back decision lives here; a light twin stays critical until the gear is up, the prop is feathered and it is at Vyse and climbing |

The exact height is drawn per card, so you cannot know it. Engine and severity come from the same rolls and severity deck as any other card. The three edges are config keys: `takeoff_min_ft`, `takeoff_split_ft`, `takeoff_max_ft`.

How a takeoff card behaves:

- **It waits for a climb, not for the clock.** It fires on the frame your height passes the drawn height *upward*. Height is the aircraft's `y_agl` less its reading the last time the wheels were on the ground, so it tracks a radar altimeter rather than the reference point's height sitting on the runway.
- **Taxi, run-up and the ground roll never trigger it**, however long. A touch-and-go keeps it armed and it fires on the next takeoff. A reposition that drops you hundreds of feet up in a single frame is not a climb, and does not fire it either.
- **It is only ever dealt with the wheels on the ground.** Armed in the air (Draw New Scenario Card mid-flight, a flight loaded airborne) there is no ground to measure from, so takeoff cards are *skipped, not spent*: they keep their place in the deck and the next card is dealt instead. A held-over takeoff card is put back the same way when the next flight starts airborne.
- **It is in the deck only while `start_delay_minutes = 0`** (the launcher default), because quiet minutes promise no failure right after liftoff, and only while `takeoff_cards` is not `false`. Switch either off and any takeoff cards in a saved deck are dropped rather than left to clog it.
- **Held over like any other card** if the flight ends first: an `expired` row with the note `takeoff card at NNN ft AGL; never climbed through it`, then re-armed next flight with a re-rolled height.
- **The recorder needs nothing special.** Its rolling buffer already covers the takeoff roll, and the debrief's height graph is above ground for failures below 1000 ft. Landing straight ahead ends the window at touchdown, so the trace is short.

As everywhere in this script, a `total` failure is the throttle held at idle, which glides a little better than a genuinely dead engine. A saved deck from before takeoff cards existed is reshuffled once on first load so they join the rotation straight away.

### Practice focus

"Surprise me" is the deck described above. To work on something in particular, click **Practice focus...** in the settings window:

| Choice | What you get |
| --- | --- |
| **Surprise me** | The saved deck, exactly as it always was (the default) |
| **Takeoff & climb-out** | The takeoff cards (`takeoff_low`, `takeoff_climb`) and `early` |
| **Cruise** | `mid` |
| **Descent & pattern** | `late` |
| **Which engine** (twins) | Either engine, or always engine 1, 2, ... |
| **How bad** | Any severity, or always light, heavy or total |

A choice takes effect at once: a card that has not fired is replaced, so what you picked is what you get next. A failure that is already running is left alone and the choice applies to the next card.

How it relates to the deck:

- **A focus or a fixed severity deals practice cards**, drawn at random from the chosen buckets (still avoiding the bucket you just flew, still honouring `clean_flight_chance`). They do not spend the saved deck and are not held over, so the deck's exact rates belong to Surprise me and nothing else, and the deck is where you left it when you go back. A practice card that never fires just expires (an `expired` row).
- **A fixed engine alone is not practice.** It only overrides which engine the roll picks, so Surprise me stays the deck. A pin the aircraft cannot honour (engine 2 on a single) is ignored.
- **The focus names are the deck's own buckets.** Only the takeoff cards are tied to a phase of flight (a climb through a height). `early`, `mid` and `late` fire at a point in the *session's* flying time, so Cruise and Descent & pattern say when in the session, not a detected phase.
- **Practice rows are tagged.** The history `notes` gain `practice=takeoff` (plus `sev=` and `eng=` when fixed), so whatever reads the history later can tell practice from the rotation.
- **Choices last for the session.** Nothing in the panel is saved. To start in a focus every time, set `practice_focus` in the config, or give the launcher a 4th argument (below).
- **If the practice code ever faults**, the card is dealt from the deck instead and the fault is logged; the panel section also switches itself off rather than disturb the rest of the window.

Not built yet from the original idea: "Dual failure" and "Climbs at Vx" (both need a second kind of emergency, or a declared Vx, first), and a "what" selector, which only means something once there is more than one emergency in the catalog.

### Dead-engine failures (opt-in)

By default a "total" failure holds the failed engine's throttle at idle power. That is a CFI pulling the power: the engine keeps running, so it glides better than a dead engine, feathering makes little difference, and nothing the engine drives stops until you secure it yourself. For realism there is a second kind, switched on with `total_failure_mode = dead` (or the **A total failure is: Dead engine** choice in the Practice focus section, or `set TOTAL_FAILURE_MODE=dead` before the launcher):

- **A real engine failure.** The script sets X-Plane's own `rel_engfai<N>` failure ("Engine Failure - loss of power without smoke") to its active value on the engine that was dealt. X-Plane then does the rest: the engine stops, the prop windmills, and the alternator and vacuum pump on that side stop turning, which is where their annunciators and the per-side vacuum warning come from. The script does not imitate any of that, which is why this is the answer to "dead-engine accessory failures".
- **Only a failure that takes all the power**: a `total` card, unless `max_reduction` is below 1.0 (which says you do not want the engine taken away entirely), or any card if `min_reduction` has been raised to 1.0. Light and heavy failures stay throttle failures.
- **It stays dead until it is released.** The script lets it go whenever the card that caused it ends: **Clear Failure / Reset**, **Draw New Scenario Card**, **Disable (Normal Flight)**, a new flight, and the load of a reloaded script (the failure is also noted in `random_engine_out.state` as `dead_engine`, so a reloaded script finds one its predecessor left behind). Releasing does **not** restart the engine: after Clear you relight it yourself, which is itself worth practising.
- **The kind is fixed when the card fires.** Switching the choice in the panel affects the next failure, not one that is running, and does not re-deal a card that is already armed.
- **If X-Plane will not take the failure** (the `set()` throws), the failure is flown as idle power instead and the log says so.
- The history row of a real failure is tagged `fail=dead` in `notes`. The throttle clamp keeps running as before; on a dead engine it is moot.
- **The practice launcher asks for it.** In `armed` mode (what a desktop shortcut with no arguments runs) the launcher writes `total_failure_mode = dead`; `set TOTAL_FAILURE_MODE=idle` before it gives the throttle-at-idle failure back. `bench`, `check`, `off`, and a script started with no launcher at all, keep the default, idle.

This is built and tested against a fake sim only: that X-Plane really treats the failure as described, and what the Baron's accessories then do, is checked in [OPERATIONAL-CHECK.md](OPERATIONAL-CHECK.md).

### Held-over cards

That exactness depends on one more rule: **a card that was armed but never fired is not spent.** If the flight ends first — or a `late` card was scheduled past the end of your real airborne time — the card is stored as `pending_bucket` / `pending_severity` and re-armed on the next flight. Its bucket and severity carry over; the exact second and the target engine are re-rolled, so a card coming back is not a card you can predict.

Without this, long `session_minutes` values quietly bias you toward quiet flights: every unreachable `late` card would vanish from the deck having done nothing. Use `failure_deadline_minutes` to stop them being scheduled out of reach in the first place.

A new flight is detected via `sim/time/total_flight_time_sec` going backwards, so repositioning or restarting re-arms cleanly rather than inheriting a clock that already ran past the target.

## Training history

Every card the script deals is recorded in `random_engine_out.history.csv`, next to the config — one row, appended when the card resolves:

| `outcome` | When it is written |
| --- | --- |
| `clean` | At draw: a clean card, nothing was going to happen |
| `fired` | When the recorder's window closes (two minutes after the failure by default, or sooner — see below), with `fired_at_min` and the grading columns filled. With `recorder = false`, or if the recorder has faulted, at trigger exactly as before |
| `ap_flown` | As `fired`, but the autopilot was engaged for at least half of the window: the card was played, the measurements are the autopilot's, and `grade` is `unscored` so nothing grades or adapts on it |
| `expired` | A new flight was detected while the card was still armed; `notes` records scheduled-versus-reached minutes (for a takeoff card, the height it was waiting for) |

Column 1 is a schema version, and the grading columns (`reaction_s`, `correct_engine`, `ias_target`, `ias_min`, `ias_in_band_pct`, `max_bank`, `max_slip`, `alt_loss_ft`, `hdg_dev`, `ap_pct`) were reserved from the start so the header never changes — the recorder fills them for `fired` rows, and they stay empty for `clean` and `expired` ones. `grade` reads `scored` for a measured, hand-flown event and `unscored` otherwise. It is deliberately not pass/fail: verdicts are derived from the raw numbers when you look at them, so changing a band never leaves stale grades in old rows. `bucket` is one of `early`, `mid`, `late`, `takeoff_low`, `takeoff_climb` or `clean`.

Commas, quotes and newlines are substituted rather than quoted, so the file needs no CSV parser and opens cleanly in Excel. It rotates to `.old` past 5000 rows. Unlike `Log.txt` it contains no spoilers, and deleting `random_engine_out.state` does not touch it.

## Flight recorder and debrief

The history says *what* you were dealt. The recorder measures *how you flew it*.

While a card is armed the script keeps a rolling 20 seconds of flight data. When the failure fires it freezes that, keeps sampling at 4 Hz for `grade_window_seconds` (default 120), then scores the trace. The window ends early at touchdown, on a crash, when a new flight is detected, or when you clear or disable the failure — whatever was captured is still scored and written.

| Measurement | Definition |
| --- | --- |
| `hdg_dev` | Worst heading excursion from the heading you were on **at the instant of failure**, wrap-safe through north. Not scored if you were turning when it hit (heading moved more than 10° in the preceding 6 s) — there is no heading to hold. `notes` adds the mean excursion and the time you were last outside the band (`settle_s`) |
| `reaction_s` | First meaningful input after the failure: the yoke (either axis) or rudder moved more than 0.10 on its −1…+1 scale (a tenth of full deflection), or a throttle/mixture/prop lever moved more than 0.05 on its 0…1 scale, relative to where it was when the failure fired. `notes` adds which control (`first=`) and when the rudder first moved (`rudder_s=`) |
| `correct_engine` | Twins only: `1` if the first mixture you cut was the failed engine's, `0` if it was a good engine's. Blank if you never cut one |
| `ias_target`, `ias_in_band_pct` | Vyse for multi-engine aircraft, best glide for singles — read from the aircraft's own data. In-band is the share of time within `grade_ias_band_kt` **after you first reach the band**, so the unavoidable transient (slowing from cruise, accelerating after rotation) is not held against you. Aircraft that declare no such speed leave both blank: a grade against an invented target is worse than none |
| `ias_min`, `max_bank`, `max_slip`, `alt_loss_ft` | Lowest airspeed, largest bank, largest ball deflection, and the most height given away below the altitude at failure. These are observations, so they are recorded whether or not a target exists |
| `ap_pct` | Share of the window the autopilot servos were engaged |

Click **Show Debrief** in the settings window once an event has been recorded. It shows these numbers with `[ok]` / `[MISS]` marks, and three graphs — heading deviation (with the `grade_hdg_band_deg` band), airspeed (with the Vyse/best-glide band and Vmca), and height (above ground when the failure came below 1000 ft, otherwise change from the altitude at failure) — with a red line at the failure and a cyan line for each thing you did (first input, mixture cut, prop moved, gear up, touchdown). The debrief is never opened for you: you may be busy landing. Raw samples of the latest failure are in `random_engine_out.lasttrace.csv` (overwritten each time) for Excel; per-event numbers accumulate in the history CSV.

The recorder is an **observer** and is built so it cannot take the failure logic down with it: `reo_recorder.lua` and `reo_debrief.lua` are optional modules (a missing file or a syntax error is logged and the script flies on without them), every call into them goes through `pcall`, and a fault switches the recorder off for the session while still writing the card's history row. `recorder = false` turns it off by config.

Limits worth knowing: the heading band and airspeed band are placeholders (±10°, ±5 kt) until you set your own standard. The row for a failure is written when the window closes, so closing X-Plane or reloading the scripts inside that window loses it. Reaction time uses thresholds on the control axes, so a hardware axis that jitters by more than a tenth of full deflection would read as an instant input — the trace file shows the raw axes if a number looks wrong.

### Deck memory

The remaining cards live in `random_engine_out.state`, next to the config:

```
C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\random_engine_out.state
```

Delete it to reset the rotation — worth doing after changing `clean_flight_chance`, or when starting a fresh training block.

You should also see on load:
```
Random Engine Failure script loaded successfully!
```

## Controlling whether/when it runs

By default the script arms automatically for any aircraft with engines. There are three ways to change that per flight — no code editing required.

X‑Plane does **not** pass command-line arguments to FlyWithLua scripts, so there is no `X-Plane.exe --no-failure` style flag. The supported mechanisms are:

**1. In‑sim toggle (quickest).** Open the settings window and click **Disable (Normal Flight)**. This releases any active override and guarantees a normal session. Re‑enable any time.

**2. Config file (persists across restarts).** Copy `src/random_engine_out.cfg.example` next to the installed script and rename it to `random_engine_out.cfg`:

```
C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\random_engine_out.cfg
```

Keys (all optional; missing ones use defaults):

| Key | Meaning | Default |
| --- | --- | --- |
| `enabled` | `false` = normal flight, no failure | `true` |
| `session_minutes` | Nominal session length in **flying** minutes; timing scales to it | `25` |
| `clean_flight_chance` | Share of flights that draw a `clean` card and get no failure (0.0–0.8) | `0.35` |
| `start_delay_minutes` | Guaranteed quiet minutes **after liftoff**; floors the drawn time | `0` |
| `failure_deadline_minutes` | Latest point of flight a failure may fire; caps the drawn time so late cards can't overshoot your real airborne time (`0` = no backstop) | `0` |
| `require_airborne` | Start the clock at liftoff rather than at arming (`false` for ground testing) | `true` |
| `min_reduction` / `max_reduction` | Range the light/heavy/total severity bands are clamped into | `0.3` / `1.0` |
| `debug_reveal` | Show the drawn card, countdown and remaining deck in the GUI | `false` |
| `takeoff_cards` | Deal the low-level takeoff failures (also needs `start_delay_minutes = 0`; see “Takeoff cards”) | `true` |
| `takeoff_min_ft` / `takeoff_split_ft` / `takeoff_max_ft` | Feet above ground: `takeoff_low` fires between min and split, `takeoff_climb` between split and max. Kept in order for you (min 10–1000, max at least min + 20) | `20` / `150` / `500` |
| `practice_focus` | Starting focus: `any` (the deck), `takeoff`, `cruise` or `arrival` (see “Practice focus”) | `any` |
| `practice_engine` | Always fail this engine (1-based); `0` or `random` = either | `0` |
| `practice_severity` | Always this severity: `light`, `heavy` or `total`; `any` = the deck | `any` |
| `total_failure_mode` | `idle` = a total failure is the throttle held at idle; `dead` = a real engine failure (see “Dead-engine failures”); the launcher's `armed` mode writes `dead` | `idle` |
| `recorder` | Record and measure how you fly each failure (see “Flight recorder and debrief”) | `true` |
| `grade_window_seconds` | How long after the failure the recorder keeps measuring (20–600) | `120` |
| `grade_hdg_band_deg` | Heading band for the debrief verdict — a placeholder, set your own standard (2–45) | `10` |
| `grade_ias_band_kt` | Airspeed band around Vyse / best glide for the debrief (1–30) | `5` |

Retired: `min_wait_minutes` / `max_wait_minutes` are ignored (and logged) — timing now comes from `session_minutes` plus the card deck.

The file is read on load and on “Reload all Lua scripts”.

**3. Launcher (the “from the command line” answer).** `tools/practice-launch.bat` writes the config and then starts X‑Plane, so a single command controls the session:

```cmd
:: Windows
tools\practice-launch.bat              :: same as "armed"
tools\practice-launch.bat armed        :: failures enabled, 25-minute session
tools\practice-launch.bat armed 10     :: enabled, at least 10 min of quiet flying first
tools\practice-launch.bat armed 0 50   :: enabled, 50-minute session (two pomodoros)
tools\practice-launch.bat armed 0 25 takeoff  :: enabled, working on takeoff and climb-out
tools\practice-launch.bat off          :: normal flight (failures disabled)
tools\practice-launch.bat bench        :: TEST: a failure within a minute, even on the ground
tools\practice-launch.bat check        :: TEST: takeoff failures, card shown in the window
```

```bash
# Linux / macOS
./tools/practice-launch.sh             # same as "armed"
./tools/practice-launch.sh armed       # failures enabled, 25-minute session
./tools/practice-launch.sh armed 10    # enabled, at least 10 min of quiet flying first
./tools/practice-launch.sh armed 0 50  # enabled, 50-minute session (two pomodoros)
./tools/practice-launch.sh armed 0 25 takeoff  # enabled, working on takeoff and climb-out
./tools/practice-launch.sh off         # normal flight (failures disabled)
./tools/practice-launch.sh bench       # TEST: a failure within a minute, even on the ground
./tools/practice-launch.sh check       # TEST: takeoff failures, card shown in the window
```

The optional 4th argument is the practice focus: `any` (the default), `takeoff`, `cruise` or `arrival`. `bench` and `check` are for testing a new build ([OPERATIONAL-CHECK.md](OPERATIONAL-CHECK.md)): `bench` makes a failure arrive within about a minute even on the ground, with the card shown and a 20 second recording window; `check` deals takeoff failures with the card shown. Like every launch they rewrite the config, so your next normal launch puts the normal settings back. Mistyped modes and focuses are rejected rather than guessed at.

Armed is the default, so a desktop shortcut to the launcher (which passes no arguments) arms the session. Put arguments after the path in the shortcut’s Target field to change that.

Set `XPLANE_PATH` first if X‑Plane isn’t at the default location (`C:\X-Plane 12` on Windows, `~/X-Plane 12` on Linux/macOS). `CLEAN_FLIGHT_CHANCE`, `FAILURE_DEADLINE`, `DEBUG_REVEAL`, `PRACTICE_ENGINE`, `PRACTICE_SEVERITY`, `TOTAL_FAILURE_MODE`, `TAKEOFF_CARDS` and `TAKEOFF_MIN_FT` / `TAKEOFF_SPLIT_FT` / `TAKEOFF_MAX_FT` are also honoured as environment overrides (`set TAKEOFF_CARDS=false` before the launcher turns takeoff failures off; `set TOTAL_FAILURE_MODE=idle` turns off the dead-engine default of `armed` mode).

The launchers rewrite `random_engine_out.cfg` from scratch, so any key they don’t emit falls back to the script default. They never touch `random_engine_out.state`, so the deck rotation carries across launches.

## Troubleshooting
- Script quarantined: Ensure we bind `THROTTLE_RATIO` as a table. This repo already uses `THROTTLE_RATIO = dataref_table("sim/flightmodel/engine/ENGN_thro")`.
- No-engine aircraft: the script stays idle and keeps re-checking for engines (no permanent self-disable), so it also handles aircraft that finish loading a moment after the script does.
- FlyWithLua not installed: `deploy.ps1` will still create the `Scripts` folder, but you must install the plugin for the script to run.
- Reload after updating: Use FlyWithLua → "Reload all Lua scripts" or restart X‑Plane.

## Development notes
- The script uses per‑frame enforcement with a one‑time clamp log to avoid spam.
- Logs include throttle snapshots and timestamps to help diagnose behavior.
- The flight clock is accumulated by the script itself at 1 Hz from `sim/time/total_running_time_sec` deltas, gated on `sim/time/paused` and `sim/flightmodel/failures/onground_any`. Rolling our own counter means the script does not depend on whether the sim's running-time dataref advances while paused, and deltas above 5 s are discarded so a flight reload or teleport cannot skip the window.
- `airborne` latches on first liftoff and stays set, so touch‑and‑goes keep accumulating time across circuits rather than resetting each pattern.
- A takeoff card is triggered from `process_failure()`, every frame, by `height_trigger_due()` in `main.lua`: height above the last on-ground `y_agl`, firing on an upward crossing of the drawn height (`deck.climbed_through`) by a plausible step. The deck module owns everything pure about them (windows, picks, when they are allowed, skipping them in the air) so the self-test can reach it.
- `lua tools/headless/run.lua` runs the self-test and the fake-sim scenarios with no X-Plane, under any Lua from 5.1 to 5.5 or LuaJIT. It proves the script's logic, not FlyWithLua's behaviour or the flight model, and a 5.5 interpreter accepts syntax FlyWithLua's 5.1/LuaJIT would reject, so `CLAUDE.md`'s Lua rules still apply. Its first run found a real bug in the deck arranger (a back-to-back repeat in about 7% of timing decks and 19% of severity decks) that no amount of flying would have shown.
- A real engine failure is set and released in `reo_scenarios.lua` (`fire` / `clear` / `release_dead`) with FlyWithLua's `set()`, not with a bound dataref, so nothing new is bound at load. Every path that ends or replaces a failure calls `release_dead()` (clear, disable, `setup_random_failure`, the new-flight branch), and `state.dead_engine` is saved in the state file so a reloaded script can release what its predecessor left.
