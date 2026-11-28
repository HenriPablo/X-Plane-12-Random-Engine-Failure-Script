# Operational check

The first time the new version meets X-Plane. You are in the sim, with Claude open
beside you. This is a plain-language walk-through; [TESTING.md](TESTING.md) is the
long reference card behind it and you do not need to read it.

**Where it stands (2026-11-27).** Parts 1 to 5 are done and passed; Part 5, a short VFR flight in VR, was
flown that evening. The autopilot variant (5b) is parked, and so is the on-screen layout work.

**How to use this file.** Every step says who does what:

- **You** - something in the sim: start it, click, fly, look.
- **Claude** - the file and log work: install, change settings, read `Log.txt`, the
  history file and the trace. You never have to open those yourself.
- **Look for** - what you should see. If it is different, say what you saw in your
  own words. "That looks odd" is a perfectly good report.

You can stop after any part. Parts 1 and 2 take about 30 minutes and tell us most of
what we need. Nothing here can hurt your install: the installer keeps a dated backup
of every file it replaces, and the saved deck is compatible both ways, so Claude can
put your old version back in a minute if you ask ("roll back").

**Shortcut for the long weekend.** Parts 1, 2 and 2b can share one X-Plane start: Claude
launches it with the 2b settings, and the self-test result comes from that same log. (The
window then reads `Practice: Surprise me, total, dead engine` and `Takeoff failures: off`,
because of the test settings.) The vacuum question in Part 2 is already answered: both the
alternator and the vacuum light lit when you cut a mixture. Only the suction needle is
still open. Part 2c, the engine fire probe, fits in the same session.

Before you start, close X-Plane.

---

## Part 0 - Install (Claude, 2 minutes)

**Claude** runs the installer with the self-test included:

```
.\deploy.bat -SelfTest
```

It replaces 6 script files (the main script and 5 modules) and adds 3 new ones: the
recorder, the debrief window and the self-test. It writes a `.bak` copy beside every
file it replaces. If you ever run it yourself: open the Terminal in IntelliJ (Alt+F12)
and keep the leading `.\` - IntelliJ's terminal is PowerShell, which will not run
`deploy.bat` without it.

## Part 1 - Does it load? (about 10 minutes)

1. **You:** start X-Plane the way you always do (desktop shortcut). Load the stock
   **Baron** on the runway or ramp. Wait until the scenery has loaded.
2. **You:** find the window called **Random Engine Failure Settings**.
   **Look for:** a line `Practice: Surprise me` with a **Practice focus...** button
   under the status, and a line `Takeoff failures: on` under the config lines.
3. **You:** tell Claude "loaded".
4. **Claude** reads `Log.txt` and reports back.

What Claude is checking, and what it means:

| Claude finds | Means | Then |
| --- | --- | --- |
| `62 passed, 0 failed` (or more, if later work added checks) | The logic passes inside the real sim | Carry on |
| any `[FAIL]` line | A logic check broke in the sim only | Stop; Claude fixes it |
| `optional module ... not loaded` | The recorder or debrief file did not load | Claude fixes it; the failure logic still works without them |
| `could not bind sim/flightmodel/position/y_agl` | Takeoff cards switched themselves off | Claude fixes it |
| `could not bind` for several `sim/...` lines | Binding datarefs the "safe" way does not work in this FlyWithLua | Claude fixes it; takeoff cards and the recorder are off until then |
| `FATAL` | A core file did not install | Claude re-installs |
| `saved deck predates takeoff cards - reshuffling it once` | Normal, once, after this upgrade | Nothing |

If there is no settings window at all, tell Claude straight away; the log will say why.

## Part 2 - The recorder and the debrief, on the ramp (about 20 minutes)

This is the part that has never run in the sim. It uses test settings, so a failure
arrives within about a minute even though you are not flying.

1. **Claude** picks the test settings, called `bench`: the failure fires within a
   minute of loading (even on the ground), the card is shown in the window, the
   recording window is 20 seconds, and takeoff cards are off so nothing waits for a
   climb.
2. **Claude** starts X-Plane with them (`tools\practice-launch.bat bench`; for the
   test parts Claude does the starting, because your desktop shortcut resets the
   settings every time it runs, and you can run that command yourself too).
   **You:** load the Baron on the runway with **both engines running and the parking
   brake on**.
3. **You:** wiggle the yoke and the rudder a little while you wait. The window shows
   which engine will fail and a countdown (only because of the test settings).
4. **You:** when it says `STATUS: FAILURE ACTIVE!`, move the rudder, then **cut the
   mixture of the engine that failed**, and feather its prop if you can. Then hold
   still.
5. **Look for:** a line `Recording your response... n / 20 s` counting up, and the
   failed engine really losing power.
6. **You:** when it finishes, click **Show Debrief**. A second window opens with some
   numbers and three graphs (heading, airspeed, height). Click **Close Debrief**,
   then open it again.
7. **You:** tell Claude "done". **Claude** reads the log, the history file and the raw
   trace, and tells you what they say.

**While you are there, one question for the next feature** (no extra setup). You
remember the alternator annunciator coming on when an engine is secured, which is one
answer already. What is still open is the vacuum. The Baron's own script gives the
failed side its own vacuum warning while the suction needle follows the *better*
pump (the two sides are cross-tied), so a suction gauge that does **not** drop is
expected, not a fault. Watch the failed engine's side before and after you cut its
mixture: the alternator loadmeter or ammeter, the alternator annunciator, the failed
side's vacuum warning, and the suction gauge. Tell Claude which of them changed by
themselves. (Part 2b, next, repeats this with a real engine failure, where the engine
stops on its own, which makes the answer clearer.)

**Look for in Part 2, overall:** no sim freeze, the window shows the recording
counting up, the debrief opens and closes cleanly, the three graphs are drawn inside
their boxes. On the ramp the heading and height lines are flat. That is correct: the
test is that it draws, not that it is interesting.

## Part 2b - The dead engine (about 15 minutes, optional but worth it)

New: a total failure can be a **real engine failure** instead of "throttle held at
idle". In the script itself it is off unless asked for, so nothing above changes (the
practice launcher has asked for it in `armed` mode since 2026-11-27). This part answers the
vacuum question properly, and shows what a real engine loss does in the Baron.

1. **Claude** starts X-Plane with `bench` plus two extra settings: every failure is a
   total one, and a total failure is a real engine failure (`set PRACTICE_SEVERITY=total`
   and `set TOTAL_FAILURE_MODE=dead`, then `tools\practice-launch.bat bench`).
2. **You:** load the Baron on the runway with both engines running and the parking
   brake on.
3. **You:** wait for the failure. **Look for:** the engine stops **by itself** - you
   do not touch the mixture. Then the things you wondered about, on that side: the
   alternator annunciator and loadmeter, the vacuum warning, and the suction needle
   (it may stay up, because the two sides are cross-tied).
4. **You:** try to restart the dead engine. **Look for:** it will not start while the
   failure is held.
5. **You:** click **Clear Failure / Reset**, then start the engine yourself. **Look
   for:** it starts normally now. It did not restart on its own, and it is not meant to.
   Start it the normal way (boost pump, fuel selector, magnetos both, mixture, prop,
   throttle a little open): the script touches none of those. **Clear also deals a new
   card at once, and with the test settings that card fires within a minute**, which can
   kill the engine again while you are still starting it. Click **Disable (Normal
   Flight)** instead if you want time for the restart; it releases the failure the same
   way. Cranking the engine while the failure is held (step 4) can flood it, as in life,
   and then it will not catch even after Clear: mixture cut-off, throttle full open,
   crank until it catches, then mixture rich and the throttle back. (Found 2026-11-27.)
6. **Claude** reads the log for `REAL engine failure on engine N ... reads back 6` and
   `engine N failure released`.

If the engine keeps running after the failure, or **Clear** does not free it, stop and
tell Claude; the log says exactly what was written. In flight (a normal takeoff with the
same settings, later) the thing to notice is the prop: whether it windmills, and
whether feathering it changes the climb the way it would in life.

## Part 2c - Engine fire probe (about 5 minutes, optional, the script is not involved)

For a feature that is not built yet: an engine fire among the failures. Before building
it we need to know what X-Plane's own engine fire does in the Baron, and that is
something only the sim can say. This uses X-Plane's own Failures screen, not the script.

1. **Claude** first switches the script off in the config (`enabled = false`, the same as
   `tools\practice-launch.bat off`). Clicking **Disable (Normal Flight)** in the window is
   NOT enough here: the Failures screen only works from Flight Configuration, which starts
   a new flight, and a new flight reloads the script with its saved settings. (Found
   2026-11-27: the test settings killed the left engine 21 s into the first probe.)
2. **You:** open X-Plane's **Failures** screen (Flight Configuration, then **Customize
   the Baron**, then the **Failures** button at the bottom left, next to Weight, Balance
   & Fuel), give one engine a **fire**, and start the flight on the runway with both
   engines running and the parking brake on. There is no resume: it is a new flight. If
   the menu is awkward in VR, set it on the flat screen first and then put the headset on.
3. **Look for:** how it looks from the cockpit (this is the VR question); whether the
   engine loses power; whether cutting its mixture, and then its fuel selector, puts the
   fire out, and how fast; and, if you leave it alone for a minute, whether it burns out,
   gets worse, or damages the airplane.
4. **You:** if you can switch the fire off again (the Failures screen; it may need another
   new flight), do. **Look for:** whether the
   flames stop, and whether the engine comes back by itself or needs restarting. If the
   airplane looks damaged, reload the flight.
5. **You:** tell Claude what you saw. Plain words are right: "flames and smoke, power
   stayed, mixture cut put it out in about ten seconds".

## Part 3 - The practice panel (about 10 minutes)

New: you can choose what the next failure is about, instead of leaving it to the deck.

**Claude** starts X-Plane in the `check` test mode (takeoff failures, nothing quiet,
and the card shown in the window). **You** load the Baron on the runway.

1. **You:** in the settings window click **Practice focus...**. **Look for:** a list of
   choices - Surprise me, Takeoff & climb-out, Cruise, Descent & pattern; Either engine,
   Engine 1, Engine 2; Any severity, Light, Heavy, Total - with a filled circle on the
   current one (Takeoff & climb-out, because of the test mode). The first version looked
   cramped, so the groups now have space between them; say whether it is enough, or still
   too tight.
2. **You:** click **Cruise**. **Look for:** the card line reads `Card: mid / ...` at
   once. Click **Descent & pattern**: `late`.
3. **You:** click **Engine 2**, then **Draw New Scenario Card** a few times. **Look
   for:** `Target engine: 2` every time. Click **Total**: every card is total.
4. **You:** click **Surprise me**, **Either engine** and **Any severity** to go back.
5. **You:** tell Claude what you saw, especially anything that did not respond, sat in
   the wrong place, or did not fit in the window (it can be resized).

## Part 4 - A takeoff failure (about 45 minutes)

A takeoff card waits for you to **climb through a height** (somewhere between 20 and
500 ft above the runway) instead of waiting for the clock. `check` mode already deals
only takeoff-focus cards and shows the card and its height, which is a spoiler and is
there for this check only. If the card line says `early`, click **Draw New Scenario
Card** until it says `takeoff_low` or `takeoff_climb` (`early` is a timed card).

### 4a - Cessna 172

1. **You:** load the C172 on a runway, engine running, brakes on.
2. **Look for** in the window: `Card: takeoff_low / ...` (or `takeoff_climb`),
   `Fires climbing through NNN ft AGL`, `Height now: 0 ft AGL`.
3. **You:** sit there and roll as long as you like. **Look for:** nothing happens on
   the ground, however long you take.
4. **You:** take off normally. **Look for:** `Height now` rises as you climb, and
   roughly matches your altimeter minus the field elevation. When you pass NNN ft the
   engine loses power (how much depends on the severity drawn).
5. **You:** fly it as you would for real, and land (straight ahead or back, your
   call). Landing ends the recording.
6. **You:** click **Show Debrief**. **Look for:** the height graph starts near NNN ft
   and goes down; the numbers are small because the trace is short.
7. **You:** tell Claude what happened and roughly how high you felt it. **Claude**
   compares that with the log line `FAILURE TRIGGERED ... at NNN ft AGL` and the
   history row.

**Optional, if you have time:** with a takeoff card armed, do a touch-and-go that
stays below the card's height. **Look for:** nothing fires at touchdown or on the
roll, and it fires on the next climb.

### 4b - Baron

Same as 4a in the Baron. **Also look for:** which engine failed (the window says),
whether your securing actions made a real difference to the climb, and what speed you
held against Vmca (84 kt). The debrief marks Vmca on the airspeed graph.

## Part 5 - A short VFR flight, in VR (about 30 minutes)

The last part, and the closest to real use: a real flight, a real engine failure, and
the debrief afterwards. You fly it in VR and take the headset off at the end to read
the debrief, so there is nothing to report while you are flying.

It replaces the earlier "hold 360 at cruise" version. The debrief measures your
heading against the heading you had **at the moment the engine failed**, so any
heading works; the only thing that spoils the heading check is being in the middle of
a turn at that moment.

**The route.** Pick a hop of about 19 nm between two airports you know: that is about
8-10 minutes in the air in the Baron. Route it however you would for real. (For an
eastbound flight, 3,500 ft is the VFR cruising altitude.)

**What Claude sets up.** The settings are rewritten for this flight only:

- exactly one failure on this flight (no clean flight), on a random engine;
- it is a real engine failure (the dead engine of Part 2b), not idle power;
- it arrives between **2:00 and 5:12 after liftoff**. The hop is short, so that is
  the climb and the start of the cruise, and in nearly every case the two-minute
  recording is over before you reach the field. The usual 25-minute session would
  have put the failure after you landed;
- the settings window does not show the card or a countdown, and takeoff failures
  are off.

1. **You:** close X-Plane if it is open, then tell Claude "go". **Claude** starts it
   with the Part 5 settings and tells you when it is up.
2. **You:** set up the flight as you would for real: Baron at your departure airport, good VFR weather (day or
   night makes no difference to the script), both engines running. Put the headset on when you like.
3. **You:** fly the VFR flight to your destination. Try to be flying **straight and hand-flown**
   from about 2 minutes after liftoff until about 5 and a half; that is when it
   happens. (A turn at that moment is not a fault, see below.)
4. **You:** when an engine goes, fly it as you would for real: identify, verify,
   secure, hold the heading. Keep flying for two minutes before you do anything
   unusual, so the whole recording is taken. Turning toward the field or descending to
   pattern altitude inside those two minutes is measured too, as heading change and
   height lost, so leave it until they are up. Then land where you would for real:
   your destination, or back at the departure airport if that is the decision you would make.
5. **You:** when you have stopped, take the headset off and click **Show Debrief** in
   the settings window.
6. **Look for:**
   - the heading graph starts flat at 0, leaves 0 when the engine fails, and your
     correction is visible;
   - the debrief names the engine that failed, and marks your mixture cut `[ok]` or
     `[WRONG ENGINE]`;
   - the airspeed graph shows what you really held against Vyse (100 kt) and Vmca
     (84 kt);
   - the numbers match what you remember: how long you took to react, how much
     height you lost, the slowest you got;
   - in VR, any stutter or hitch when the engine failed, or about two minutes later
     (that is when the record is written).
7. **You:** tell Claude "done" and what you saw, including how you feathered (what you
   moved), if you did. **Claude** reads the log, the history row and the trace, and
   compares them with what you say.

For the record, the exact start-up (Windows command prompt, from the project folder):

```
set CLEAN_FLIGHT_CHANCE=0
set TAKEOFF_CARDS=false
set PRACTICE_SEVERITY=total
set TOTAL_FAILURE_MODE=dead
tools\practice-launch.bat armed 0 8 cruise
```

The `8` is the session length in minutes, on purpose: the failure time is a share of
it (25 to 65 percent, so 2:00 to 5:12 here).

Two things that are not a fault:

- **Landing inside the recording.** If you land less than two minutes after a late
  failure, the debrief also scores the first 3 seconds of the landing roll, so it can
  show a "lowest speed" of 40 kt. That is a known gap and it is on the list.
- **Turning at the moment of failure.** The debrief then says the heading was not
  scored. That is correct, but there is no heading graph to judge; say so and the
  flight can be repeated.

### Part 5b - The same, with the autopilot on (parked)

Parked for now. You do not fly with the autopilot, and the test needs the Baron's
autopilot set up, which can wait until the on-screen layout work comes back to the top
of the list. What is and is not proven: the recorder's autopilot-share arithmetic is
checked (in the self-test); the row being marked `ap_flown` and left ungraded has no
test yet; and nobody has seen the Baron's autopilot switch on the signal the recorder
reads (`sim/cockpit2/autopilot/servos_on`).

## Putting things back

Nothing to do. The next time you start X-Plane from your desktop shortcut the normal
settings come back by themselves (the launcher rewrites them, and the practice
choices are not saved). **Claude** removes the self-test file when you are done, and
can roll everything back on request.

## What to tell Claude, in short

- After Part 1: "loaded", plus anything odd in the window.
- After Part 2: "done", which engine you cut, and which of loadmeter / alternator
  annunciator / vacuum warning / suction gauge changed by themselves.
- After Part 2b: whether the engine stopped by itself, what the alternator annunciator,
  vacuum warning and suction needle did, and whether it started again after Clear.
- After Part 2c: how the fire looked, whether power dropped, what put it out and how
  fast, and whether it burned out or got worse on its own.
- After Part 3: what responded and what did not.
- After Part 4: what happened, roughly how high, and anything that felt wrong, such
  as an engine that did not lose power, power that came back, or a failure on the
  ground.
- After Part 5: "done", roughly when the engine went and how it felt, whether anything
  stuttered in VR, whether the debrief matched what you remember flying, how you
  feathered, and where you landed.
- Anything you think is wrong, however small. You do not need to send log files;
  Claude reads them.

## Notes for yourself

| Part | Done | What I saw |
| --- | --- | --- |
| 1 Loads | | |
| 2 Recorder and debrief | | |
| 2b Dead engine | | |
| 2c Engine fire probe | | |
| 3 Practice panel | | |
| 4a C172 takeoff failure | | |
| 4b Baron takeoff failure | | |
| 5 Short VFR flight (VR) | | |
| 5b Autopilot flown (parked) | | |
