#!/bin/bash
# Runs the unit tests in independent groups side by side.
cd "$(dirname "$0")/.."
out="${PAD_TEST_OUT:-$(mktemp -d)}"
swift build --build-tests > "$out/unit-build.log" 2>&1 || { grep -E "error" "$out/unit-build.log" | sort -u; exit 1; }
bundle=$(ls -d "$(swift build --show-bin-path)"/*.xctest | head -1)
slow="testManyNotes testRandomChangesNeverLoseText testNotesTravelBothWays"
one() { xcrun xctest -XCTest "$2" "$bundle" > "$out/unit-$1.log" 2>&1 < /dev/null; }
sync=$(grep -oE "func test[A-Za-z]+" Tests/DesktopPadTests/SyncTests.swift | cut -c6- | while read -r t; do [[ " $slow " == *" $t "* ]] || printf "DesktopPadTests.SyncTests/%s," "$t"; done)
rest=$(grep -hoE "class [A-Za-z]+: XCTestCase" Tests/DesktopPadTests/*.swift | cut -d' ' -f2 | tr -d : | grep -v SyncTests | sed 's/^/DesktopPadTests./' | paste -sd, -)
for t in $slow; do one "$t" "DesktopPadTests.SyncTests/$t" & done
one sync "${sync%,}" & one rest "$rest" & wait
grep -hE "error:|5,000|1,000|Fatal" "$out"/unit-*.log | sed 's/.*DesktopPadTests\///'
for f in "$out"/unit-*.log; do [ "$f" = "$out/unit-build.log" ] || echo "$(basename "$f" .log): $(grep -E "Executed" "$f" | tail -1 | xargs)"; done
