#!/bin/bash
# Builds the debug app and the self-test, then runs the quiet groups side by side.
# Add "focus" to also run the short test that really takes the keyboard for a few seconds.
cd "$(dirname "$0")/../.."
out="${PAD_TEST_OUT:-$(mktemp -d)}"
./build.sh debug > "$out/build.log" 2>&1 & swiftc -o "$out/selftest" Tests/SelfTest/main.swift 2> "$out/swiftc.log" & wait
grep -hE "error" "$out/build.log" "$out/swiftc.log" && exit 1
app="$PWD/build/debug/DesktopPad.app"
one() { perl -e 'alarm 110; exec @ARGV' "$out/selftest" "$app" "$1" "$out" > "$out/$1.log" 2>&1 || echo "$1: not all passed" >> "$out/$1.log"; }
for g in editing tables themes notes windows saving sync extras intro keyboard voiceover look pictures; do one $g & done; wait
[ "$1" = focus ] && one focus
for g in editing tables themes notes windows saving sync extras intro keyboard voiceover look pictures focus; do [ -f "$out/$g.log" ] && grep -v "^PASS" "$out/$g.log"; done
echo "Logs and pictures: $out"
