#!/usr/bin/env bash
# Run the kern simulator from artifacts/kern_simulator.
#
#   bash scripts/run-simulator.sh [WIDTHxHEIGHT] [--width W] [--height H]
#                                 [--data-dir DIR] [extra sim args...]
#
# Defaults: 540x960 (wave_43-class panel; the simulator's own --width/
# --height defaults are board-sized, this pins a readable window).
# Data persists under ${KERN_SIM_DATA:-/tmp/kern-sim-data} unless
# --data-dir is given.  The published binary is built WITH the PC/SC
# NFC backend (KERN_SIM_PCSC=ON): it needs libpcsclite and a running
# pcscd that can open the reader (udev MODE=0666 for the reader, or
# run pcscd + this script inside a user namespace -- see
# kern/components/nfc/nfc_pcsc.c).  Without them, SeedKeeper card
# operations fail cleanly as "NFC device unavailable".
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/artifacts/kern_simulator"

[ -x "$BIN" ] || {
    echo "no simulator binary at $BIN" >&2
    echo "build it with: cmake -S kern/simulator -B \$KERN_NEXUS_BUILD/simulator-build && cmake --build \$KERN_NEXUS_BUILD/simulator-build && cp \$KERN_NEXUS_BUILD/simulator-build/kern_simulator artifacts/" >&2
    exit 1
}

WIDTH=540
HEIGHT=960
DATA_DIR="${KERN_SIM_DATA:-/tmp/kern-sim-data}"
EXTRA=()
while [ $# -gt 0 ]; do
    case "$1" in
        --width)   WIDTH=$2; shift 2 ;;
        --width=*) WIDTH=${1#*=}; shift ;;
        --height)  HEIGHT=$2; shift 2 ;;
        --height=*) HEIGHT=${1#*=}; shift ;;
        --data-dir)   DATA_DIR=$2; shift 2 ;;
        --data-dir=*) DATA_DIR=${1#*=}; shift ;;
        [0-9]*x[0-9]*)
            WIDTH=${1%%x*}
            HEIGHT=${1##*x}
            shift ;;
        *) EXTRA+=("$1"); shift ;;
    esac
done

mkdir -p "$DATA_DIR"
exec "$BIN" --width "$WIDTH" --height "$HEIGHT" --data-dir "$DATA_DIR" "${EXTRA[@]}"
