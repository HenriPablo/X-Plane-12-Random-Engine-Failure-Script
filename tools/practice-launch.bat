@echo off
setlocal
REM ===========================================================================
REM Practice launcher for the Random Engine Failure script.
REM
REM X-Plane does not forward command-line arguments to FlyWithLua, so instead
REM of "passing a flag to X-Plane" we write the script's config file first, then
REM start X-Plane. This gives the same effect: a one-command way to control the
REM failure behaviour per session.
REM
REM NOTE: this rewrites random_engine_out.cfg from scratch, so any key it does
REM not emit falls back to the script default. Keys it does not manage (notably
REM min_reduction / max_reduction) can be set via the environment overrides
REM below. The scenario deck itself lives in random_engine_out.state and is NOT
REM touched here - delete that file to reset the rotation.
REM
REM Usage:
REM   practice-launch.bat                 Failures enabled with defaults (same as "armed")
REM   practice-launch.bat armed           Failures enabled with defaults
REM   practice-launch.bat armed 10        Enabled, 10 min of quiet flying first
REM   practice-launch.bat armed 0 50      Enabled, 50-minute session (2 pomodoros)
REM   practice-launch.bat armed 0 25 takeoff
REM                                       Enabled, working on one part of the flight. The 4th
REM                                       argument is any (the default) | takeoff | cruise | arrival
REM   practice-launch.bat off             Normal flight (failures DISABLED)
REM   practice-launch.bat bench           TEST settings: a failure within about a minute, even on
REM                                       the ground, with the card shown (OPERATIONAL-CHECK.md)
REM   practice-launch.bat check           TEST settings: takeoff failures with the card shown
REM
REM Armed is the default because the launcher only exists for practice - it
REM also means a desktop shortcut to this file (which passes no arguments)
REM arms the session. Put arguments after the path in the shortcut's Target
REM field to change that, e.g.  "...\practice-launch.bat" armed 10
REM
REM Optional environment overrides:
REM   set XPLANE_PATH=D:\Games\X-Plane 12
REM   set CLEAN_FLIGHT_CHANCE=0.5         Share of flights with no failure
REM   set FAILURE_DEADLINE=18             Fire by this minute of flight at the latest
REM   set DEBUG_REVEAL=true               Show the drawn card / countdown in the GUI
REM   set PRACTICE_ENGINE=2               Always fail this engine (1-based; default: random)
REM   set PRACTICE_SEVERITY=total         Always this severity: light | heavy | total
REM   set TOTAL_FAILURE_MODE=idle         A total failure is only the throttle held at idle. Armed mode
REM                                       (the desktop shortcut) defaults to dead, a REAL engine failure
REM   set TAKEOFF_CARDS=false             No low-level takeoff failures (default: on)
REM   set TAKEOFF_MIN_FT=20               Takeoff failure window, feet above ground:
REM   set TAKEOFF_SPLIT_FT=150              takeoff_low = min..split,
REM   set TAKEOFF_MAX_FT=500                takeoff_climb = split..max
REM ===========================================================================

if "%XPLANE_PATH%"=="" set "XPLANE_PATH=C:\X-Plane 12"
set "SCRIPTS_DIR=%XPLANE_PATH%\Resources\plugins\FlyWithLua\Scripts"
set "CFG=%SCRIPTS_DIR%\random_engine_out.cfg"
set "XPLANE_EXE=%XPLANE_PATH%\X-Plane.exe"

set "MODE=%~1"
set "DELAY=%~2"
set "SESSION=%~3"
set "FOCUS=%~4"
if "%MODE%"=="" set "MODE=armed"
if "%DELAY%"=="" set "DELAY=0"
if "%SESSION%"=="" set "SESSION=25"

if /I "%MODE%"=="armed" (
    set "ENABLED=true"
    REM A practice session means a real engine loss: dead unless the caller asked for idle.
    if not defined TOTAL_FAILURE_MODE set "TOTAL_FAILURE_MODE=dead"
    echo [practice] Arming random engine failure ^(session: %SESSION% min, quiet for the first %DELAY% min of flight^).
) else if /I "%MODE%"=="off" (
    set "ENABLED=false"
    echo [practice] Normal flight - random engine failure DISABLED.
) else if /I "%MODE%"=="bench" (
    REM Test settings for OPERATIONAL-CHECK.md: a failure within about a minute, even
    REM sitting on the ground. The extra settings are written below.
    set "ENABLED=true"
    set "DELAY=0"
    set "SESSION=1"
    echo [practice] BENCH test settings: a failure within about a minute, even on the ground.
) else if /I "%MODE%"=="check" (
    REM Test settings for the takeoff-failure flights: takeoff failures, nothing quiet,
    REM and the card and its height shown in the window.
    set "ENABLED=true"
    set "DELAY=0"
    set "SESSION=25"
    set "FOCUS=takeoff"
    echo [practice] CHECK test settings: takeoff failures, card shown in the window.
) else (
    REM Reject rather than guess: a typo must not silently pick a mode.
    echo [practice] ERROR: unknown mode "%MODE%" - use "armed", "off", "bench" or "check".
    goto :fail
)

REM Same rule for the focus: "any" (the default), takeoff, cruise or arrival.
if defined FOCUS (
    if /I not "%FOCUS%"=="any" if /I not "%FOCUS%"=="takeoff" if /I not "%FOCUS%"=="cruise" if /I not "%FOCUS%"=="arrival" (
        echo [practice] ERROR: unknown focus "%FOCUS%" - use "any", "takeoff", "cruise" or "arrival".
        goto :fail
    )
)

if not exist "%SCRIPTS_DIR%" (
    echo [practice] ERROR: FlyWithLua Scripts folder not found:
    echo             %SCRIPTS_DIR%
    echo             Set XPLANE_PATH or install FlyWithLua first.
    goto :fail
)

REM Write the config the Lua script reads on load.
(
    echo # Auto-generated by practice-launch.bat - safe to overwrite.
    echo enabled = %ENABLED%
    echo session_minutes = %SESSION%
    echo start_delay_minutes = %DELAY%
) > "%CFG%"

REM Mode and focus settings go in before the environment overrides below, so an
REM override still wins. Redirect FIRST: "echo key = 5>> file" would read 5>> as
REM "redirect handle 5".
if /I "%MODE%"=="bench" (
    >> "%CFG%" echo require_airborne = false
    >> "%CFG%" echo clean_flight_chance = 0
    >> "%CFG%" echo debug_reveal = true
    >> "%CFG%" echo grade_window_seconds = 20
    >> "%CFG%" echo takeoff_cards = false
)
if /I "%MODE%"=="check" (
    >> "%CFG%" echo clean_flight_chance = 0
    >> "%CFG%" echo debug_reveal = true
)
if defined FOCUS if /I not "%FOCUS%"=="any" >> "%CFG%" echo practice_focus = %FOCUS%

if defined CLEAN_FLIGHT_CHANCE >> "%CFG%" echo clean_flight_chance = %CLEAN_FLIGHT_CHANCE%
if defined FAILURE_DEADLINE >> "%CFG%" echo failure_deadline_minutes = %FAILURE_DEADLINE%
if defined DEBUG_REVEAL >> "%CFG%" echo debug_reveal = %DEBUG_REVEAL%
if defined PRACTICE_ENGINE >> "%CFG%" echo practice_engine = %PRACTICE_ENGINE%
if defined PRACTICE_SEVERITY >> "%CFG%" echo practice_severity = %PRACTICE_SEVERITY%
if defined TOTAL_FAILURE_MODE >> "%CFG%" echo total_failure_mode = %TOTAL_FAILURE_MODE%
REM Redirect FIRST in these: "echo key = 5>> file" would read 5>> as "redirect handle 5".
if defined TAKEOFF_CARDS >> "%CFG%" echo takeoff_cards = %TAKEOFF_CARDS%
if defined TAKEOFF_MIN_FT >> "%CFG%" echo takeoff_min_ft = %TAKEOFF_MIN_FT%
if defined TAKEOFF_SPLIT_FT >> "%CFG%" echo takeoff_split_ft = %TAKEOFF_SPLIT_FT%
if defined TAKEOFF_MAX_FT >> "%CFG%" echo takeoff_max_ft = %TAKEOFF_MAX_FT%

echo [practice] Wrote %CFG%
echo [practice] Launching %XPLANE_EXE%

if not exist "%XPLANE_EXE%" (
    echo [practice] ERROR: X-Plane.exe not found at %XPLANE_EXE%
    goto :fail
)

start "" "%XPLANE_EXE%"
endlocal
exit /b 0

REM Launched from a desktop shortcut, the console closes the moment the script
REM exits - hold it open so the error can actually be read.
:fail
pause
exit /b 1
