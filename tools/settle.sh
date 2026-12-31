#!/bin/bash
# Waits until a simulator that was just started has calmed down: half of the processor
# idle, three times in a row. Fails after ten minutes, so that nobody tests on a busy one.
calm=0
for _ in $(seq 60); do
  idle=$(top -l 2 -n 0 -s 5 | awk '/^CPU usage/ { idle = $7 } END { print int(idle) }')
  echo "$(date -u +%T) idle $idle %,$(uptime | sed 's/.*load/ load/')"
  if [ "$idle" -ge 50 ]; then calm=$((calm + 1)); else calm=0; fi
  [ $calm -ge 3 ] && exit 0
  sleep 3
done
echo "The simulator did not calm down."
exit 1
