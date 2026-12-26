#!/bin/sh
# Measure the system-wide cost of MacWatt's polling. Leave the Mac idle with the lid open.
set -eu
usage() { echo "Usage: $0 [minutes 1-600] [block seconds 4-120]   (default: 90 30)" >&2; exit 2; }
minutes=${1:-90}
block=${2:-30}
case $minutes in ''|0*|*[!0-9]*|????*) usage ;; esac
case $block in ''|0*|*[!0-9]*|????*) usage ;; esac
[ "$minutes" -le 600 ] && [ "$block" -ge 4 ] && [ "$block" -le 120 ] || usage
cd "$(dirname "$0")/.."
mkdir -p work
out="work/poll-cost-$(date +%Y%m%d-%H%M%S)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
trap '' HUP
export MACOSX_DEPLOYMENT_TARGET=14.0
for unit in hardware sensors; do clang -fobjc-arc -O2 -c "$unit.m" -o "$dir/$unit.o"; done
"${RUSTC:-rustc}" --edition 2021 --cfg macwatt_app -A dead_code --crate-type staticlib -C panic=abort -O app/bridge.rs -o "$dir/libengine.a"
clang -O2 -Wall tools/poll-cost.c "$dir/libengine.a" "$dir/hardware.o" "$dir/sensors.o" \
    -framework Foundation -framework IOKit -framework CoreGraphics -o "$dir/poll-cost"
echo "Running for $minutes minutes. Raw data: $out.csv"
# The sleep assertion belongs to caffeinate and ends with the test, whatever the result.
# The display may sleep. Closing the lid still sleeps the Mac.
code=0
/usr/bin/caffeinate -i "$dir/poll-cost" "$minutes" "$block" "$out.csv" > "$out.txt" || code=$?
cat "$out.txt"
exit "$code"
