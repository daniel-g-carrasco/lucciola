#!/usr/bin/env bash
# .github/scripts/watch-due.sh, the gate of base-watch.yml's hourly ticks,
# on a fake gh:
#   - a manual run is due, without asking GitHub;
#   - due when no other run of the last 330 minutes has a watch job that
#     succeeded: none at all, only this run, only a skipped or failed watch;
#   - not due when one has;
#   - due when the runs cannot be read (a watch too many costs minutes);
#   - the window asked of gh is the last 330 minutes;
#   - base-watch.yml ticks hourly and its watch job waits for the gate.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DUE="$ROOT/.github/scripts/watch-due.sh"
WF="$ROOT/.github/workflows/base-watch.yml"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/err" 2>/dev/null | tail -n 4 || true; fails=$((fails+1)); fi
}
mkdir "$T/bin"
# gh run list: the ids in $T/runs (fails when FAKE_LIST_FAILS=1), its
# arguments logged; gh run view ID: the watch job's conclusion from
# $T/run-ID (fails when the file is missing).
cat > "$T/bin/gh" <<'STUB'
#!/bin/sh
echo "$*" >> "$FAKE_DIR/calls"
case "$1 $2" in
  "run list") [ "${FAKE_LIST_FAILS:-}" = 1 ] && exit 1; cat "$FAKE_DIR/runs" ;;
  "run view") [ -f "$FAKE_DIR/run-$3" ] || exit 1; cat "$FAKE_DIR/run-$3" ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$T/bin/gh"
due() {  # due EVENT: the answer in ANSWER, stderr in $T/err
  : > "$T/calls"
  ANSWER="$(env -i PATH="$T/bin:/usr/bin:/bin" FAKE_DIR="$T" FAKE_LIST_FAILS="${LIST_FAILS:-}" \
    EVENT="$1" RUN_ID=900 NOW=1765900000 bash "$DUE" 2>"$T/err")"
}
runs() { printf '%s\n' "$@" > "$T/runs"; }

runs 101; echo success > "$T/run-101"
due workflow_dispatch
check "a manual run is due" [ "$ANSWER" = true ]
check "  and GitHub is not asked" [ ! -s "$T/calls" ]
runs
due schedule;  check "no run in the window: due" [ "$ANSWER" = true ]
check "  the window is the last 330 minutes" \
  grep -q -- "--created >=$(date -u -d @$((1765900000 - 330 * 60)) +%Y-%m-%dT%H:%M:%SZ)" "$T/calls"
runs 900
due schedule;  check "only this run in the window: due" [ "$ANSWER" = true ]
runs 102 103; echo skipped > "$T/run-102"; echo failure > "$T/run-103"
due schedule;  check "only a skipped and a failed watch: due" [ "$ANSWER" = true ]
runs 102 101
due schedule;  check "a watch that succeeded in the window: not due" [ "$ANSWER" = false ]
runs 104
due schedule;  check "a run that cannot be read: due" [ "$ANSWER" = true ]
LIST_FAILS=1 due schedule; check "the runs cannot be listed: due" [ "$ANSWER" = true ]

check "base-watch.yml ticks every hour" grep -qx "    - cron: '23 \* \* \* \*'" "$WF"
check "  and its watch job waits for the gate, and only a plain false skips it" \
  bash -c 'grep -A3 "^  watch:" "$1" | grep -q "needs: gate" && grep -A4 "^  watch:" "$1" | grep -qF "if: \${{ !cancelled() && needs.gate.outputs.due != '"'"'false'"'"' }}"' _ "$WF"
# The gate's own line, run where watch-due.sh is missing: the answer is due.
line="$(sed -n 's/^ *\(due="$(.*\)$/\1/p' "$WF")"
check "  a gate whose script breaks answers due" \
  bash -c 'cd "$1" && eval "$2" 2>/dev/null; [ -n "$2" ] && [ "$due" = true ]' _ "$T" "$line"
check "  the gate looks for the watch job by the name it has" \
  bash -c 'grep -q "^    name: Compare base digest and layers" "$1" && grep -q "startswith(\"Compare base digest\")" "$2"' _ "$WF" "$DUE"

[ "$fails" = 0 ] && echo "watch-due: all checks passed" || { echo "watch-due: $fails check(s) failed"; exit 1; }
