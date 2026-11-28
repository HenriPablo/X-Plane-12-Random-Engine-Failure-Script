# Quick Start

The short version. For how the deck works and why, see [README.md](README.md).

---

## 1. Install it

From the project root:

```cmd
:: Windows
.\deploy.bat
```

Keep the leading `.\`: PowerShell (the default terminal in IntelliJ on Windows) will not run a script from the current folder by its bare name, while `.\deploy.bat` works in `cmd` as well.

```bash
# Linux / macOS
./deploy.sh
```

That copies `src/main.lua` to `<X-Plane>/Resources/plugins/FlyWithLua/Scripts/random_engine_out.lua`,
copies `src/modules/reo_*.lua` into `FlyWithLua/Modules/`, and backs up any
previous copies. Both halves are required — the script logs
`FATAL — could not load module` and stays inert without the modules. If X-Plane
isn't at `C:\X-Plane 12` (Windows) or `~/X-Plane 12` (Linux/macOS):

```cmd
.\deploy.bat -XPlanePath "D:\Games\X-Plane 12"
```

**Re-run this after every edit to `src/main.lua`.** Editing the file in this repo
changes nothing in the sim until you deploy.

---

## 2. Launch a session

```cmd
:: Windows — from the project root
tools\practice-launch.bat
```

```bash
# Linux / macOS
./tools/practice-launch.sh
```

With no arguments the launcher arms the session, so a desktop shortcut to
`practice-launch.bat` works as-is. To give a shortcut different settings, add
the arguments after the path in its **Target** field, e.g.
`"C:\...\tools\practice-launch.bat" armed 10`.

> ⚠️ **The setting is sticky.** The launcher writes it to the config file, where
> it stays until something rewrites it — so starting X-Plane directly (not via
> the launcher) reuses whatever the last launch wrote. After an armed launch,
> that means **armed**. Use `practice-launch.bat off`, or **Disable (Normal
> Flight)** in the in-sim window, for a flight you want left alone.

### Launcher arguments

`practice-launch.bat [mode] [quiet-minutes] [session-minutes]`

| Command | Effect |
| --- | --- |
| `practice-launch.bat` | Same as `armed` |
| `practice-launch.bat armed` | Armed, 25-minute session, failure possible from liftoff |
| `practice-launch.bat armed 10` | Armed, but guaranteed quiet for the first 10 min of flight |
| `practice-launch.bat armed 0 50` | Armed, 50-minute session (timing spreads over twice the distance) |
| `practice-launch.bat off` | Normal flight — failures **disabled** |
| `practice-launch.bat armed 0 25 takeoff` | Armed, working on one part of the flight. The 4th word is `any` (default), `takeoff`, `cruise` or `arrival` |
| `practice-launch.bat bench` | TEST: a failure within about a minute, even on the ground, with the card shown |
| `practice-launch.bat check` | TEST: takeoff failures with the card shown |

Any other mode is rejected with an error rather than guessed at.

Set these first if you need them:

```cmd
set XPLANE_PATH=D:\Games\X-Plane 12
set CLEAN_FLIGHT_CHANCE=0.2      :: fewer no-failure flights (default 0.35)
set DEBUG_REVEAL=true            :: show the drawn card + countdown (spoilers)
set TAKEOFF_CARDS=false          :: no low-level takeoff failures (default: on)
set PRACTICE_ENGINE=2            :: always fail engine 2 (default: random)
set PRACTICE_SEVERITY=total      :: always this severity: light | heavy | total
set TOTAL_FAILURE_MODE=idle      :: a total failure is only the throttle at idle (armed default: dead, a REAL engine failure)
```

---

## 3. Fly

1. Load an aircraft with at least one engine. The script arms itself
   automatically once it detects them.
2. Take off. **The clock starts at liftoff**, not at load — taxi, startup and
   run-up cost you nothing. It also pauses when the sim pauses.
3. At some point in the session, one engine loses power. Which engine, when, and
   how badly are all drawn from the deck. Sometimes nothing happens at all —
   that's by design (see `clean_flight_chance`).
4. Recover: identify, verify, feather/secure as appropriate. The power loss is
   enforced every frame, so you cannot throttle your way out of it.

**Takeoff failures.** Two cards in every 12-card deck are different: they fire
when you **climb through a height after takeoff** (somewhere in 20–150 ft or
150–500 ft above the runway, drawn per card) instead of at a time. So roughly one
flight in six can lose an engine right after rotation, which no timing card can
do. Sitting on the ramp or rolling for as long as you like never triggers one, a
touch-and-go leaves it armed for the next takeoff, and one is only ever dealt
while you are on the ground. They need `start_delay_minutes = 0` (the launcher
default); asking for quiet minutes turns them off, as does `takeoff_cards = false`.

Verify what the script did in `<X-Plane>\Log.txt` — search for
`Random Engine Failure:`. It logs the card drawn, its target time, liftoff, the
trigger, and the deck remainder. **It is a full spoiler**, so read it after the
flight, not before.

---

## 4. Options

All of these live in `<X-Plane>\Resources\plugins\FlyWithLua\Scripts\random_engine_out.cfg`.
The launcher rewrites the first three; edit the file by hand for the rest.
Start from [`src/random_engine_out.cfg.example`](src/random_engine_out.cfg.example),
which documents every key inline.

| Key | What it does | Default |
| --- | --- | --- |
| `enabled` | `false` = normal flight, nothing will happen | `true` |
| `session_minutes` | Session length in **flying** minutes; failure timing scales to it | `25` |
| `start_delay_minutes` | Guaranteed quiet minutes after liftoff | `0` |
| `failure_deadline_minutes` | Fire by this minute of flight at the latest (`0` = no backstop) | `0` |
| `clean_flight_chance` | Share of flights with no failure at all (0.0–0.8) | `0.35` |
| `min_reduction` / `max_reduction` | How much power a failure can take (`1.0` = driven to idle) | `0.3` / `1.0` |
| `require_airborne` | `false` starts the clock on the ground — for testing only | `true` |
| `debug_reveal` | Show the card and countdown in-sim. Ruins the surprise | `false` |
| `takeoff_cards` | Deal the low-level takeoff failures (needs `start_delay_minutes = 0`) | `true` |
| `takeoff_min_ft` / `takeoff_split_ft` / `takeoff_max_ft` | Height band in feet above ground: `takeoff_low` is min–split, `takeoff_climb` is split–max | `20` / `150` / `500` |
| `practice_focus` | Starting focus: `any` (the deck), `takeoff`, `cruise` or `arrival` | `any` |
| `practice_engine` / `practice_severity` | Always fail this engine (1-based) / always this severity (`light`, `heavy`, `total`) | random / `any` |
| `total_failure_mode` | `idle` = a total failure holds the throttle at idle; `dead` = the engine really stops; the launcher's `armed` mode writes `dead` | `idle` |

Anything missing from the file falls back to the default. Changes take effect on
FlyWithLua → **Reload all Lua scripts**, or on the next X-Plane start.

### Practise one thing

Click **Practice focus...** in the settings window to choose what the next failure
is about: **Takeoff & climb-out**, **Cruise** or **Descent & pattern**, plus, in a
twin, **which engine** and **how bad** (light, heavy or total). It takes effect at
once: a card that has not fired is replaced, so what you picked is what you get
next. **Surprise me** is the saved deck, exactly as before, and it is what you get
unless you choose something.

Practice cards are dealt at random from what you chose. They leave your saved deck
alone and are not held over, so the deck is where you left it when you go back to
Surprise me. Nothing in the panel is saved: to start in a focus every time, add
the focus as a 4th word on the launcher (`practice-launch.bat armed 0 25 takeoff`).
Cruise and Descent & pattern are by time in the session, not a detected phase of
flight; only the takeoff cards follow the aircraft.

### A real engine failure

A "total" failure normally holds the throttle at idle, which glides better than a
dead engine and leaves the alternator and vacuum pump running. For the real thing
choose **Dead engine** under **A total failure is:** in the Practice focus section
(or put `total_failure_mode = dead` in the config). X-Plane then stops the engine
itself: the prop windmills, feathering matters, and the alternator and vacuum pump on
that side stop with it. It applies to failures that take all the power (a total
card); light and heavy ones stay as they are.
The practice launcher's `armed` mode (the desktop shortcut) turns this on for you;
`set TOTAL_FAILURE_MODE=idle` before it gives you the throttle-at-idle kind.

The engine stays dead until you click **Clear Failure / Reset**, **Draw New Scenario
Card** or **Disable**, or a new flight starts, and releasing it does **not** restart
it: relighting it is up to you. Off by default; the choice is not saved between
sessions.

### Want failures more often?

Lower `clean_flight_chance` — `0.0` means every flight gets one:

```
clean_flight_chance = 0.0
```

Then delete `random_engine_out.state` so the deck rebuilds with the new mix. (After
updating from a build without takeoff cards you do not need to: the old deck is
reshuffled once, automatically, so they join the rotation straight away.)

Also make sure `session_minutes` matches your **airborne** time, not your
wall-clock block. A 25-minute practice block in a C172 is maybe 15–18 minutes
wheels-up once you've started, taxied and run up — and a late-session card
scheduled for minute 22 of a 25-minute session has nowhere to fire.

Two things now protect you from that. A card that doesn't fire is **held over**
and re-armed on your next flight rather than spent, so it can't go missing. And
`failure_deadline_minutes` pulls late cards back to a time you'll actually reach:

```
failure_deadline_minutes = 18
```

Of the two, **the deadline is the one that reduces quiet flights.** Carry-over
only stops cards being lost — the flight it expired on was still a quiet one. So
if failures feel too rare, count the `outcome = expired` rows in
`history.csv`: each one is a flight that went quiet because its card was
scheduled past your landing. More than a couple means lower the deadline.

---

## 5. Your training record

Every scenario the script deals gets one row in:

```
<X-Plane>\Resources\plugins\FlyWithLua\Scripts\random_engine_out.history.csv
```

Open it in Excel. One row per card, with the aircraft, what was dealt, and how
it resolved:

| `outcome` | Meaning |
| --- | --- |
| `fired` | The failure happened — `fired_at_min` is how far into the flight, and the grading columns hold how you flew it |
| `ap_flown` | Same, but the autopilot flew more than half of the next two minutes, so it measures the autopilot and is marked `unscored` |
| `clean` | A clean card; nothing was going to happen that flight |
| `expired` | The flight ended with the card still armed. `notes` shows what it was scheduled for versus how far you actually got |

A run of `expired` rows is the file telling you `session_minutes` or
`failure_deadline_minutes` doesn't match how long you really stay airborne.

### How you flew it — the debrief

For two minutes after each failure the script records your heading, airspeed,
height and control inputs, then fills in the grading columns (`hdg_dev`,
`reaction_s`, `correct_engine`, `ias_min`, `max_bank`, `alt_loss_ft`, …). The
row for a failure is written when that window closes, not at the moment of failure.

To see it, click **Show Debrief** in the settings window once the failure has
been recorded. It graphs your heading deviation against the heading you were on
when the failure hit (with the ±10° band), your airspeed against Vyse and Vmca,
and your height, with a marker for each thing you did. It is never opened for you
— you may be busy landing. The raw data of the latest failure is in
`random_engine_out.lasttrace.csv`, for Excel.

The ±10° and ±5 kt bands are placeholders; set the standard you are held to with
`grade_hdg_band_deg` and `grade_ias_band_kt` in the config. `recorder = false`
switches the whole thing off.

Unlike `Log.txt`, the history file is safe to read before a flight: it's a record
of what already happened, not a spoiler for what's coming. Deleting
`random_engine_out.state` to reshuffle the deck does **not** touch it.

## 6. Reset the deck

The script remembers what it dealt you, in:

```
<X-Plane>\Resources\plugins\FlyWithLua\Scripts\random_engine_out.state
```

Delete that file to reshuffle from scratch. Worth doing after changing
`clean_flight_chance` or when starting a fresh training block.

---

## 7. Nothing is happening — checklist

Run through these in order:

```cmd
:: 1. Is it actually enabled? Look for "enabled = false".
type "C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\random_engine_out.cfg"

:: 2. Is the deployed script current? Compare against src\main.lua.
dir "C:\X-Plane 12\Resources\plugins\FlyWithLua\Scripts\random_engine_out.lua"

:: 3. What did it decide? (spoilers)
findstr /C:"Random Engine Failure" "C:\X-Plane 12\Log.txt"
```

In the log you want to see a line reading `Card drawn: EARLY/HEAVY | ...`. If you
instead see:

- `disabled by config (enabled=false)` → the last launch was `off`, or the
  config was edited by hand (step 2 above).
- `config loaded ... wait=0.5-2.0min` → the deployed script is an **old version**.
  Re-run `deploy.bat`.
- `no config file at ...` → the launcher never wrote one; check `XPLANE_PATH`.
- `Card drawn: CLEAN` → working as intended, this flight gets nothing. Lower
  `clean_flight_chance` if that's happening too often.
- `Card drawn: TAKEOFF_LOW/...` or `TAKEOFF_CLIMB/...` → armed, and waiting for
  you to climb through the height in that line. Nothing happens on the ground, or
  if you stay below it. If it never fires on a climb, watch **Height now** with
  `debug_reveal = true` (it should track your radar altimeter).
- `takeoff cards disabled` or `Takeoff failures: off` in the panel → either
  `takeoff_cards = false`, quiet minutes are set (`start_delay_minutes > 0`), or
  the height dataref could not be bound. Timing cards are unaffected.
- `FATAL — could not load module` → the `Modules/reo_*.lua` files are missing.
  Re-run `deploy.bat`, which copies them.
- nothing at all → FlyWithLua isn't loading the script. Check it appears in
  X-Plane's Plugins menu and that the file isn't in `Scripts (Quarantine)`.

## The in-sim window

A window titled **Random Engine Failure Settings** opens on load and shows
whether the script is armed — check it if you're unsure. If you close it, reopen
it from the FlyWithLua **Macros** menu. It gives you:

- **Disable (Normal Flight)** / **Enable (Arm Failure)** — fly a quiet session
  without touching the config.
- **Draw New Scenario Card** — reroll now. Any held-over card goes back into the
  deck rather than being binned.
- **Clear Failure / Reset** — release the throttle override after a failure and
  arm the next one.

Status is deliberately vague ("Flying for 12.4 min. Anything could happen.")
unless you set `debug_reveal = true`.
