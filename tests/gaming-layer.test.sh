#!/usr/bin/env bash
# The native gaming layer's list (build_files/60-ujust-services/
# gaming-native-packages.txt) and the helper that layers it
# (/usr/libexec/lucciola/feature gaming-native), on a fake rpm, rpm-ostree
# and flatpak:
#   - the list: package names, none twice; a library in two builds is
#     name.x86_64 and name.i686, never a plain name beside name.i686 (dnf and
#     rpm-ostree then install the i686 build alone, 2026-12-14); steam first,
#     since the helper takes the first package for the variant itself;
#   - status: the helpers the Flatpak variant layers too are not this
#     variant; a machine that layered the list before it grew is partial and
#     told that Install adds the rest; installed and pending as before;
#   - install layers the list as it is written; remove takes the list's
#     requests and the spellings the helper declares as the list's former
#     ones (vkBasalt), and leaves every other request, a plain libFAudio the
#     person asked for included;
#   - a list that is missing, empty or only comments, or has a line that is
#     not a package name: status says unavailable (not installed), install
#     and remove refuse before they run anything, Flatpaks included;
#   - the validator reads the list through the helper, with none of its own;
#   - input-remapper's service has its line in the image's preset, and the
#     window, the password prompt, the recipe and the changelog say that the
#     layer brings a service that runs as root.
# install and remove run as root in a user namespace (unshare -r) or with
# passwordless sudo. Where there is neither they are skipped, except with
# GAMING_LAYER_ROOT_REQUIRED=1 (lint.yml), where that is a failure.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIST="$ROOT/build_files/60-ujust-services/gaming-native-packages.txt"
FEATURE="$ROOT/build_files/system_files/usr/libexec/lucciola/feature"
PRESET="$ROOT/build_files/system_files/usr/lib/systemd/system-preset/50-lucciola-layers.preset"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 8 || true; fails=$((fails+1)); fi
}
entries() { grep -vE '^[[:space:]]*(#|$)' "$1"; }

# --- the list -------------------------------------------------------------------
# What is wrong with a list's entries (stdin), one line each.
list_problems() {
  awk '
    { e[++n] = $0; seen[$0]++ }
    END {
      for (i = 1; i <= n; i++) {
        p = e[i]
        if (p !~ /^[A-Za-z0-9][A-Za-z0-9+_.-]*$/) print p ": not a package name"
        if (seen[p] > 1 && !told[p]++) print p ": listed twice"
        if (p ~ /\.i686$/) {
          b = substr(p, 1, length(p) - 5)
          if (!((b ".x86_64") in seen)) print p ": no " b ".x86_64 line"
          if (b in seen) print b ": a plain name beside " p
        }
        if (p ~ /\.x86_64$/) {
          b = substr(p, 1, length(p) - 7)
          if (!((b ".i686") in seen)) print p ": no " b ".i686 line (a 64-bit package alone is its plain name)"
        }
      }
    }'
}
problems() { printf '%s\n' "$@" | list_problems | tr '\n' '|'; }
check "the check: a whole pair and plain names pass" \
  [ "$(problems steam vkBasalt.x86_64 vkBasalt.i686 containerd.io)" = "" ]
check "the check: a plain name beside name.i686 is refused" \
  [ "$(problems libFAudio libFAudio.i686)" = "libFAudio.i686: no libFAudio.x86_64 line|libFAudio: a plain name beside libFAudio.i686|" ]
check "the check: half a pair, a doubled line and two packages on a line are refused" \
  [ "$(problems vkBasalt.x86_64 steam steam "lutris wine")" = "vkBasalt.x86_64: no vkBasalt.i686 line (a 64-bit package alone is its plain name)|steam: listed twice|lutris wine: not a package name|" ]
entries "$LIST" | list_problems > "$T/out"
check "the shipped list: names, none twice, the two-build libraries as whole pairs" [ ! -s "$T/out" ]
mapfile -t PKGS < <(entries "$LIST")
mapfile -t HELPERS < <(sed -nE 's/^GAMING_RPMS=\((.*)\)$/\1/p' "$FEATURE" | tr ' ' '\n')
check "the shipped list starts with steam, which the Flatpak variant does not layer" \
  bash -c '[ "$1" = steam ] && [[ " $2 " != *" steam "* ]] && [ -n "$2" ]' _ "${PKGS[0]}" "${HELPERS[*]}"
for p in vkBasalt.i686 libFAudio.x86_64 libFAudio.i686 winetricks input-remapper; do
  check "the shipped list carries $p" bash -c 'grep -qx -- "$1" <<<"$2"' _ "$p" "$(printf '%s\n' "${PKGS[@]}")"
done
check "the shipped list does not bring a second OBS Studio (the hook's weak dependency)" \
  bash -c '! grep -q "^obs-studio" <<<"$1"' _ "$(printf '%s\n' "${PKGS[@]}")"

# --- the helper -----------------------------------------------------------------
mkdir -p "$T/bin"
# rpm -q NAME[.ARCH]: installed when $FAKE_INSTALLED (name.arch words) has it.
cat > "$T/bin/rpm" <<'STUB'
#!/bin/sh
[ "$1" = "-q" ] || exit 2
for t in $FAKE_INSTALLED; do
  case "$2" in "$t"|"${t%.*}") exit 0 ;; esac
done
exit 1
STUB
# rpm-ostree status --json from $FAKE_DEPLOY; anything else is logged.
cat > "$T/bin/rpm-ostree" <<'STUB'
#!/bin/sh
if [ "$1 $2" = "status --json" ]; then echo status >> "$FAKE_DEPLOY.reads"; cat "$FAKE_DEPLOY"; exit 0; fi
echo "rpm-ostree $*" >> "$FAKE_LOG"
STUB
# flatpak: no app installed; installs and removals are logged.
cat > "$T/bin/flatpak" <<'STUB'
#!/bin/sh
[ "$1" = info ] && exit 1
echo "flatpak $*" >> "$FAKE_LOG"
STUB
chmod +x "$T/bin/rpm" "$T/bin/rpm-ostree" "$T/bin/flatpak"
deploy() {  # deploy [requested packages...]
  python3 -I -c 'import json, sys; json.dump({"deployments": [{"requested-packages": sys.argv[1:]}]}, sys.stdout)' "$@" > "$T/deploy.json"
}
feature() {  # feature <verb> ; sets RC and OUT, as root when AS_ROOT is set
  RC=0; : > "$T/log"
  # shellcheck disable=SC2086  # AS_ROOT is a command and its option, or nothing
  OUT="$(${AS_ROOT:-} env -i PATH="$T/bin:/usr/bin:/bin" FAKE_DEPLOY="$T/deploy.json" \
    FAKE_INSTALLED="${INSTALLED:-}" FAKE_LOG="$T/log" LUCCIOLA_GAMING_NATIVE_LIST="${USE_LIST:-$LIST}" \
    bash "$FEATURE" gaming-native "$@" 2>&1)" || RC=$?
  printf '%s\n' "$OUT" > "$T/out"
}
state_is() { grep -qx "state=$1" <<<"$OUT"; }
# The list as rpm would have it installed: a plain name is its x86_64 build.
ALL=""
for p in "${PKGS[@]}"; do case "$p" in *.x86_64|*.i686) ALL+=" $p" ;; *) ALL+=" $p.x86_64" ;; esac; done
SHARED="gamescope.x86_64 mangohud.x86_64 goverlay.x86_64 vkBasalt.x86_64"
BEFORE="steam.x86_64 lutris.x86_64 RetroArch.x86_64 $SHARED"

deploy
INSTALLED="" feature status;        check "status: nothing there, absent" state_is absent
INSTALLED="$SHARED" feature status; check "status: the Flatpak variant's helpers alone are not this variant" state_is absent
INSTALLED="$ALL" feature status;    check "status: the whole list, installed" state_is installed
INSTALLED="$BEFORE" feature status
check "status: the list as it was before it grew, partial, and Install adds the rest" \
  bash -c 'grep -qx state=partial <<<"$1" && grep -q "^detail=.*Install adds them" <<<"$1"' _ "$OUT"
deploy "${PKGS[@]}"
INSTALLED="" feature status;        check "status: the whole list requested, pending" state_is pending
deploy steam
INSTALLED="" feature status;        check "status: steam requested without the rest, partial" state_is partial
# What was requested is read once per run, and asked of it in the shell
# that keeps it: until 2026-12-16 every package was a `requested | grep -q`
# pipeline that read rpm-ostree again, and under pipefail a grep that
# matched early could fail it with SIGPIPE (Partial with the whole list
# requested, packages left behind by Remove; 72 of 80 parallel runs).
deploy "${PKGS[@]}"; rm -f "$T/deploy.json.reads"
INSTALLED="" feature status
check "status reads rpm-ostree's requests once per run, not once per package" \
  bash -c '[ "$(wc -l < "$1")" = 1 ]' _ "$T/deploy.json.reads"
# More requests than a pipe holds (64 KiB), the list's first: a pipe into
# grep -q fails every time here, since grep leaves at the match while the
# writer is still blocked on the rest. A here-string has no writer to kill.
mapfile -t PAD < <(seq -f 'pad-package-%05g' 1 6000)
deploy "${PKGS[@]}" "${PAD[@]}"
INSTALLED="" feature status
check "status: the whole list requested among 6000 other requests, still pending" state_is pending

check "packages prints the list, one name per line" \
  bash -c 'out="$(LUCCIOLA_GAMING_NATIVE_LIST="$1" bash "$2" gaming-native packages)" && [ "$out" = "$3" ]' _ "$LIST" "$FEATURE" "$(printf '%s\n' "${PKGS[@]}")"

# The spellings the list used before, which Remove takes with the list.
mapfile -t FORMER < <(sed -nE 's/^GAMING_NATIVE_FORMER_REQUESTS=\((.*)\)$/\1/p' "$FEATURE" | tr ' ' '\n')
check "the helper declares the list's former spellings: vkBasalt, and nothing else" [ "${FORMER[*]}" = vkBasalt ]
former_on_list() {  # each is the plain name of a name.x86_64 line, and not a line itself
  local f lines
  lines="$(printf '%s\n' "${PKGS[@]}")"
  for f in "${FORMER[@]}"; do
    grep -qx -- "$f.x86_64" <<<"$lines" || { echo "$f: no $f.x86_64 line" > "$T/out"; return 1; }
    ! grep -qx -- "$f" <<<"$lines" || { echo "$f is a line of the list" > "$T/out"; return 1; }
  done
}
check "  each one the plain name of a name.x86_64 line of the list" former_on_list

# A list the helper cannot use. Status needs no root: asked before anything.
printf '' > "$T/empty.txt"
printf '# only\n\n   # comments\n' > "$T/comments.txt"
printf 'steam\nlutris wine\n' > "$T/two-on-a-line.txt"
deploy steam lutris
for bad in "$T/absent.txt" "$T/empty.txt" "$T/comments.txt" "$T/two-on-a-line.txt"; do
  what="${bad##*/}"; what="${what%.txt}"
  INSTALLED="steam.x86_64" USE_LIST="$bad" feature status
  check "status, list $what: unavailable with the reason, exit 0 (rc $RC)" \
    bash -c '[ "$1" = 0 ] && grep -qx state=unavailable <<<"$2" && grep -q "^detail=.*${3##*/}" <<<"$2" && ! grep -q "state=installed" <<<"$2"' _ "$RC" "$OUT" "$bad"
  LUCCIOLA_GAMING_NATIVE_LIST="$bad" bash "$FEATURE" gaming-native packages > "$T/out" 2>&1 && RC=0 || RC=$?
  check "packages, list $what: refused (rc $RC), nothing on stdout" bash -c '[ "$1" != 0 ] && ! grep -qv "^feature: " "$2"' _ "$RC" "$T/out"
done
OUT_ALL="$(env -i PATH="$T/bin:/usr/bin:/bin" FAKE_DEPLOY="$T/deploy.json" FAKE_INSTALLED="" FAKE_LOG="$T/log" \
  LUCCIOLA_GAMING_NATIVE_LIST="$T/empty.txt" bash "$FEATURE" all status 2>/dev/null | grep -A1 -x '\[gaming-native\]' | tail -n1 || true)"
check "all status with an empty list still answers for every feature, gaming-native unavailable" [ "$OUT_ALL" = "state=unavailable" ]

if unshare -r true 2>/dev/null; then AS_ROOT="unshare -r"
elif sudo -n true 2>/dev/null; then AS_ROOT="sudo -n"
else AS_ROOT=""
fi
if [[ -z "$AS_ROOT" ]]; then
  if [[ "${GAMING_LAYER_ROOT_REQUIRED:-}" == 1 ]]; then
    check "install and remove can run as root here (GAMING_LAYER_ROOT_REQUIRED=1)" false
  else
    echo "skip install and remove: no user namespace and no passwordless sudo here"
  fi
else
  uninstalled() { grep "^rpm-ostree uninstall " "$T/log" | tr " " "\n" | tail -n +3 | LC_ALL=C sort | tr "\n" " "; }
  deploy
  INSTALLED="" feature install
  check "install layers the list as it is written, name.arch included (rc $RC)" \
    bash -c '[ "$1" = 0 ] && [ "$(head -n1 "$2")" = "rpm-ostree install --idempotent $3" ]' _ "$RC" "$T/log" "${PKGS[*]}"
  for broken in 'not json' '{"deployments":[{}]}' '{"deployments":[{"requested-packages":"steam"}]}'; do
    echo "$broken" > "$T/deploy.json"
    INSTALLED="$BEFORE" feature remove
    check "remove stops before touching RPMs or Flatpaks if status is invalid" \
      bash -c '[ "$1" != 0 ] && [ ! -s "$2" ] && grep -q "nothing removed" <<<"$3"' _ "$RC" "$T/log" "$OUT"
  done
  # A machine layered with the list of 2026-12-13 and one package by hand.
  deploy steam lutris RetroArch gamescope vkBasalt mangohud goverlay zsh
  INSTALLED="$BEFORE" feature remove
  check "remove takes what is layered, the plain vkBasalt of the older list too (rc $RC)" \
    bash -c '[ "$1" = 0 ] && [ "$2" = "RetroArch gamescope goverlay lutris mangohud steam vkBasalt " ]' _ "$RC" "$(uninstalled)"
  check "  and nothing the person layered themselves" bash -c '! grep -q zsh "$1"' _ "$T/log"
  # Today's list, layered, and a plain libFAudio the person asked for by
  # hand: only vkBasalt was ever the list's request under a plain name.
  deploy "${PKGS[@]}" libFAudio zsh
  INSTALLED="$ALL" feature remove
  check "remove takes today's list as it is written (rc $RC)" \
    bash -c '[ "$1" = 0 ] && [ "$2" = "$3" ]' _ "$RC" "$(uninstalled)" "$(printf '%s\n' "${PKGS[@]}" | LC_ALL=C sort | tr '\n' ' ')"
  check "  and leaves a plain libFAudio the person requested, as it leaves zsh" \
    bash -c '! grep -qE "^rpm-ostree uninstall .* (libFAudio|zsh)( |$)" "$1"' _ "$T/log"
  check "  the Flatpaks of the variant go with it" grep -q "^flatpak uninstall .*com.heroicgameslauncher.hgl" "$T/log"

  # A list the helper cannot use: nothing runs, not the Flatpak half either.
  deploy steam lutris RetroArch gamescope vkBasalt mangohud goverlay
  for bad in "$T/absent.txt" "$T/empty.txt" "$T/comments.txt" "$T/two-on-a-line.txt"; do
    what="${bad##*/}"; what="${what%.txt}"
    INSTALLED="$BEFORE" USE_LIST="$bad" feature remove
    check "remove, list $what: refused (rc $RC), no RPM and no Flatpak touched" \
      bash -c '[ "$1" != 0 ] && [ ! -s "$2" ] && grep -q "nothing removed" <<<"$3"' _ "$RC" "$T/log" "$OUT"
    INSTALLED="" USE_LIST="$bad" feature install
    check "install, list $what: refused (rc $RC), nothing layered and no Flatpak installed" \
      bash -c '[ "$1" != 0 ] && [ ! -s "$2" ] && grep -q "nothing installed" <<<"$3"' _ "$RC" "$T/log" "$OUT"
  done
fi

# --- the validator ----------------------------------------------------------------
VALIDATOR="$ROOT/build_files/40-spec-scripts/scripts/validate-margine-system"
check "the validator reads the native list through the helper, and has no list of its own to fall back on" \
  bash -c 'grep -q "native_out=\"\$(/usr/libexec/lucciola/feature gaming-native packages 2>&1)\"" "$1" &&
           ! grep -qE "native_rpms=\([^)]|native_list=" "$1" && grep -q "bad \"native gaming list unusable" "$1"' _ "$VALIDATOR"

# --- the service ------------------------------------------------------------------
check "input-remapper's daemon is enabled by the image's preset when the layer brings it" \
  grep -qx 'enable input-remapper.service' "$PRESET"
units_on_a_list() {  # a unit is named after its package: input-remapper.service
  local u
  for u in $(sed -nE 's/^enable (.*)\.(service|socket|timer)$/\1/p' "$PRESET"); do
    grep -qx -- "$u" "$ROOT"/build_files/60-ujust-services/*-packages.txt || { echo "$u is on no list" > "$T/out"; return 1; }
  done
}
check "  and the preset enables nothing but units of packages on an on-demand list" units_on_a_list
# What the layer turns on is said where a person agrees to it: the window's
# switch, the password prompt, the recipe, and the changelog.
GUI="$ROOT/build_files/system_files/usr/libexec/margine/system-gui"
POLICY="$ROOT/build_files/system_files/usr/share/polkit-1/actions/dev.lucciola.admin.policy"
JUST="$ROOT/build_files/60-custom.just"
check "the window's Native Variant switch says Input Remapper's service runs as root, uncut" \
  python3 -I -c '
import re, sys
src = open(sys.argv[1], encoding="utf-8").read()
native = re.search(r"\"native\": ((?:\s*\"[^\"]*\"\n?)+)", src)
text = "".join(re.findall(r"\"([^\"]*)\"", native.group(1))) if native else ""
sys.exit(not (re.search(r"Input Remapper, whose service runs as root from every start", text)
              and "option.set_subtitle_lines(0)" in src))' "$GUI"
check "the password prompt of the native install says so too" \
  python3 -I -c '
import sys, xml.etree.ElementTree as ET
action = next(a for a in ET.parse(sys.argv[1]).getroot().iter("action") if a.get("id") == "dev.lucciola.admin.gaming-native-on")
sys.exit("Input Remapper, whose service runs as root" not in action.findtext("message"))' "$POLICY"
recipe() { awk -v r="$1:" '$0 == r {on = 1; next} on && /^[^ #\[]/ {on = 0} on' "$JUST"; }
check "the recipe names the service and says it runs as root, before it asks" \
  bash -c 'grep -q "input-remapper.service" <<<"$1" && grep -q "runs as root from every boot" <<<"$1" &&
           [ "$(grep -n "runs as root" <<<"$1" | head -n1 | cut -d: -f1)" -lt "$(grep -n "read -rp" <<<"$1" | head -n1 | cut -d: -f1)" ]' _ "$(recipe lucciola-gaming-native)"
check "the remove recipe takes its package names from the helper, not from a copy" \
  bash -c 'grep -q "/usr/libexec/lucciola/feature gaming-native packages" <<<"$1" && ! grep -qE "lutris|winetricks|goverlay" <<<"$1"' _ "$(recipe lucciola-gaming-native-remove)"
check "the changelog says the layer brings a service that runs as root" \
  bash -c 'sed -n "/^## \[Unreleased\]/,/^## \[[0-9v]/p" "$1" | tr "\n" " " | tr -s " " | grep -qE "input-remapper\.service.{0,60}runs as root"' _ "$ROOT/CHANGELOG.md"

[ "$fails" = 0 ] && echo "gaming-layer: all checks passed" || { echo "gaming-layer: $fails check(s) failed"; exit 1; }
