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
#   - install layers the list as it is written; remove takes what is
#     layered, the plain spelling an older list left in the origin included;
#   - input-remapper's service has its line in the image's preset.
# install and remove run as root in a user namespace (unshare -r) or with
# passwordless sudo, and are skipped where there is neither.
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
if [ "$1 $2" = "status --json" ]; then cat "$FAKE_DEPLOY"; exit 0; fi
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
    FAKE_INSTALLED="${INSTALLED:-}" FAKE_LOG="$T/log" LUCCIOLA_GAMING_NATIVE_LIST="$LIST" \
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

if unshare -r true 2>/dev/null; then AS_ROOT="unshare -r"
elif sudo -n true 2>/dev/null; then AS_ROOT="sudo -n"
else AS_ROOT=""; echo "skip install and remove: no user namespace and no passwordless sudo here"
fi
if [[ -n "$AS_ROOT" ]]; then
  deploy
  INSTALLED="" feature install
  check "install layers the list as it is written, name.arch included (rc $RC)" \
    bash -c '[ "$1" = 0 ] && [ "$(head -n1 "$2")" = "rpm-ostree install --idempotent $3" ]' _ "$RC" "$T/log" "${PKGS[*]}"
  # A machine layered with the list of 2026-12-13 and one package by hand.
  deploy steam lutris RetroArch gamescope vkBasalt mangohud goverlay zsh
  INSTALLED="$BEFORE" feature remove
  check "remove takes what is layered, the plain vkBasalt of the older list too (rc $RC)" \
    bash -c '[ "$1" = 0 ] && [ "$(grep "^rpm-ostree uninstall " "$2" | tr " " "\n" | tail -n +3 | LC_ALL=C sort | tr "\n" " ")" = "RetroArch gamescope goverlay lutris mangohud steam vkBasalt " ]' _ "$RC" "$T/log"
  check "  and nothing the person layered themselves" bash -c '! grep -q zsh "$1"' _ "$T/log"
fi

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

[ "$fails" = 0 ] && echo "gaming-layer: all checks passed" || { echo "gaming-layer: $fails check(s) failed"; exit 1; }
