#!/usr/bin/env bash
# pull-image.sh on a fake podman: one attempt when the first is good, a new
# one after a failure, three at most, podman's error shown and the failure
# passed on.
#
# Then who pulls: no workflow or script of .github pulls an image by itself,
# and a `podman run` of an image that is not local (a registry's name, or
# build-qcow2.sh's builder) says --pull=never, so that a missing image is
# pulled by pull-image.sh or not at all. Last, build-qcow2.sh with a fake
# sudo: both images are pulled before the builder runs, a failed pull ends it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out"; fails=$((fails+1)); fi
}
mkdir "$T/bin"
cat > "$T/bin/podman" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$T/calls"
if [ "$(wc -l < "$T/calls")" -le "$FAILURES" ]; then echo "Error: unexpected EOF" >&2; exit 125; fi
STUB
chmod +x "$T/bin/podman"
pull() {  # pull <how many attempts fail>
  RC=0; : > "$T/calls"
  env -i PATH="$T/bin:/usr/bin:/bin" T="$T" FAILURES="$1" PULL_PAUSE=0 \
    bash "$ROOT/.github/scripts/pull-image.sh" registry.example/image > "$T/out" 2>&1 || RC=$?
  CALLS="$(wc -l < "$T/calls")"
}
pull 0
check "a good pull: one attempt (rc $RC, $CALLS)"                test "$RC $CALLS" = "0 1"
check "...of the image asked for"                                grep -qx "pull --quiet registry.example/image" "$T/calls"
pull 1
check "a connection dropped once: a second attempt (rc $RC, $CALLS)" test "$RC $CALLS" = "0 2"
check "...and podman's error is in the log"                      grep -q "unexpected EOF" "$T/out"
pull 2
check "dropped twice: a third (rc $RC, $CALLS)"                  test "$RC $CALLS" = "0 3"
pull 9
check "a registry that does not answer: three, then a failure (rc $RC, $CALLS)" test "$RC $CALLS" = "1 3"

python3 - "$ROOT/.github" > "$T/out" 2>&1 <<'PY' && RC=0 || RC=$?
import pathlib, re, sys
bad = []
for path in sorted(pathlib.Path(sys.argv[1]).rglob("*")):
    if path.suffix not in (".yml", ".sh", ".py") or path.name == "pull-image.sh":
        continue
    # Commands without their comments, continued lines joined.
    text = re.sub(r"(?m)^\s*#.*$", "", path.read_text(encoding="utf-8")).replace("\\\n", " ")
    for line in text.splitlines():
        if re.search(r"\b(?:podman|docker)\s+pull\b", line):
            bad.append(f"{path.name}: pulls by itself: {line.strip()[:120]}")
        if re.search(r"\bpodman\s+run\b.*(?:\bquay\.io/|\bghcr\.io/|\$\{?(?:CHUNKAH_REF|BIB)\b)", line) and "--pull=never" not in line:
            bad.append(f"{path.name}: podman run may pull: {line.strip()[:120]}")
print("\n".join(bad) or "only pull-image.sh pulls")
sys.exit(1 if bad else 0)
PY
check "only pull-image.sh pulls images"                          [ "$RC" = 0 ]

cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  */pull-image.sh\ *) echo "pull ${*##* }" >> "$T/calls"; [[ "${*##* }" != *"$AWAY"* ]] ;;
  "podman run "*) echo "build $*" >> "$T/calls"; mkdir -p output/qcow2; : > output/qcow2/disk.qcow2 ;;
  "chown "*) ;;
  *) echo "unexpected: $*" >&2; exit 99 ;;
esac
STUB
chmod +x "$T/bin/sudo"
disk() {  # disk <part of the name of the image that cannot be pulled>
  RC=0; : > "$T/calls"; rm -rf "$T/work"; mkdir "$T/work"; : > "$T/work/disk.toml"
  (cd "$T/work" && env -i PATH="$T/bin:/usr/bin:/bin" T="$T" AWAY="$1" \
    bash "$ROOT/.github/scripts/build-qcow2.sh" registry.example/image disk.toml) > "$T/out" 2>&1 || RC=$?
}
disk "nothing"
check "the disk: the image, the builder, then the build (rc $RC)" \
  test "$RC $(cut -d' ' -f1 "$T/calls" | tr '\n' ' ')" = "0 pull pull build "
check "...from that image and that configuration"                bash -c "grep -q ' -v $T/work/disk.toml:/config.toml:ro .* registry.example/image\$' '$T/calls'"
disk "bootc-image-builder"
check "...no builder, no build (rc $RC)"                         bash -c "[ '$RC' != 0 ] && ! grep -q ^build '$T/calls'"
check "...and an error names it, for the issue about a blocked promotion" grep -q "^::error::could not pull quay.io/centos-bootc/bootc-image-builder@" "$T/out"

if (( fails )); then echo "$fails pull-image case(s) failed"; exit 1; fi
echo "all pull-image cases passed"
