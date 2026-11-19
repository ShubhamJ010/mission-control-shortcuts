#!/usr/bin/env zsh
# =============================================================================
# scripts/latch-monitor.sh
#
# Passive Dock autohide latch monitor and real-time incident logger.
# Strictly passive: does NOT restart Dock, does NOT modify preferences.
# TODO(dock-latch): Retire this diagnostic monitor after the macOS root cause is
# fixed and passive monitoring is no longer needed.
#
# Usage:
#   ./scripts/latch-monitor.sh
# =============================================================================

LOG_FILE="$HOME/Library/Logs/MCSC/latch_probe.log"
mkdir -p "$(dirname "$LOG_FILE")"
touch "$LOG_FILE"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

echo "${BOLD}${CYAN}=================================================================${NC}"
echo "${BOLD}${CYAN}             MCSC Dock Latch Monitor (Passive)                  ${NC}"
echo "${BOLD}${CYAN}=================================================================${NC}"

# 1. System state inspection
AUTOHIDE=$(defaults read com.apple.dock autohide 2>/dev/null || echo "0")
DOCK_PID=$(pgrep -x Dock || echo "none")
MCSC_PID=$(pgrep -x MCSC || echo "none")

if [ "$AUTOHIDE" = "1" ]; then
    echo -e "Dock autohide:   ${GREEN}ON (autohide=1)${NC}"
else
    echo -e "Dock autohide:   ${YELLOW}OFF (autohide=0)${NC} (Latch only reproduces when autohide is ON)"
fi
echo -e "Dock PID:        $DOCK_PID"
echo -e "MCSC PID:        $MCSC_PID"
echo -e "Probe log:       $LOG_FILE"
echo ""

# Helper to query current display gaps via JXA
check_gaps() {
    osascript -l JavaScript -e '
        ObjC.import("AppKit");
        var screens = $.NSScreen.screens;
        var count = screens.count;
        var out = [];
        for (var i = 0; i < count; i++) {
            var s = screens.objectAtIndex(i);
            var f = s.frame;
            var vf = s.visibleFrame;
            var gap = vf.origin.y - f.origin.y;
            out.push("Screen " + i + ": gap=" + gap.toFixed(1) + "pt (frame=" + f.size.width + "x" + f.size.height + ", visible=" + vf.size.width + "x" + vf.size.height + ")");
        }
        out.join(" | ");
    ' 2>/dev/null
}

INITIAL_GAPS=$(check_gaps)
echo -e "${BOLD}Current screen geometry:${NC}"
echo "  $INITIAL_GAPS"
echo ""
echo -e "${BOLD}${BLUE}Listening for events from MCSC probe and watching screen visibleFrame...${NC}"
echo -e "${CYAN}Press Ctrl+C to stop.${NC}"
echo "-----------------------------------------------------------------"

# Function to monitor probe log in real time
tail -n 20 -F "$LOG_FILE" | while IFS= read -r line; do
    if [[ "$line" == *"🚨 [DOCK LATCH DETECTED"* ]]; then
        printf "\a" # Terminal bell
        echo -e "${BOLD}${RED}$line${NC}"
    elif [[ "$line" == *"✅ [DOCK LATCH CLEARED"* ]]; then
        echo -e "${BOLD}${GREEN}$line${NC}"
    elif [[ "$line" == *"⏳ [DOCK LATCH STILL ACTIVE"* ]]; then
        echo -e "${YELLOW}$line${NC}"
    elif [[ "$line" == *"LATCH SIGHTING"* ]]; then
        echo -e "${RED}$line${NC}"
    elif [[ "$line" == *"MC exit detected"* ]] || [[ "$line" == *"MC deactivated"* ]]; then
        echo -e "${CYAN}$line${NC}"
    else
        echo "$line"
    fi
done
