#!/usr/bin/env bash
# Practice launcher for the Random Engine Failure script (Linux/macOS).
# Mirrors tools/practice-launch.bat.
#
# X-Plane does not forward command-line arguments to FlyWithLua, so instead of
# "passing a flag to X-Plane" we write the script's config file first, then
# start X-Plane. Same effect: a one-command way to control the session.
#
# NOTE: this rewrites random_engine_out.cfg from scratch, so any key it does not
# emit falls back to the script default. Keys it does not manage (notably
# clean_flight_chance, min_reduction/max_reduction) can be set via the
# environment overrides below. The scenario deck itself lives in
# random_engine_out.state and is NOT touched here — delete that file to reset it.
#
# Usage:
#   ./practice-launch.sh                 # failures enabled with defaults (same as "armed")
#   ./practice-launch.sh armed           # failures enabled with defaults
#   ./practice-launch.sh armed 10        # enabled, 10 min of quiet flying first
#   ./practice-launch.sh armed 0 50      # enabled, 50-minute session (2 pomodoros)
#   ./practice-launch.sh armed 0 25 takeoff
#                                        # enabled, working on one part of the flight; the 4th
#                                        # argument is any (default) | takeoff | cruise | arrival
#   ./practice-launch.sh off             # normal flight (failures DISABLED)
#   ./practice-launch.sh bench           # TEST settings: a failure within about a minute, even on
#                                        # the ground, with the card shown (OPERATIONAL-CHECK.md)
#   ./practice-launch.sh check           # TEST settings: takeoff failures with the card shown
#
# Armed is the default because the launcher only exists for practice, so a
# desktop shortcut that passes no arguments arms the session.
#
# Optional environment overrides:
#   XPLANE_PATH          Install dir      (default: ~/X-Plane 12)
#   XPLANE_EXE           Executable name  (default: X-Plane-x86_64; macOS: "X-Plane 12.app")
#   CLEAN_FLIGHT_CHANCE  Share of flights with no failure (default: script default)
#   FAILURE_DEADLINE     Fire by this minute of flight at the latest (0 = off)
#   DEBUG_REVEAL         true = show the drawn card and countdown in the GUI
#   PRACTICE_ENGINE      always fail this engine (1-based; default: random)
#   PRACTICE_SEVERITY    always this severity: light | heavy | total
#   TOTAL_FAILURE_MODE   idle = a total failure is only the throttle held at idle; armed mode defaults
#                        to dead, a REAL engine failure
#   TAKEOFF_CARDS        false = no low-level takeoff failures (default: on)
#   TAKEOFF_MIN_FT / TAKEOFF_SPLIT_FT / TAKEOFF_MAX_FT
#                        takeoff failure window in feet above ground
#                        (takeoff_low = min..split, takeoff_climb = split..max)
set -euo pipefail

XPLANE_PATH="${XPLANE_PATH:-${HOME}/X-Plane 12}"
SCRIPTS_DIR="${XPLANE_PATH}/Resources/plugins/FlyWithLua/Scripts"
CFG="${SCRIPTS_DIR}/random_engine_out.cfg"

# tr, not ${1,,}: macOS ships bash 3.2, which has no case-conversion expansion.
MODE="$(printf '%s' "${1:-armed}" | tr '[:upper:]' '[:lower:]')"
DELAY="${2:-0}"
SESSION="${3:-25}"
FOCUS="$(printf '%s' "${4:-}" | tr '[:upper:]' '[:lower:]')"

case "${MODE}" in
    armed)
        ENABLED="true"
        # A practice session means a real engine loss: dead unless the caller asked for idle.
        TOTAL_FAILURE_MODE="${TOTAL_FAILURE_MODE:-dead}"
        echo "[practice] Arming random engine failure (session: ${SESSION} min, quiet for the first ${DELAY} min of flight)."
        ;;
    off)
        ENABLED="false"
        echo "[practice] Normal flight - random engine failure DISABLED."
        ;;
    bench)
        # Test settings for OPERATIONAL-CHECK.md: a failure within about a minute, even
        # sitting on the ground. The extra settings are written below.
        ENABLED="true"; DELAY=0; SESSION=1
        echo "[practice] BENCH test settings: a failure within about a minute, even on the ground."
        ;;
    check)
        # Test settings for the takeoff-failure flights: takeoff failures, nothing quiet,
        # and the card and its height shown in the window.
        ENABLED="true"; DELAY=0; SESSION=25; FOCUS="takeoff"
        echo "[practice] CHECK test settings: takeoff failures, card shown in the window."
        ;;
    *)
        # Reject rather than guess: a typo must not silently pick a mode.
        echo "[practice] ERROR: unknown mode \"${1}\" - use \"armed\", \"off\", \"bench\" or \"check\"." >&2
        exit 1
        ;;
esac

# Same rule for the focus: any (the default), takeoff, cruise or arrival.
case "${FOCUS}" in
    ""|any|takeoff|cruise|arrival) ;;
    *)
        echo "[practice] ERROR: unknown focus \"${4}\" - use \"any\", \"takeoff\", \"cruise\" or \"arrival\"." >&2
        exit 1
        ;;
esac

if [[ ! -d "${SCRIPTS_DIR}" ]]; then
    echo "[practice] ERROR: FlyWithLua Scripts folder not found:" >&2
    echo "            ${SCRIPTS_DIR}" >&2
    echo "            Set XPLANE_PATH or install FlyWithLua first." >&2
    exit 1
fi

# Write the config the Lua script reads on load.
cat > "${CFG}" <<EOF
# Auto-generated by practice-launch.sh - safe to overwrite.
enabled = ${ENABLED}
session_minutes = ${SESSION}
start_delay_minutes = ${DELAY}
EOF

# Mode and focus settings go in before the environment overrides below, so an
# override still wins.
case "${MODE}" in
    bench)
        {
            echo "require_airborne = false"
            echo "clean_flight_chance = 0"
            echo "debug_reveal = true"
            echo "grade_window_seconds = 20"
            echo "takeoff_cards = false"
        } >> "${CFG}"
        ;;
    check)
        {
            echo "clean_flight_chance = 0"
            echo "debug_reveal = true"
        } >> "${CFG}"
        ;;
esac
if [[ -n "${FOCUS}" && "${FOCUS}" != "any" ]]; then
    echo "practice_focus = ${FOCUS}" >> "${CFG}"
fi

if [[ -n "${CLEAN_FLIGHT_CHANCE:-}" ]]; then
    echo "clean_flight_chance = ${CLEAN_FLIGHT_CHANCE}" >> "${CFG}"
fi
if [[ -n "${FAILURE_DEADLINE:-}" ]]; then
    echo "failure_deadline_minutes = ${FAILURE_DEADLINE}" >> "${CFG}"
fi
if [[ -n "${DEBUG_REVEAL:-}" ]]; then
    echo "debug_reveal = ${DEBUG_REVEAL}" >> "${CFG}"
fi
if [[ -n "${PRACTICE_ENGINE:-}" ]]; then
    echo "practice_engine = ${PRACTICE_ENGINE}" >> "${CFG}"
fi
if [[ -n "${PRACTICE_SEVERITY:-}" ]]; then
    echo "practice_severity = ${PRACTICE_SEVERITY}" >> "${CFG}"
fi
if [[ -n "${TOTAL_FAILURE_MODE:-}" ]]; then
    echo "total_failure_mode = ${TOTAL_FAILURE_MODE}" >> "${CFG}"
fi
if [[ -n "${TAKEOFF_CARDS:-}" ]]; then
    echo "takeoff_cards = ${TAKEOFF_CARDS}" >> "${CFG}"
fi
if [[ -n "${TAKEOFF_MIN_FT:-}" ]]; then
    echo "takeoff_min_ft = ${TAKEOFF_MIN_FT}" >> "${CFG}"
fi
if [[ -n "${TAKEOFF_SPLIT_FT:-}" ]]; then
    echo "takeoff_split_ft = ${TAKEOFF_SPLIT_FT}" >> "${CFG}"
fi
if [[ -n "${TAKEOFF_MAX_FT:-}" ]]; then
    echo "takeoff_max_ft = ${TAKEOFF_MAX_FT}" >> "${CFG}"
fi

echo "[practice] Wrote ${CFG}"

# Resolve how to launch X-Plane.
if [[ "$(uname -s)" == "Darwin" ]]; then
    APP="${XPLANE_EXE:-X-Plane 12.app}"
    APP_PATH="${XPLANE_PATH}/${APP}"
    if [[ ! -d "${APP_PATH}" ]]; then
        echo "[practice] ERROR: X-Plane app not found at ${APP_PATH}" >&2
        exit 1
    fi
    echo "[practice] Launching ${APP_PATH}"
    open "${APP_PATH}"
else
    EXE="${XPLANE_EXE:-X-Plane-x86_64}"
    EXE_PATH="${XPLANE_PATH}/${EXE}"
    if [[ ! -x "${EXE_PATH}" ]]; then
        echo "[practice] ERROR: X-Plane executable not found/executable at ${EXE_PATH}" >&2
        exit 1
    fi
    echo "[practice] Launching ${EXE_PATH}"
    "${EXE_PATH}" &
fi
