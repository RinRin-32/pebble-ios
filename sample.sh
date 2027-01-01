#!/bin/bash
# Only for one sampling run. usage: sample.sh <folder for the samples>
# Sleeps until a test says that a page is silent, then takes one-second stack samples of the
# test app and WebKit's processes, twice at most. Only the call graphs are kept.
set -u
out=$1 mark=/tmp/pebble-silent-page; mkdir -p "$out"; rm -f $mark
most() { perl -e 'my $t = shift; my $p = fork; if (!$p) { setpgrp; exec @ARGV; exit 127 }
  $SIG{ALRM} = sub { kill KILL => -$p; exit 124 }; alarm $t; waitpid $p, 0; exit($? >> 8)' "$@"; }
for turn in 1 2; do
  until [ -s $mark ]; do sleep 1; done
  page=$(tr -cd 0-9 <$mark)
  others=$(ps -Axo pid=,comm= | grep -E 'Pebble.app/Pebble$|com.apple.WebKit.(GPU|Networking)' | grep -E 'CoreSimulator|simruntime' | awk '{print $1}' | head -4)
  for id in $page $others; do
    name=$(basename "$(ps -o comm= -p "$id")"); raw=$(mktemp)
    most 40 ${SUDO:-} sample "$id" 1 -file "$raw" >/dev/null 2>&1; echo "$(date -u +%H:%M:%S) sample $turn of $name: $?"
    ${SUDO:-} cat "$raw" | sed -n '/^Call graph/,/^Binary Images/p' | grep -v '^Binary Images' >"$out/$turn-$name-$id.txt"
  done
  touch "$out/done-$turn"; sleep 15
done
