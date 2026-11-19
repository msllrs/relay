#!/bin/bash
# Runs the standalone test harnesses in RelayTests/. Each harness names the
# sources it needs in its header's `cat … && swift …` line; this concatenates
# the same files and runs them, so adding a harness needs no change here.
#
# Usage: Scripts/run-harnesses.sh [RelayTests/<name>-harness.swift]...
set -uo pipefail

cd "$(dirname "$0")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

harnesses=("$@")
[ ${#harnesses[@]} -eq 0 ] && harnesses=(RelayTests/*-harness.swift)

failed=()
for harness in "${harnesses[@]}"; do
    name=$(basename "$harness" .swift)
    header=$(sed -n '1,15p' "$harness" | grep '^//')
    # Source paths in header order, without repeats (the harness itself is last).
    sources=$(echo "$header" | grep -oE '(Relay|RelayTests)/[A-Za-z0-9_+./-]+\.swift' | awk '!seen[$0]++')
    flags=()
    echo "$header" | grep -q 'enable-bare-slash-regex' && flags=(-enable-bare-slash-regex)

    # shellcheck disable=SC2086
    cat $sources > "$WORK/$name.swift" < /dev/null
    # Harnesses with an @main entry point are compiled, the way their headers run them.
    if echo "$header" | grep -q 'parse-as-library'; then
        run() { swiftc -parse-as-library -swift-version 6 "$WORK/$name.swift" -o "$WORK/$name" && "$WORK/$name"; }
    else
        run() { swift ${flags[@]+"${flags[@]}"} "$WORK/$name.swift"; }
    fi
    if run > "$WORK/$name.log" 2>&1; then
        echo "PASS  $name ($(grep -c '^PASS' "$WORK/$name.log") checks)"
    else
        echo "FAIL  $name"
        grep -E '^FAIL|error:' "$WORK/$name.log" | head -10 | sed 's/^/      /'
        failed+=("$name")
    fi
done

if [ ${#failed[@]} -gt 0 ]; then
    echo "${#failed[@]} harness(es) failed: ${failed[*]}" >&2
    exit 1
fi
