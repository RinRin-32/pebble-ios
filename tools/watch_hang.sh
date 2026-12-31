#!/bin/bash
# Diagnosis only. When one step takes over 8 s: what is every WebKit process doing? At most 3 times.
out=$1; mkdir -p "$out"; n=0
while [ $n -lt 3 ]; do
  sleep 1
  [ -f /tmp/pebble-step ] || continue
  age=$(( $(date +%s) - $(stat -f %m /tmp/pebble-step 2>/dev/null || date +%s) ))
  [ $age -ge "${LIMIT:-8}" ] || continue
  n=$((n + 1)); d="$out/$n"; mkdir -p "$d"
  { date -u; echo "step: $(cat /tmp/pebble-step), waiting $age s"; uptime; sysctl hw.ncpu hw.memsize vm.swapusage; } > "$d/what.txt"
  ps -axo pid,stat,pri,nice,%cpu,%mem,time,comm | sort -k5 -rn | head -40 > "$d/ps.txt"
  # pgrep and ps cut long names, so look at the whole path.
  names='com\.apple\.WebKit\.Networking|com\.apple\.WebKit\.WebContent|Pebble|adattributiond|trustd|nsurlsessiond|cfprefsd'
  ps -axo pid=,command= | grep CoreSimulator |
    sed -nE "s#^ *([0-9]+) .*/($names)( .*)?\$#\1 \2#p" | tail -24 > "$d/pids.txt"
  while read -r pid name; do
    sample "$pid" 2 -mayDie -file "$d/$name-$pid.txt" > /dev/null 2>&1 &
  done < "$d/pids.txt"
  wait $(jobs -p)
  top -l 2 -n 25 -o cpu > "$d/top.txt"
  sleep 12
done
