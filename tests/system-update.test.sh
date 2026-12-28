#!/usr/bin/env bash
# The update decision (/usr/libexec/margine/system-update), on a fake
# rpm-ostree and bootc:
#   - a deployment with layered packages takes rpm-ostree upgrade (bootc
#     upgrade refuses it), one without takes bootc upgrade;
#   - also when rpm-ostree says more than a pipe holds after the line that
#     decides: until 2026-12-16 the answer went through `| grep -q` under
#     pipefail, which SIGPIPE can fail although grep matched;
#   - the closing line says whether a deployment was staged.
# The script resets PATH for pkexec; the copy run here keeps the test's.
# It must run as root: in a user namespace (unshare -r) or with
# passwordless sudo; skipped where there is neither, except with
# SYSTEM_UPDATE_ROOT_REQUIRED=1 (lint.yml), where that is a failure.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/build_files/system_files/usr/libexec/margine/system-update"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" | tail -n 6; fails=$((fails+1)); fi
}
if unshare -r true 2>/dev/null; then AS_ROOT="unshare -r"
elif sudo -n true 2>/dev/null; then AS_ROOT="sudo -n"
elif [[ "${SYSTEM_UPDATE_ROOT_REQUIRED:-}" == 1 ]]; then
  echo "FAIL system-update cannot run as root here (SYSTEM_UPDATE_ROOT_REQUIRED=1)"; exit 1
else
  echo "skip system-update: no user namespace and no passwordless sudo here"; exit 0
fi
grep -qx 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin' "$SCRIPT" || { echo "FAIL the script no longer sets PATH as this test expects"; exit 1; }
grep -vx 'export PATH=/usr/sbin:/usr/bin:/sbin:/bin' "$SCRIPT" > "$T/system-update"
mkdir "$T/bin"
# rpm-ostree status [--json]: $FAKE_STATUS / $FAKE_JSON, then filler past
# 64 KiB; upgrade is logged.
cat > "$T/bin/rpm-ostree" <<'STUB'
#!/bin/sh
case "$1 ${2:-}" in
  "status ")       cat "$FAKE_STATUS"; seq -f '  filler line %06g of a long status' 1 3000 ;;
  "status --json") cat "$FAKE_JSON"; seq -f '  "filler-%06g": 0,' 1 3000 ;;
  *)               echo "rpm-ostree $*" >> "$FAKE_LOG" ;;
esac
STUB
printf '#!/bin/sh\necho "bootc $*" >> "$FAKE_LOG"\n' > "$T/bin/bootc"
chmod +x "$T/bin/rpm-ostree" "$T/bin/bootc"
run() {  # run STATUS JSON: RC, $T/out, $T/log
  printf '%s\n' "$1" > "$T/status"; printf '%s\n' "$2" > "$T/json"; : > "$T/log"; RC=0
  # shellcheck disable=SC2086  # AS_ROOT is a command and its option
  $AS_ROOT env PATH="$T/bin:/usr/bin:/bin" FAKE_STATUS="$T/status" FAKE_JSON="$T/json" FAKE_LOG="$T/log" \
    bash "$T/system-update" > "$T/out" 2>&1 || RC=$?
}
LAYERED='State: idle
Deployments:
* ostree-image-signed:docker://ghcr.io/daniel-g-carrasco/lucciola:stable
          LayeredPackages: steam lutris'
PLAIN='State: idle
Deployments:
* ostree-image-signed:docker://ghcr.io/daniel-g-carrasco/lucciola:stable'

for i in 1 2 3 4 5; do
  run "$LAYERED" '{ "staged" : true,'
  check "layered, past a pipe's size (run $i): rpm-ostree upgrade, not bootc (rc $RC)" \
    bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = "rpm-ostree upgrade" ]' _ "$RC" "$T/log"
done
check "  and it says a deployment is staged" grep -q '^Done. A new deployment is staged' "$T/out"
run "$PLAIN" '{ "staged" : false,'
check "no layers: bootc upgrade (rc $RC)" bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = "bootc upgrade" ]' _ "$RC" "$T/log"
check "  and it says nothing was staged" grep -q '^Done. Nothing new was staged' "$T/out"

[ "$fails" = 0 ] && echo "system-update: all checks passed" || { echo "system-update: $fails check(s) failed"; exit 1; }
