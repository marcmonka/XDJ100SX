#!/bin/bash
# Keeps Mixxx running on the deck: if it crashes or is closed, it is started
# again. During shutdown, xdj-shutdown.py creates $STOP before closing
# Mixxx, so it is not restarted while the Pi powers off.
STOP=/tmp/mixxx-stop
LOG=$HOME/.mixxx/supervisor.log

rm -f "$STOP"
quick_exits=0
while true; do
    started=$(date +%s)
    # Mixxx's console output (Pro DJ Link's own log goes only there), kept
    # for this run and the one before.
    OUT=$HOME/.mixxx/stdout.log
    [ -f "$OUT" ] && mv -f "$OUT" "$OUT.1"
    mixxx "$@" > "$OUT" 2>&1
    code=$?
    [ -e "$STOP" ] && break
    echo "$(date '+%F %T') Mixxx exited (code $code), restarting" >> "$LOG"
    # Crash loop protection: if it keeps dying right after starting,
    # wait longer between attempts.
    if [ $(( $(date +%s) - started )) -lt 20 ]; then
        quick_exits=$((quick_exits + 1))
    else
        quick_exits=0
    fi
    if [ "$quick_exits" -ge 3 ]; then
        echo "$(date '+%F %T') Mixxx keeps exiting, waiting 30 s" >> "$LOG"
        sleep 30
        quick_exits=0
    else
        # Let ALSA release the DAC before the next start
        sleep 2
    fi
done
