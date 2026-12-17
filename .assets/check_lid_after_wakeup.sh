#!/bin/bash
# Give the resume sequence a moment to settle before checking the lid.
sleep 2

# Rate-limit: never trigger two suspends within 60 seconds, so a machine that
# is repeatedly woken up cannot end up in a tight suspend/resume loop.
STAMP=/run/check-lid-last-suspend
now=$(date +%s)
if [ -r "$STAMP" ]; then
  last=$(<"$STAMP")
  if [[ $last =~ ^[0-9]+$ ]] && (( now - last < 60 )); then
    exit 0
  fi
fi

# Only act when the lid state is actually readable. On machines without
# /proc/acpi/button/lid the glob matches nothing (nullglob), so the loop body
# never runs and the script exits quietly.
shopt -s nullglob
for state in /proc/acpi/button/lid/*/state; do
  [ -r "$state" ] || continue
  if grep -q "closed" "$state"; then
    printf '%s' "$now" > "$STAMP" 2>/dev/null || true
    exec systemctl suspend
  fi
done
