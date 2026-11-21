#!/bin/bash
# TEMP-DEBUG-LATCH: continuous Dock/WindowManager log capture.
# TODO(dock-latch): Retire this temporary capture script when root cause is fixed
# and passive monitoring is no longer needed.
#
# `log show`/OSLogStore dumps return nothing on this machine (store broken),
# but `log stream` works. This watchdog keeps a live stream of every
# Dock <-> WindowManager IPC line (the reservation channel: minimumDockReveal
# / system control / expose mode) so that when the ~113pt latch forms, the
# exact Dock-side sequence is on disk and can be lined up against the MCSC
# DockLatchProbe timestamps in latch_probe.log.
#
# Usage:
#   scripts/latch-watchdog.sh start    # begin capture (truncates old file)
#   scripts/latch-watchdog.sh stop     # stop capture
#   scripts/latch-watchdog.sh status
#
# MCSC itself stays zero-footprint: this runs as a separate user process.
set -u
OUT="$HOME/Library/Logs/MCSC/dock_stream.log"
PIDFILE="$HOME/Library/Logs/MCSC/dock_stream.pid"

start() {
    if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
        echo "watchdog already running (pid $(cat "$PIDFILE"))"
        return 0
    fi
    : > "$OUT"
    # Dock/WindowManager emit their reservation channel at debug level (Df).
    # Without --info --debug the stream silently captures only activity lines.
    /usr/bin/log stream \
        --info --debug \
        --predicate 'process == "Dock" OR process == "WindowManager" OR eventMessage CONTAINS[c] "autohide" OR eventMessage CONTAINS[c] "dockreveal"' \
        --style compact > "$OUT" 2>&1 &
    echo $! > "$PIDFILE"
    sleep 1
    if kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
        echo "watchdog started (pid $(cat "$PIDFILE")) -> $OUT"
    else
        echo "watchdog failed to start"; rm -f "$PIDFILE"; return 1
    fi
}

stop() {
    if [ -f "$PIDFILE" ]; then
        kill "$(cat "$PIDFILE")" 2>/dev/null
        rm -f "$PIDFILE"
        echo "watchdog stopped"
    else
        echo "watchdog not running"
    fi
}

status() {
    if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null; then
        echo "running (pid $(cat "$PIDFILE")), $(wc -l < "$OUT") lines captured"
    else
        echo "not running"
    fi
}

case "${1:-status}" in
    start) start ;;
    stop)  stop ;;
    *)     status ;;
esac
