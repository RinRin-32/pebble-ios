#!/bin/bash
# Only for one measuring run. usage: measure.sh <name> <folder> <simulator> <limit in s> [xcodebuild arguments]
# Writes names, processor and memory of processes; no arguments and no environment.
# Every program it starts has a hard limit, and what is known so far is always on disk.
set -u
name=$1 folder=$2 sim=$3 limit=$4; shift 4
out=${OUT:?}; raw=$(mktemp); mkdir -p "$out"
now() { date -u +%H:%M:%S; }
say() { echo "$(now) $name: $*" | tee -a "$out/steps-$name.txt"; }
# most <seconds> <program...>: killed for good when the time is up (result 124)
most() { perl -e 'my $t = shift; my $p = fork; if (!$p) { setpgrp; exec @ARGV; exit 127 }
  $SIG{ALRM} = sub { kill KILL => -$p; exit 124 }; alarm $t; waitpid $p, 0; exit($? >> 8)' "$@"; }
step() { local t=$SECONDS; most "$@" >/dev/null 2>&1; say "${*:2:3} → $? after $((SECONDS - t)) s"; }
keep() { grep -aoE "(✔|✘) (Test|Suite) .*(passed|failed) after.*|✘ Test .*|◇ Test .* started|✔ Test run.*|LOGINS .*|Restarting after.*|didBecomeUnresponsive" \
  "$raw" | cut -c1-240 >"$out/tests-$name.txt"; }
step 30 xcrun simctl shutdown "$sim"
[ "${ERASE:-}" = yes ] && step 60 xcrun simctl erase "$sim"
step 30 xcrun simctl boot "$sim"; step 150 xcrun simctl bootstatus "$sim"
say "tests start"
(cd "$folder" && most "$limit" xcodebuild -project Pebble.xcodeproj -scheme Pebble -derivedDataPath "${BUILT:-build}" \
  -destination "id=$sim" -parallel-testing-enabled NO -collect-test-diagnostics never "$@" \
  test-without-building) >"$raw" 2>&1 &
tests=$!; start=$SECONDS; seen=0; quiet=$SECONDS; samples=0
while kill -0 $tests 2>/dev/null; do
  { echo "== $(now) $name"; most 15 top -l 2 -s 1 -n 14 -o cpu -stats command,cpu,mem,threads,state |
      awk '/^Processes:/ {n++} n==2 && !/^Networks|^Disks|^SharedLibs|^MemRegions/'
    sysctl -n vm.swapusage; } >>"$out/load-$name.txt" 2>&1
  keep
  lines=$(grep -acE "(◇|✔|✘) " "$raw")
  [ "$lines" != "$seen" ] && { seen=$lines; quiet=$SECONDS; }
  # Nothing began or ended for 20 s: what do the app and WebKit's own processes do?
  if [ "$seen" -gt 0 ] && [ $((SECONDS - quiet)) -gt "${QUIET:-20}" ] && [ $samples -lt 3 ]; then
    samples=$((samples + 1)); say "hangs, sample $samples"
    for id in $(ps -Axo pid=,comm= | grep -E 'Pebble.app/Pebble$|simruntime.*com.apple.WebKit' | awk '{print $1}' | tail -6); do
      most 10 ${SUDO:-} sample "$id" 1 -file "$out/sample-$name-$samples-$id.txt" >/dev/null 2>&1
    done
    quiet=$((SECONDS + 15))
  fi
  sleep "${PAUSE:-3}"
done
wait $tests; result=$?
keep; grep -E "✘|Test run|LOGINS|Restarting" "$out/tests-$name.txt"
say "ended with $result after $((SECONDS - start)) s (124: stopped by the limit)"
step 30 xcrun simctl shutdown "$sim"; rm -f "$raw"
exit 0
