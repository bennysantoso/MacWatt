#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -f "$tmp/sensors.o" "$tmp/hardware.o" "$tmp/tests"; rmdir "$tmp"' EXIT
compiler=${RUSTC:-rustc}
clang -fobjc-arc -O2 -c hardware.m -o "$tmp/hardware.o"
clang -fobjc-arc -O2 -c sensors.m -o "$tmp/sensors.o"
"$compiler" --edition=2021 -O main.rs -C link-arg="$tmp/sensors.o" -C link-arg="$tmp/hardware.o" -l framework=Foundation -l framework=IOKit -l objc -o macwatt
if [ "${1:-}" = "--test" ]; then
    "$compiler" --edition=2021 --test main.rs -o "$tmp/tests"
    "$tmp/tests"
    "$compiler" --edition=2021 -A dead_code --cfg macwatt_app --test app/bridge.rs -C link-arg="$tmp/sensors.o" -C link-arg="$tmp/hardware.o" -l framework=Foundation -l framework=IOKit -l objc -o "$tmp/tests"
    "$tmp/tests"
fi
