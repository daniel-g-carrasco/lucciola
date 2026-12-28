#!/usr/bin/env bash
# The media libraries with every codec (build_files/custom-kernel/full-codecs.sh)
# on a fake dnf and rpm: a base that has them (Universal Blue's) is left alone,
# repository file included; on Fedora's own image negativo17 goes ahead of
# Fedora before anything is replaced, and the build stops when the replacement
# takes more than Fedora's reduced builds, or when dnf or rpm fails. The fake
# dnf installs and replaces only what it is asked to.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=build_files/00-common.sh
. "$ROOT/build_files/00-common.sh"
export NEGATIVO17_REPO="$T/negativo17.repo" CODEC_RETRY_PAUSE=0
# shellcheck source=build_files/custom-kernel/full-codecs.sh
. "$ROOT/build_files/custom-kernel/full-codecs.sh"
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/calls" "$T/out" 2>/dev/null; fails=$((fails+1)); fi
}

# The installed packages are the lines of $T/rpmdb; $T/replaced are the ones
# dnf took from negativo17.
rpm() {
  case "$*" in
    "-q "*)   grep -qxF -- "$2" "$T/rpmdb" ;;
    "-qa "*)  [[ "$(cat "$T/scenario")" != norpm ]] && cat "$T/rpmdb" ;;
    "--import "*) echo "rpm $*" >> "$T/calls"; [[ "$(cat "$T/scenario")" != noimport ]] ;;
    *)        echo "rpm $*" >> "$T/calls" ;;
  esac
}
dnf() {
  echo "dnf $*" >> "$T/calls"
  local scenario; scenario="$(cat "$T/scenario")"
  case "$*" in
    *config-manager*) [[ "$scenario" != nosetopt ]] ;;
    *distro-sync*)
      [[ "$scenario" != nosync ]] || return 1
      printf '%s\n' "$@" | grep -xF -f "$T/rpmdb" > "$T/replaced" ;;
    *" install "*)
      [[ "$scenario" != noinstall ]] || return 1
      # Fedora's reduced builds stand in the way of the full ones.
      [[ " $* " == *" --allowerasing "* ]] || return 1
      { grep -vE -- '-free$|^libheif-ffmpeg$' "$T/rpmdb"; printf '%s\n' "$@" | grep -vE '^(-|install$)'; } > "$T/new"
      if [[ "$scenario" == cascade:* ]]; then sed -i "/^${scenario#cascade:}\$/d" "$T/new"; fi
      mv "$T/new" "$T/rpmdb" ;;
  esac
}
# The key and the repository file, without the network.
retry_curl_strict() { echo "curl $1" >> "$T/calls"; }
verify_key_fpr() { echo "key $2" >> "$T/calls"; [[ "$(cat "$T/scenario")" != wrongkey ]]; }
trust_repo_file() { printf '[fedora-multimedia]\nenabled=1\n' > "$2"; }

run() {  # run <scenario> <function>, from a clean list of calls
  echo "$1" > "$T/scenario"; : > "$T/calls"; : > "$T/replaced"
  RC=0; "$2" > "$T/out" 2>&1 || RC=$?
}
# What Fedora's image has of these libraries, by name, and three packages of
# the desktop.
REDUCED=(libva libheif mesa-dri-drivers mesa-filesystem mesa-libEGL mesa-libGL mesa-libgbm mesa-vulkan-drivers intel-gmmlib)
fedora() { printf '%s\n' ffmpeg-free libavcodec-free libheif-ffmpeg "${REDUCED[@]}" nautilus gnome-shell libadwaita > "$T/rpmdb"; }
line() { grep -n -- "$1" "$T/calls" | head -n1 | cut -d: -f1; }

printf '%s\n' ffmpeg mesa-dri-drivers nautilus > "$T/rpmdb"
run ok full_codecs
check "a base with the full codecs: rc 0 ($RC), dnf never called" test "$RC" = 0 -a ! -s "$T/calls"
echo keep > "$NEGATIVO17_REPO"
run ok negativo17_repo
check "a base with the repository keeps its own file" test "$RC" = 0 -a ! -s "$T/calls" -a "$(cat "$NEGATIVO17_REPO")" = keep

rm -f "$NEGATIVO17_REPO"
run ok negativo17_repo
check "Fedora's image: the repository is added, key pinned" grep -qx "key $NEGATIVO17_FPR" "$T/calls"
check "and in rpm's keyring" grep -q '^rpm --import ' "$T/calls"
check "and stays off in the file rpm-ostree reads" grep -qx 'enabled=0' "$NEGATIVO17_REPO"
rm -f "$NEGATIVO17_REPO"
run wrongkey negativo17_repo
check "another key: refused ($RC), no repository file" test "$RC" != 0 -a ! -e "$NEGATIVO17_REPO"
run noimport negativo17_repo
check "rpm does not take the key: stops ($RC), no repository file" test "$RC" != 0 -a ! -e "$NEGATIVO17_REPO"

fedora; run ok full_codecs
check "Fedora's image: rc 0 ($RC), the full ffmpeg is in" test "$RC" = 0 -a "$(grep -cx ffmpeg "$T/rpmdb")" = 1
check "negativo17 goes ahead of Fedora before anything is replaced" \
  test "$(line 'setopt fedora-multimedia.enabled=1 fedora-multimedia.priority=90')" -lt "$(line distro-sync)"
check "every reduced library is replaced, from negativo17 alone" \
  test "$(sort "$T/replaced")" = "$(printf '%s\n' "${REDUCED[@]}" | sort)" -a "$(grep -c -- 'distro-sync .*--repo=fedora-multimedia ' "$T/calls")" = 1
check "libavcodec comes with it, and nothing of the desktop goes" \
  test "$(grep -cxE 'libavcodec|nautilus|gnome-shell|libadwaita' "$T/rpmdb")" = 4

for lost in nautilus gnome-shell libadwaita mesa-vulkan-drivers; do
  fedora; run "cascade:$lost" full_codecs
  check "the replacement took $lost: stops ($RC) and names it" bash -c "[ $RC != 0 ] && grep -q '$lost' '$T/out'"
done
fedora; run cascade:ffmpeg full_codecs
check "ffmpeg did not come: stops ($RC)" test "$RC" != 0
fedora; run norpm full_codecs
check "rpm cannot list the packages: stops ($RC), nothing replaced" bash -c "[ $RC != 0 ] && ! grep -q 'distro-sync' '$T/calls'"
fedora; run nosetopt full_codecs
check "negativo17 cannot go first: stops ($RC), nothing replaced" bash -c "[ $RC != 0 ] && ! grep -q 'distro-sync' '$T/calls'"
fedora; run nosync full_codecs
check "distro-sync fails: stops ($RC), nothing installed" bash -c "[ $RC != 0 ] && ! grep -q ' install ' '$T/calls'"
fedora; run noinstall full_codecs
check "the install fails: stops ($RC)" test "$RC" != 0

# The step that builds the image runs both, before it takes the last two
# plugin sets from that repository.
steps="$(grep -nE '^(negativo17_repo|full_codecs) \|\| exit 1$|exec dnf .* gstreamer1-plugins-bad' "$ROOT/build_files/custom-kernel/install.sh" | sed -E 's/^[0-9]+:(retry .*)?//' | cut -d' ' -f1 | tr '\n' ' ')"
check "custom-kernel/install.sh runs both first ($steps)" test "$steps" = "negativo17_repo full_codecs  "

[ "$fails" = 0 ] && echo "full-codecs: all checks passed" || { echo "full-codecs: $fails check(s) failed"; exit 1; }
