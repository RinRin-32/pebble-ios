#!/bin/bash
# Only for one measuring run. usage: measure.sh <name> <folder> <simulator> <limit in s> [xcodebuild arguments]
# Writes names, processor and memory of processes; no arguments and no environment.
set -u
name=$1 folder=$2 sim=$3 limit=$4; shift 4
out=${OUT:?}; raw=$(mktemp); mkdir -p "$out"
now() { date -u +%H:%M:%S; }
xcrun simctl shutdown "$sim" 2>/dev/null
[ "${ERASE:-}" = yes ] && xcrun simctl erase "$sim"
xcrun simctl boot "$sim"; xcrun simctl bootstatus "$sim" >/dev/null
echo "$(now) $name: tests start"
(cd "$folder" && exec xcodebuild -project Pebble.xcodeproj -scheme Pebble -derivedDataPath "${BUILT:-build}" \
  -destination "id=$sim" -parallel-testing-enabled NO -collect-test-diagnostics never "$@" \
  test-without-building) >"$raw" 2>&1 &
tests=$!; start=$SECONDS; seen=0; quiet=$SECONDS; samples=0
while kill -0 $tests 2>/dev/null; do
  { echo "== $(now) $name"; top -l 2 -s 1 -n 14 -o cpu -stats command,cpu,mem,threads,state |
      awk '/^Processes:/ {n++} n==2 && !/^Networks|^Disks|^SharedLibs|^MemRegions/'
    sysctl -n vm.swapusage; } >>"$out/load-$name.txt" 2>&1
  lines=$(grep -acE "(◇|✔|✘) " "$raw")
  [ "$lines" != "$seen" ] && { seen=$lines; quiet=$SECONDS; }
  # Nothing began or ended for 20 s: what do the app and WebKit's own processes do?
  if [ $seen -gt 0 ] && [ $((SECONDS - quiet)) -gt "${QUIET:-20}" ] && [ $samples -lt 3 ]; then
    samples=$((samples + 1)); quiet=$((SECONDS + 15))
    echo "$(now) $name: hangs, sample $samples"
    for id in $(ps -Axo pid=,comm= | grep -E 'Pebble.app/Pebble$|simruntime.*com.apple.WebKit' | awk '{print $1}' | tail -6); do
      ${SUDO:-} sample "$id" 1 -file "$out/sample-$name-$samples-$id.txt" >/dev/null 2>&1
    done
  fi
  [ $((SECONDS - start)) -gt "$limit" ] && { echo "$(now) $name: stopped after $limit s"; kill $tests; break; }
  sleep 3
done
wait $tests 2>/dev/null
grep -aoE "(✔|✘) (Test|Suite) .*(passed|failed) after.*|✘ Test .*|✔ Test run.*|LOGINS .*|Restarting after.*|[a-zA-Z]+ process[^:]{0,40}became unresponsive.*|didBecomeUnresponsive" "$raw" | cut -c1-240 | tee "$out/tests-$name.txt" | grep -E "✘|Test run|LOGINS|Restarting"
echo "$(now) $name: ended after $((SECONDS - start)) s"
xcrun simctl shutdown "$sim"; rm -f "$raw"
