#!/bin/bash
# TEMP-DEBUG-LATCH: Dock 113pt latch reproducer.
# TODO(dock-latch): Retire this manual reproducer after root cause is fixed and
# the recovery/monitoring path has been validated without further latch incidents.
#
# Rapidly cycles Mission Control (enter -> short race delay -> exit) while
# MCSC is running, then samples the Dock autohide reservation gap on every
# screen. A healthy autohide Dock reserves 0-1pt; the ghost-gap latch
# reserves ~113pt. Companion to the in-app DockLatchProbe logs.
#
# Usage:
#   scripts/repro-dock-latch.sh [cycles] [minRace] [maxRace]
#     cycles   = number of MC enter/exit pairs (default 40)
#     minRace  = shortest hold inside MC before exit, seconds (default 0.05)
#     maxRace  = longest hold inside MC before exit, seconds (default 0.30)
#
# Requires: Terminal has Accessibility (System Events) permission.
# At the end the script reports LATCH/CLEAR and prints the MCSC
# DockLatchProbe timeline. Autohide state is restored if it was off.
set -u

MCSC_APP="MCSC"
KEY_MC=126   # Ctrl+Up = Mission Control toggle

cycles="${1:-40}"
minRace="${2:-0.05}"
maxRace="${3:-0.30}"

log() { printf '%s\n' "$*"; }

# --- sanity ----------------------------------------------------------------
if ! pgrep -x "$MCSC_APP" > /dev/null; then
    log "WARN: MCSC not running. Start it first: open /Applications/MCSC.app"
    log "      (Run again while MCSC is live to test the fix; killall MCSC for a no-MCSC baseline.)"
    read -r -p "Continue anyway for baseline? [y/N] " ans
    [ "${ans:-n}" = "y" ] || exit 1
fi

AH=$(defaults read com.apple.dock autohide 2>/dev/null || echo 0)
if [ "$AH" != "1" ]; then
    log "==> Dock autohide is OFF — enabling it (restored at exit)..."
    defaults write com.apple.dock autohide -bool true
    killall Dock 2>/dev/null
    sleep 1.5
    RESTORE_AUTOHIDE=1
else
    RESTORE_AUTOHIDE=0
fi

# --- helpers ---------------------------------------------------------------
send_mc() { osascript -e "tell application \"System Events\" to key code $KEY_MC using control down" >/dev/null 2>&1; }

sample_gap() {
    # Bottom reservation gap (pt) of every screen, comma-separated.
    osascript -l JavaScript <<'EOF'
ObjC.import('AppKit')
var screens = $.NSScreen.screens
var out = []
for (var i = 0; i < screens.count; i++) {
    var s = screens.objectAtIndex(i)
    out.push((s.frame.origin.y - s.visibleFrame.origin.y).toFixed(1))
}
out.join(',')
EOF
}

rand_delay() {
    awk -v a="$minRace" -v b="$maxRace" 'BEGIN{srand();printf "%.3f", a+rand()*(b-a)}'
}

latched() {
    # stdout gaps like "0.0" or "113.0,0.0" -> any screen >1pt = latch
    echo "$1" | tr ',' '\n' | awk '$1 > 1.0 {found=1} END{exit !found}'
}

# --- repro loop ------------------------------------------------------------
log "==> Reproducing: $cycles MC enter/exit cycles (hold ${minRace}s..${maxRace}s)..."
i=0
latch_hits=0
while [ "$i" -lt "$cycles" ]; do
    send_mc
    sleep "$(rand_delay)"
    send_mc
    i=$((i + 1))
    # Sample every 10 cycles: mid-loop sightings prove latch without wait.
    if [ $((i % 10)) -eq 0 ]; then
        gap=$(sample_gap)
        if latched "$gap"; then
            latch_hits=$((latch_hits + 1))
            log "    [$i/$cycles] LATCH MID-LOOP: gap=${gap}pt"
        else
            log "    [$i/$cycles] clear (gap=${gap}pt)"
        fi
    fi
done

# --- post-run sampling (match probe schedule: ~+1s, +4s, +9s) ---------------
log "==> Post-run sampling (exit-backoff is 1.2s; probe samples at t+1/t+3)..."
sleep 1
g1=$(sample_gap); sleep 3
g2=$(sample_gap); sleep 5
g3=$(sample_gap)

verdict_for() {
    if latched "$1"; then echo "LATCH"; else echo "clear"; fi
}

log ""
log "== RESULT =="
log "t+1s  : $(verdict_for "$g1")  gap=${g1}pt"
log "t+4s  : $(verdict_for "$g2")  gap=${g2}pt"
log "t+9s  : $(verdict_for "$g3")  gap=${g3}pt"
log "mid-loop latch sightings: $latch_hits/$((cycles / 10))"

if latched "$g1" || latched "$g2" || latched "$g3"; then
    log "STATUS: LATCH REPRODUCED — sticky ghost gap present."
else
    log "STATUS: no persistent latch this run. Increase cycles or narrow the race window:"
    log "  scripts/repro-dock-latch.sh 80 0.03 0.12"
fi

# --- MCSC probe timeline ----------------------------------------------------
log ""
log "== MCSC DockLatchProbe timeline (last 5m) =="
log show --predicate 'subsystem == "sj010.MCSC" AND category == "dock"' \
    --info --debug --last 5m --style compact 2>/dev/null \
    | grep -E "DockLatchProbe|latch guard|stale autohide" | tail -30 || true

# --- restore ----------------------------------------------------------------
if [ "$RESTORE_AUTOHIDE" = "1" ]; then
    log ""
    log "==> Restoring autohide=off..."
    defaults write com.apple.dock autohide -bool false
    killall Dock 2>/dev/null
fi
log "Tip: killall Dock always clears a stuck latch; the t+9s sample above ran before that."
