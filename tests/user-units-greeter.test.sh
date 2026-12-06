#!/usr/bin/env bash
# Lucciola's user units stay out of the login screen's session: one prefix
# drop-in (build_files/system_files/usr/lib/systemd/user/margine-.service.d,
# linked from margine-.timer.d, lucciola-.service.d and lucciola-.timer.d)
# gives every margine-* and lucciola-* service and timer
# ConditionUser=!@system, and greetd, a system user, gets none of them.
# systemd itself is asked: `systemd-analyze --user condition --unit=` on the
# shipped units and drop-ins, found through SYSTEMD_UNIT_PATH, must evaluate
# that condition for each unit, and for no other unit (umbriel.service).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() { local n="$1"; shift; if "$@"; then echo "ok   $n"; else echo "FAIL $n"; { sed 's/^/     /' "$T/out" 2>/dev/null || true; } | tail -n 6; fails=$((fails+1)); fi; }
DROPIN="$ROOT/build_files/system_files/usr/lib/systemd/user/margine-.service.d/10-margine-not-greeter.conf"
U1="$ROOT/build_files/system_files/usr/lib/systemd/user"
U2="$ROOT/lucciola/system_files/usr/lib/systemd/user"

check "the drop-in says ConditionUser=!@system and nothing else" \
  bash -c "[ \"\$(grep -vE '^[[:space:]]*(#|$)' '$DROPIN')\" = \"\$(printf '[Unit]\nConditionUser=!@system')\" ]"
for d in margine-.timer.d lucciola-.service.d lucciola-.timer.d; do
  check "$d links to the one file" [ "$(readlink "$U1/$d/10-margine-not-greeter.conf")" = "../margine-.service.d/10-margine-not-greeter.conf" ]
done

if ! command -v systemd-analyze >/dev/null 2>&1; then
  echo "skip: no systemd-analyze here"
else
  mkdir -p "$T/units"
  # The units and the drop-in folders as the image has them (links kept);
  # the .wants folders are left out, they do not matter here.
  for u in "$U1"/* "$U2"/*; do
    case "$u" in *.wants) continue ;; esac
    cp -a "$u" "$T/units/"
  done
  mapfile -t units < <(cd "$T/units" && ls -d margine-*.service margine-*.timer lucciola-*.service lucciola-*.timer 2>/dev/null)
  check "there are units to look at (${#units[@]})" [ "${#units[@]}" -gt 10 ]
  for u in "${units[@]}"; do
    SYSTEMD_UNIT_PATH="$T/units:" systemd-analyze --user condition --unit="$u" > "$T/out" 2>&1 || true
    check "$u: systemd applies the condition" grep -qE "^$u: ConditionUser=!@system (succeeded|failed)\.$" "$T/out"
  done
  SYSTEMD_UNIT_PATH="$T/units:" systemd-analyze --user condition --unit=umbriel.service > "$T/out" 2>&1 || true
  check "umbriel.service is not touched" bash -c "! grep -q 'ConditionUser' '$T/out'"
fi

if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
