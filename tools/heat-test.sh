#!/bin/sh
# Repeat CPU and GPU loads with cooling in between. Needs an adapter. Fans may be audible.
set -eu
usage() { echo "Usage: $0 [rounds 1-20] [load seconds 10-1200] [cool seconds 5-1200]   (default: 3 240 180)" >&2; exit 2; }
rounds=${1:-3}
load=${2:-240}
cool=${3:-180}
for n in "$rounds" "$load" "$cool"; do case $n in ''|0*|*[!0-9]*|?????*) usage ;; esac; done
[ "$rounds" -le 20 ] && [ "$load" -ge 10 ] && [ "$load" -le 1200 ] && [ "$cool" -ge 5 ] && [ "$cool" -le 1200 ] || usage
cd "$(dirname "$0")/.."
mkdir -p work
out="work/heat-test-$(date +%Y%m%d-%H%M%S)"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
trap '' HUP
export MACOSX_DEPLOYMENT_TARGET=14.0
for unit in hardware sensors; do clang -fobjc-arc -O2 -c "$unit.m" -o "$dir/$unit.o"; done
"${RUSTC:-rustc}" --edition 2021 --cfg macwatt_app -A dead_code --crate-type staticlib -C panic=abort -O app/bridge.rs -o "$dir/libengine.a"
clang -fobjc-arc -O2 -Wall tools/heat-test.m "$dir/libengine.a" "$dir/hardware.o" "$dir/sensors.o" \
    -framework Foundation -framework IOKit -framework Metal -o "$dir/heat-test"
echo "Running for $(((rounds * 2 * (load + cool) + cool) / 60)) minutes. Raw data: $out.csv"
# The engine prints its inventory on standard output. The report uses standard error.
code=0
/usr/bin/caffeinate -i "$dir/heat-test" "$rounds" "$load" "$cool" "$out.csv" > /dev/null 2> "$out.txt" || code=$?
cat "$out.txt"
exit "$code"
