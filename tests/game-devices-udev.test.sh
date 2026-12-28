#!/usr/bin/env bash
# game-devices-udev in the image (build_files/65-game-devices/), on an
# archive made here, a curl that serves it and a udevadm that records what
# it is asked:
#   - the rules of the pinned archive land as 71-<name>.rules with the
#     licence, and the older copy ublue-os-udev-rules carries (the rules in
#     rules.d, and once more in a folder of their own) is gone;
#   - an archive that is not the pinned one installs nothing;
#   - a copy that folder did not list stops the build: under an older name
#     or a -gdu name this tag does not have, at priority 71 or any other,
#     in /usr/lib/udev/rules.d or in /etc/udev/rules.d; a file of another
#     project with a maker's name in it does not (60-steam-vr.rules,
#     60-nvidia.rules);
#   - rules udevadm verify refuses stop the build;
#   - a rule file that is a link (to a plain file of the same archive), and
#     one with a strange name, are refused, each by its own check;
#   - install.sh pins a version and a sha256, records the component for the
#     SBOM, and Renovate knows where the version is;
#   - the pull request check of the pin (.github/scripts/game-devices-pin.sh),
#     in a throwaway repository: a new tag with the old sha256 fails without
#     a download; a new tag and sha256 pass only when the archive at the
#     tag's address has that sha256; the archive is never unpacked.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SECTION="$ROOT/build_files/65-game-devices"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=build_files/00-common.sh
. "$ROOT/build_files/00-common.sh"
# shellcheck source=build_files/65-game-devices/game-devices-udev.sh
. "$SECTION/game-devices-udev.sh"
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 8 || true; fails=$((fails+1)); fi
}

# The archive, as Codeberg serves a tag: one top folder, src/ and LICENSE.
archive() {  # archive <name> [extra command run in the tree before packing]
  rm -rf "${T:?}/tree"; mkdir -p "$T/tree/game-devices-udev/src"
  printf 'MIT License\n' > "$T/tree/game-devices-udev/LICENSE"
  printf '# readme\n' > "$T/tree/game-devices-udev/README.md"
  printf 'ACTION!="remove", KERNEL=="hidraw*", ATTRS{idVendor}=="28de", MODE="0660", TAG+="uaccess"\n' > "$T/tree/game-devices-udev/src/valve-gdu.rules"
  printf 'ACTION!="remove", KERNEL=="hidraw*", ATTRS{idVendor}=="054c", MODE="0660", TAG+="uaccess"\n' > "$T/tree/game-devices-udev/src/sony-gdu.rules"
  printf 'ACTION!="remove", KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", OPTIONS+="static_node=uinput"\n' > "$T/tree/game-devices-udev/src/uinput-dev-early-creation.rules"
  if [[ -n "${2:-}" ]]; then ( cd "$T/tree/game-devices-udev" && eval "$2" ); fi
  tar -czf "$T/$1.tar.gz" -C "$T/tree" game-devices-udev
}
# The image before the step: the package's copy of an older tag, its folder,
# steam-devices' file and a rule of another package at the same priority.
image() {
  rm -rf "${T:?}/root"; mkdir -p "$T/root/usr/lib/udev/rules.d" "$T/root/usr/share/ublue-os/game-devices-udev"
  local f
  for f in 71-valve-controllers.rules 71-valve-vr.rules 71-sony-controllers.rules 71-uinput-dev-early-creation.rules; do
    printf '# 0.23\n' > "$T/root/usr/lib/udev/rules.d/$f"
    printf '# 0.23\n' > "$T/root/usr/share/ublue-os/game-devices-udev/$f"
  done
  printf '# readme\n' > "$T/root/usr/share/ublue-os/game-devices-udev/README.md"
  printf '# steam-devices\n' > "$T/root/usr/lib/udev/rules.d/60-steam-input.rules"
  printf '# systemd\n' > "$T/root/usr/lib/udev/rules.d/71-seat.rules"
  printf '# ublue\n' > "$T/root/usr/lib/udev/rules.d/50-framework16.rules"
}
# curl -o FILE URL: the archive named in $FAKE_ARCHIVE. udevadm: logged,
# and it fails when $FAKE_VERIFY_RC says so.
curl() {
  local out="" url=""
  while (( $# )); do
    case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac
    shift
  done
  echo "$url" >> "$T/calls"
  cp "$T/$FAKE_ARCHIVE.tar.gz" "$out"
}
udevadm() { echo "udevadm $*" >> "$T/calls"; return "${FAKE_VERIFY_RC:-0}"; }
run() {  # run <archive> <pinned sha256>: the step on a fresh image, rc in RC
  image; : > "$T/calls"; RC=0
  FAKE_ARCHIVE="$1" game_devices_udev_install 9.9 "$2" "$T/root" > "$T/out" 2>&1 || RC=$?
}
sha() { sha256sum "$T/$1.tar.gz" | cut -d' ' -f1; }
rules() { find "$T/root/usr/lib/udev/rules.d" -mindepth 1 -printf '%f\n' | LC_ALL=C sort | tr '\n' ' '; }

archive good
run good "$(sha good)"
check "the pinned archive installs (rc $RC)" [ "$RC" = 0 ]
check "  from the tag's address on Codeberg" grep -qx 'https://codeberg.org/fabiscafe/game-devices-udev/archive/9.9.tar.gz' "$T/calls"
check "  its rules at priority 71, the older copy gone, the others untouched" \
  [ "$(rules)" = "50-framework16.rules 60-steam-input.rules 71-seat.rules 71-sony-gdu.rules 71-uinput-dev-early-creation.rules 71-valve-gdu.rules " ]
check "  the uinput rule is the tag's, not the older one" grep -q 'static_node=uinput' "$T/root/usr/lib/udev/rules.d/71-uinput-dev-early-creation.rules"
check "  the folder of the older tag is gone too" [ ! -e "$T/root/usr/share/ublue-os/game-devices-udev" ]
check "  the licence is in the image" grep -q 'MIT License' "$T/root/usr/share/licenses/game-devices-udev/LICENSE"
check "  rules are plain files, 0644" [ "$(stat -c %a "$T/root/usr/lib/udev/rules.d/71-valve-gdu.rules")" = 644 ]
check "  udevadm verified the three files it installed" \
  bash -c 'l="$(grep "^udevadm verify " "$1")" && [ "$(grep -o "71-[a-z_-]*\.rules" <<<"$l" | wc -l)" = 3 ]' _ "$T/calls"

archive other 'printf "# one more line\n" >> src/valve-gdu.rules'
run other "$(sha good)"
check "an archive that is not the pinned one stops the step (rc $RC)" [ "$RC" != 0 ]
check "  and says which sha256 it got" grep -q "not the one pinned (sha256 $(sha other), expected $(sha good))" "$T/out"
check "  with nothing installed and the older copy still there" \
  [ "$(rules)" = "50-framework16.rules 60-steam-input.rules 71-seat.rules 71-sony-controllers.rules 71-uinput-dev-early-creation.rules 71-valve-controllers.rules 71-valve-vr.rules " ]

# The package stops shipping its folder but keeps the files, or moves to a
# newer tag that still has a maker this one dropped.
image_then() { image; "$@"; : > "$T/calls"; RC=0; FAKE_ARCHIVE=good game_devices_udev_install 9.9 "$(sha good)" "$T/root" > "$T/out" 2>&1 || RC=$?; }
stale_is() { [ "$RC" != 0 ] && grep -q "older copy of its rules is still in the image: $1\$" "$T/out"; }
D=/usr/lib/udev/rules.d
image_then rm -rf "$T/root/usr/share/ublue-os/game-devices-udev"
check "an older copy the package no longer lists stops the step, every file named (rc $RC)" \
  stale_is "$D/71-sony-controllers.rules $D/71-valve-controllers.rules $D/71-valve-vr.rules"
image_then touch "$T/root$D/71-atari-gdu.rules"
check "a -gdu file this tag does not have stops the step (rc $RC)" stale_is "$D/71-atari-gdu.rules"
# The same copies where upstream's own priority is not the packager's.
image_then touch "$T/root$D/60-valve-controllers.rules"
check "an older copy at another priority stops the step (rc $RC)" stale_is "$D/60-valve-controllers.rules"
image_then touch "$T/root$D/70-sony-gdu.rules"
check "a copy of this tag's file at another priority stops the step (rc $RC)" stale_is "$D/70-sony-gdu.rules"
image_then touch "$T/root$D/99-uinput-dev-early-creation.rules"
check "a copy of the uinput rule at another priority stops the step (rc $RC)" stale_is "$D/99-uinput-dev-early-creation.rules"
image_then install -D /dev/null "$T/root/etc/udev/rules.d/71-valve-gdu.rules"
check "a file in /etc that would take the place of an installed rule stops the step (rc $RC)" stale_is "/etc/udev/rules.d/71-valve-gdu.rules"
# Other projects' rules for the same makers are not copies.
image_then touch "$T/root$D/60-steam-vr.rules" "$T/root$D/60-valve.rules" "$T/root$D/50-sony-controller.rules"
check "rules of another project with a maker's name in them are left alone (rc $RC)" \
  bash -c '[ "$1" = 0 ] && [ -e "$2/60-steam-vr.rules" ] && [ -e "$2/60-valve.rules" ] && [ -e "$2/50-sony-controller.rules" ]' _ "$RC" "$T/root$D"

FAKE_VERIFY_RC=1 run good "$(sha good)"
check "rules udevadm verify refuses stop the step (rc $RC)" bash -c '[ "$1" != 0 ] && grep -q "udevadm verify refuses the rules" "$2"' _ "$RC" "$T/out"

# A link to a plain rules file of the same archive: it exists and reads as
# a file wherever the test runs, so only the check for links can refuse it.
archive link 'ln -s valve-gdu.rules src/evil-gdu.rules'
run link "$(sha link)"
check "a rule file that is a link is refused, plain name and plain target (rc $RC)" \
  bash -c '[ "$1" != 0 ] && grep -q "evil-gdu.rules is not a plain rules file" "$2"' _ "$RC" "$T/out"
check "  with nothing installed" bash -c '! ls "$1" | grep -q gdu' _ "$T/root$D"
# A plain file whose name is not a rule file's: only the check of the name refuses it.
archive name 'printf "# x\n" > "src/Bad Name.rules"'
run name "$(sha name)"
check "a plain rule file with a strange name is refused (rc $RC)" \
  bash -c '[ "$1" != 0 ] && grep -q "Bad Name.rules is not a plain rules file" "$2"' _ "$RC" "$T/out"
check "  with nothing installed" bash -c '! ls "$1" | grep -qE "gdu|Bad"' _ "$T/root$D"
archive nolicense 'rm LICENSE'
run nolicense "$(sha nolicense)"
check "an archive without its licence is refused (rc $RC)" bash -c '[ "$1" != 0 ] && grep -q "no LICENSE in the archive" "$2"' _ "$RC" "$T/out"

# The step itself, Renovate and the SBOM.
INSTALL="$SECTION/install.sh"
check "install.sh pins a version and a sha256 and installs exactly those" \
  bash -c 'grep -qE "^GAME_DEVICES_UDEV_VERSION=[0-9]+\.[0-9]+(\.[0-9]+)?$" "$1" && grep -qE "^GAME_DEVICES_UDEV_SHA256=[0-9a-f]{64}$" "$1" &&
           grep -qx "game_devices_udev_install \"\$GAME_DEVICES_UDEV_VERSION\" \"\$GAME_DEVICES_UDEV_SHA256\"" "$1"' _ "$INSTALL"
check "install.sh is run by the build (executable, numbered)" bash -c '[ -x "$1" ] && [[ "$1" == */[1-9][0-9]-*/install.sh ]]' _ "$INSTALL"
check "install.sh records the component for the SBOM" grep -q 'python3 /ctx/sbom-component.py --name game-devices-udev' "$INSTALL"
check "the published SBOM must carry it: on the list the workflows require (tests/sbom-components.test.sh runs them)" \
  grep -qx 'game-devices-udev' "$ROOT/build_files/sbom-required-components.txt"
check "Renovate reads the version from install.sh, on Codeberg" python3 -I -c '
import re, sys
conf = open(sys.argv[1], encoding="utf-8").read()
step = open(sys.argv[2], encoding="utf-8").read()
block = next((b for b in conf.split("customType:") if "fabiscafe/game-devices-udev" in b), "")
pattern = re.search(r"matchStrings: \[\s*\x27(.+?)\x27", block, re.S)
# JSON5 doubles the backslashes; the named group of Renovate is (?P<name>...) here.
found = pattern and re.search(pattern.group(1).replace("\\\\", "\\").replace("(?<", "(?P<"), step)
sys.exit(not (found and found.group("currentValue") and "forgejo-tags" in block and "https://codeberg.org" in block
              and "65-game-devices/install" in block))
' "$ROOT/.github/renovate.json5" "$INSTALL"

# --- the pull request check of the pin ---------------------------------------------
# A repository with the step, the functions and the check, as in the tree;
# a curl on PATH that serves $FAKE_ARCHIVE and logs the address, and a tar
# that only says it was called.
PIN_REPO="$T/pin"; mkdir -p "$PIN_REPO/build_files/65-game-devices" "$PIN_REPO/.github/scripts" "$T/pinbin"
cp "$ROOT/build_files/00-common.sh" "$PIN_REPO/build_files/"
cp "$SECTION/game-devices-udev.sh" "$PIN_REPO/build_files/65-game-devices/"
cp "$ROOT/.github/scripts/game-devices-pin.sh" "$PIN_REPO/.github/scripts/"
cat > "$T/pinbin/curl" <<'SH'
#!/usr/bin/env bash
out="" url=""
while (( $# )); do
  case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac
  shift
done
echo "$url" >> "$PIN_CALLS"
[[ -n "${FAKE_ARCHIVE:-}" ]] || exit 22
cp "$FAKE_ARCHIVE" "$out"
SH
# tar logs to a file no pin_check empties: the last check reads every run.
printf '#!/bin/sh\necho "tar $*" >> "$TAR_CALLS"\nexit 1\n' > "$T/pinbin/tar"
chmod +x "$T/pinbin/curl" "$T/pinbin/tar"
pgit() { git -C "$PIN_REPO" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
pgit init -q
pgit add -A; pgit commit -qm "no step yet"
NO_STEP="$(pgit rev-parse HEAD)"
pinned() {  # pinned VERSION SHA256: a commit with that pin, its id on stdout
  printf '#!/usr/bin/env bash\nGAME_DEVICES_UDEV_VERSION=%s\nGAME_DEVICES_UDEV_SHA256=%s\n' "$1" "$2" > "$PIN_REPO/build_files/65-game-devices/install.sh"
  pgit add -A; pgit commit -qm "pin $1" --allow-empty; pgit rev-parse HEAD
}
pin_check() {  # pin_check BASE HEAD [archive name]: rc in RC, output in $T/out, addresses in $T/pincalls
  : > "$T/pincalls"; RC=0
  PIN_CALLS="$T/pincalls" TAR_CALLS="$T/tarcalls" FAKE_ARCHIVE="${3:+$T/$3.tar.gz}" PATH="$T/pinbin:$PATH" \
    bash "$PIN_REPO/.github/scripts/game-devices-pin.sh" "$1" "$2" > "$T/out" 2>&1 || RC=$?
}
OLD="$(pinned 9.9 "$(sha good)")"
SAME="$(pinned 9.9 "$(sha good)")"
TAG_ONLY="$(pinned 9.10 "$(sha good)")"
BOTH="$(pinned 9.10 "$(sha other)")"
SHA_ONLY="$(pinned 9.9 "$(sha other)")"

pin_check "$OLD" "$SAME" good
check "pin check: the base's pin passes, with no download (rc $RC)" bash -c '[ "$1" = 0 ] && [ ! -s "$2" ]' _ "$RC" "$T/pincalls"
# Renovate's pull request: the version line alone. The address would even
# serve the old bytes here, so only the rule about the pair can refuse it.
pin_check "$OLD" "$TAG_ONLY" good
check "pin check: a new tag with the old sha256 fails (rc $RC)" \
  bash -c '[ "$1" = 1 ] && grep -q "moves from 9.9 to 9.10 with the sha256 of 9.9" "$2"' _ "$RC" "$T/out"
check "  without a download" [ ! -s "$T/pincalls" ]
pin_check "$OLD" "$BOTH" other
check "pin check: a new tag and its sha256 pass when the archive at the tag has it (rc $RC)" \
  bash -c '[ "$1" = 0 ] && [ "$(cat "$2")" = https://codeberg.org/fabiscafe/game-devices-udev/archive/9.10.tar.gz ]' _ "$RC" "$T/pincalls"
pin_check "$OLD" "$BOTH" good
check "pin check: a new tag with a sha256 that is not the archive's fails (rc $RC)" \
  bash -c '[ "$1" = 1 ] && grep -q "not the one pinned (sha256 $3, expected $4)" "$2"' _ "$RC" "$T/out" "$(sha good)" "$(sha other)"
pin_check "$OLD" "$BOTH"
check "pin check: an archive that cannot be downloaded fails (rc $RC)" bash -c '[ "$1" = 1 ] && grep -q "could not be downloaded" "$2"' _ "$RC" "$T/out"
pin_check "$OLD" "$SHA_ONLY" good
check "pin check: a sha256 changed alone is compared with the archive too (rc $RC)" [ "$RC" = 1 ]
pin_check "$NO_STEP" "$OLD" good
check "pin check: a first pin, with no base to compare, is compared with the archive (rc $RC)" bash -c '[ "$1" = 0 ] && [ -s "$2" ]' _ "$RC" "$T/pincalls"
pin_check "$NO_STEP" "$OLD" other
check "  and fails when it is not the archive's (rc $RC)" [ "$RC" = 1 ]
pin_check "$NO_STEP" "$NO_STEP" good
check "pin check: a tree without the step has nothing to check (rc $RC)" [ "$RC" = 0 ]
check "pin check: the archive was never unpacked, in any run above" [ ! -s "$T/tarcalls" ]
check "lint.yml runs the pin check on pull requests, against the base" \
  grep -q 'bash .github/scripts/game-devices-pin.sh "\$BASE"' "$ROOT/.github/workflows/lint.yml"

[ "$fails" = 0 ] && echo "game-devices-udev: all checks passed" || { echo "game-devices-udev: $fails check(s) failed"; exit 1; }
