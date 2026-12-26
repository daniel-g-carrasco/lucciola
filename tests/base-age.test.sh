#!/usr/bin/env bash
# .github/scripts/base-age.sh against a fake skopeo: a base that stopped, a
# base rebuilt on a Fedora image that stopped, one that cannot be read, one
# that no longer says what it was built from. And stale-image-alarm.yml:
# every state but fresh notifies and turns the run red.
# PyYAML is needed for the second part (lint.yml installs it).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out"; fails=$((fails+1)); fi
}
mkdir -p "$T/bin"
cat > "$T/bin/skopeo" <<'STUB'
#!/bin/sh
[ -n "$CREATED" ] || { echo "manifest unknown" >&2; exit 1; }
case "$*" in
  *--raw*) [ -z "$INDEX" ] || { echo '{"manifests":[{},{}]}'; exit 0; }
           printf '{"annotations":{"org.opencontainers.image.version":"%s"}}\n' "$VERSION" ;;
  *) printf '{"Created":"%s","Labels":{"org.opencontainers.image.version":"%s"}}\n' "$CREATED" "${LABEL:-45.29991231}" ;;
esac
STUB
chmod +x "$T/bin/skopeo"
ago() { date -u -d "$1 days ago" "+$2"; }
age() {  # age <created: days ago, or the text itself> <source version> [<label> [index]]
  RC=0
  local created="$1"; [[ ! "$1" =~ ^[0-9]+$ ]] || created="$(ago "$1" %Y-%m-%dT%H:%M:%SZ)"
  env -i PATH="$T/bin:/usr/bin:/bin" CREATED="$created" VERSION="$2" LABEL="${3:-}" INDEX="${4:-}" \
    bash "$ROOT/.github/scripts/base-age.sh" example.org/base:45 7 > "$T/out" 2>&1 || RC=$?
}
is() { [ "$RC" = 0 ] && [ "$(grep -c '^state=' "$T/out")" = 1 ] && grep -qx "state=$1" "$T/out"; }
has() { grep -qx "$1" "$T/out"; }

age 0 "45.$(ago 1 %Y%m%d).0"
check "both recent: fresh" is fresh
check "both recent: the ages are printed" has "source_age=1"
age 0 "45.$(ago 7 %Y%m%d).0"
check "source at the limit: fresh" is fresh
age 0 "45.$(ago 8 %Y%m%d).0"
check "rebuilt today on an old source: source-stale" is source-stale
check "rebuilt today on an old source: its age is printed" has "source_age=8"
age 8 "45.$(ago 9 %Y%m%d).0"
check "base not rebuilt: stale, whatever is under it" is stale
age 7 "45.$(ago 7 %Y%m%d).0"
check "base at the limit: fresh" is fresh
age "" ""
check "cannot be read: gone" is gone
age "the other day" "45.$(ago 1 %Y%m%d).0"
check "no date that can be read: gone" is gone
# Fedora's own image: an index with no annotation, its version in the label.
age 0 "" "45.$(ago 1 %Y%m%d).0" index
check "an index, a recent label: fresh" is fresh
check "an index, a recent label: its age is printed" has "source_age=1"
age 0 "" "45.$(ago 8 %Y%m%d).0" index
check "an index, an old label: source-stale" is source-stale
age 0 "" "" index
check "an index, a label of another form: source-unknown" is source-unknown
age 0 "45.$(ago 8 %Y%m%d).0" "45.$(ago 0 %Y%m%d).0"
check "an annotation goes before the label" is source-stale
# The last two: Universal Blue's own form of the version, and a day to come.
for v in "" stable 45 45.20261399.0 '45.20261222.0\nimage=x' "45.$(ago 1 %Y%m%d)" "45.$(ago -3 %Y%m%d).0"; do
  age 0 "$v"
  check "version '$v': source-unknown, not fresh" is source-unknown
  check "...and it is not repeated" bash -c "! grep -qE '^source=|^image=x' '$T/out'"
done

python3 - "$ROOT/.github/workflows/stale-image-alarm.yml" > "$T/out" 2>&1 <<'PY' && RC=0 || RC=$?
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["check"]["steps"]
bad = []
base = next((s for s in steps if s.get("id") == "base"), {})
if "base-age.sh" not in base.get("run", "") or base.get("continue-on-error"):
    bad.append("the base step does not run base-age.sh, or may fail unseen")
notify = next((s for s in steps if s.get("id") == "base_alarm"), {})
if notify.get("if") != "steps.base.outputs.state != 'fresh'":
    bad.append(f"notified only if {notify.get('if')}")
red = [s for s in steps if s.get("run", "").rstrip().endswith("exit 1") and "always()" in str(s.get("if"))]
if len(red) != 1 or "steps.base.outputs.state != 'fresh'" not in red[0]["if"]:
    bad.append("no final step that fails on every state but fresh")
print("\n".join(bad) or "stale-image-alarm.yml: every state but fresh alarms")
sys.exit(1 if bad else 0)
PY
check "stale-image-alarm.yml: every state but fresh alarms" [ "$RC" = 0 ]

if (( fails )); then echo "$fails base-age case(s) failed"; exit 1; fi
echo "all base-age cases passed"
