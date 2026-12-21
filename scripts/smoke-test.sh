#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
app=${1:-"$repo/dist/Busted.app"}
[[ -d "$app" ]] || { printf 'App not found: %s\n' "$app" >&2; exit 1; }
fixture=$(mktemp -d "${TMPDIR:-/tmp}/busted-smoke.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/skills/demo"
printf '%s\n' '# Baseline' > "$fixture/skills/demo/SKILL.md"
open -n "$app" --args --smoke-test "$fixture"
for ((i=0; i<70; i++)); do
    if [[ -f "$fixture/result" ]]; then
        result=$(<"$fixture/result")
        printf '%s\n' "$result"
        [[ "$result" == PASS* ]]
        exit
    fi
    sleep .25
done
printf 'Busted did not report a smoke-test result\n' >&2
exit 1
