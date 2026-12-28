#!/usr/bin/env bash
# layer-watch.sh (base-watch.yml, about every six hours) on a fake podman, gh and
# layer-resolve: the majority of up to three looks decides a layer (each
# look may land on another mirror, and the mirrors disagree while a push
# propagates); a build starts only when a layer fails, no build is queued
# or running, and
# fewer than MAX_TRIES builds of main finished since the image was built;
# after that, no build and the ntfy message instead (no loop every six
# hours); no verdict (rc 2), a pull that fails or GitHub not answering
# start nothing. A layer that resolves with an i686 package off its twin is
# rc 1 like one that does not resolve, and the summary names the pair.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" "$T/output" 2>/dev/null; fails=$((fails+1)); fi
}

# layer-resolve: the next return code for the layer from $T/rc-<layer>
# (one per line, consumed in order; 0 when none is left). rc 1 is a layer
# that does not resolve, or, while $T/off-twin exists, one that resolves
# with an i686 package off its twin, as layer-plan.sh prints it.
cat > "$T/bin/layer-resolve" <<'EOF'
#!/usr/bin/env bash
f="$T/rc-$2"; rc="$(head -n1 "$f" 2>/dev/null)"; sed -i 1d "$f" 2>/dev/null
echo "check $2" >> "$T/calls"
if [[ "${rc:-0}" == 1 && -e "$T/off-twin" ]]; then
  printf 'i686 packages at a version other than their x86_64 twin (1):\n  expat (0:2.9.0-1.fc45, image 0:2.8.5-1.fc45)\nMARGINE-X-RESOLVE: FAIL 1 i686 package(s) off their twin version (rpm-ostree may refuse the pair): expat (0:2.9.0-1.fc45, image 0:2.8.5-1.fc45)\n'
  exit 1
fi
case "${rc:-0}" in
  0) echo "MARGINE-X-RESOLVE: PASS (7 requested)" ;;
  1) printf 'Problem: package libproxy-0.5.12-3.fc45.i686 from fedora requires libcurl.so.4, but none of the providers can be installed\n  - installed package libcurl-8.21.0-12.fc45.x86_64 conflicts with libcurl(x86-64) provided by libcurl-minimal-8.21.0-13.fc45.x86_64 from updates\nMARGINE-X-RESOLVE: FAIL does not resolve: Problem: package libproxy\n' ;;
  *) echo "MARGINE-X-RESOLVE: UNKNOWN dnf gave no verdict in three attempts" ;;
esac
exit "${rc:-0}"
EOF
# podman: pull fails when $T/pull-fails exists; inspect gives the label.
cat > "$T/bin/podman" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  pull) [[ ! -e "$T/pull-fails" ]] ;;
  image) [[ "$3" == *Labels* ]] && echo "2026-12-10T03:25:54Z" || echo "2026-12-10T04:17:05Z" ;;
esac
EOF
# gh run list: the runs of $T/runs-<status>.json through the real jq;
# fails when $T/gh-fails exists.
cat > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
[[ -e "$T/gh-fails" ]] && { echo "HTTP 502" >&2; exit 1; }
status="" jqx=""
while (( $# )); do
  case "$1" in --status) status="$2"; shift ;; --jq) jqx="$2"; shift ;; esac
  shift
done
jq -r "$jqx" "$T/runs-$status.json"
EOF
chmod +x "$T/bin/"*
export T

runs() {  # runs <status> <createdAt...>: the build runs gh lists
  local s="$1"; shift
  printf '%s\n' "$@" | jq -R '{createdAt: .}' | jq -s . > "$T/runs-$s.json"
  [[ $# == 0 ]] && echo '[]' > "$T/runs-$s.json"; return 0
}
run() {  # run <gaming rcs> [developer rcs]: one tick, outputs in $T/output
  rm -f "$T"/rc-* "$T/output" "$T/summary" "$T/calls"
  printf '%s\n' $1 > "$T/rc-gaming-native"
  printf '%s\n' ${2:-0} > "$T/rc-developer"  # unquoted on purpose: one rc per line
  PATH="$T/bin:$PATH" LAYER_RESOLVE="$T/bin/layer-resolve" CONFIRM_PAUSE=0 PULL_PAUSE=0 \
    GITHUB_OUTPUT="$T/output" GITHUB_STEP_SUMMARY="$T/summary" LAYERS="gaming-native developer" \
    bash "$ROOT/.github/scripts/layer-watch.sh" ghcr.io/example/lucciola:stable > "$T/out" 2>&1
}
is() { grep -qx "$1" "$T/output"; }
checks() { touch "$T/calls"; grep -c "^check $1" "$T/calls" || true; }

runs in_progress; runs queued
# One finished build before the image (the one that made it), none after.
runs completed 2026-12-10T03:20:00Z

run "0"
check "every layer resolves: no build" is rebuild=false
check "  two looks at each layer: two that agree end it" test "$(checks gaming-native)$(checks developer)" = 22

run "1 1"
check "a layer that fails two looks: a build" is rebuild=true
check "  not stuck" is stuck=false
check "  the outputs name the layer" is broken=gaming-native
check "  the summary says which layer" grep -q "| gaming-native | \*\*does not resolve\*\* (looks: FF)" "$T/summary"
check "  and which packages" grep -q "libcurl-8.21.0-12.fc45.x86_64 conflicts" "$T/summary"
check "  the other layer resolves" grep -q "| developer | resolves" "$T/summary"

touch "$T/off-twin"
run "1 1"
check "a layer that resolves with an i686 package off its twin, two looks: a build" is rebuild=true
check "  the summary gives the verdict line" grep -q "| gaming-native | \*\*does not resolve\*\* (looks: FF): FAIL 1 i686 package(s) off their twin version" "$T/summary"
check "  and names the pair under what dnf says" grep -qx "  expat (0:2.9.0-1.fc45, image 0:2.8.5-1.fc45)" "$T/summary"
rm "$T/off-twin"

run "1 0"
check "one failing look out of three (a mirror behind): no build" is rebuild=false
check "  three looks" test "$(checks gaming-native)" = 3

run "0 1 1"
check "a first look that passes on a mirror behind does not hide the break" is rebuild=true
run "1 0 1"
check "two failing looks out of three: a build" is rebuild=true

run "2 2 2"
check "no verdict (rc 2): no build" is rebuild=false
check "  and no notification" is stuck=false
check "  said in the summary" grep -q "| gaming-native | no verdict (looks: UUU)" "$T/summary"
run "2 1 2"
check "one failing look and no verdict otherwise: no build" is rebuild=false

run "1 1" "2 2 2"
check "a broken layer next to one without a verdict: a build" is rebuild=true

runs in_progress 2026-12-11T08:12:00Z
run "1 1"
check "a build already running: no build" is rebuild=false
check "  and no notification" is stuck=false
runs in_progress; runs queued 2026-12-11T08:12:00Z
run "1 1"
check "a build already queued: no build" is rebuild=false
runs queued

runs completed 2026-12-10T03:20:00Z 2026-12-10T12:00:00Z
run "1 1"
check "one build since the image did not cure it: another" is rebuild=true

runs completed 2026-12-10T03:20:00Z 2026-12-10T12:00:00Z 2026-12-10T18:30:00Z
run "1 1"
check "two builds since the image did not cure it: no build (no loop)" is rebuild=false
check "  stuck, for the ntfy notification" is stuck=true
check "  with a message that says what" grep -q "^message=gaming-native does not resolve against ghcr.io/example/lucciola:stable, and 2 builds since it" "$T/output"
run "0"
check "  and once the image resolves again, quiet" test "$(grep -c '=true' "$T/output")" = 0
runs completed 2026-12-10T03:20:00Z

touch "$T/gh-fails"
run "1 1"
check "GitHub does not list the runs: no build" is rebuild=false
check "  and no notification" is stuck=false
rm "$T/gh-fails"

touch "$T/pull-fails"
run "1 1"
check "the image cannot be pulled: nothing checked, no build" test "$(is rebuild=false && echo y)$(checks gaming-native)" = y0
rm "$T/pull-fails"

[ "$fails" = 0 ] && echo "layer-watch: all checks passed" || { echo "layer-watch: $fails check(s) failed"; exit 1; }
