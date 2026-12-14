# shellcheck shell=bash
# game-devices-udev in the image, sourced by 65-game-devices/install.sh (the
# why is there) and tested by tests/game-devices-udev.test.sh with a fake
# curl and udevadm. Needs log and err from 00-common.sh.

# The address of a tag's archive.
game_devices_udev_url() {  # game_devices_udev_url VERSION
  printf 'https://codeberg.org/fabiscafe/game-devices-udev/archive/%s.tar.gz\n' "$1"
}

# The priority upstream's own build gives its rules (meson_options.txt,
# udev_priority): after 70-uaccess.rules, before 73-seat-late.rules, which
# is where a TAG+="uaccess" turns into an ACL for the person at the seat.
GAME_DEVICES_UDEV_PRIORITY=71

# Download the tag's archive, check it and put its rules in ROOT (the image;
# a throwaway folder in the test), in place of the copy ublue-os-udev-rules
# carries.
# The files it installed are left in GAME_DEVICES_UDEV_INSTALLED.
game_devices_udev_install() {  # game_devices_udev_install VERSION SHA256 [ROOT]
  local version="$1" sha256="$2" root="${3:-}"
  local rules="$root/usr/lib/udev/rules.d" base_copy="$root/usr/share/ublue-os/game-devices-udev"
  local tmp archive f name stem
  local -a sources=() stale=()
  tmp="$(mktemp -d)"
  archive="$tmp/game-devices-udev-$version.tar.gz"

  curl --fail --silent --show-error --location --retry 5 --retry-all-errors --retry-delay 15 \
    -o "$archive" "$(game_devices_udev_url "$version")" \
    || { err "game-devices-udev $version: the download failed"; return 1; }
  # The archive comes from the network and its rules decide who may open a
  # device: only the bytes that were read when the tag was pinned go in.
  echo "$sha256  $archive" | sha256sum -c - >/dev/null \
    || { err "game-devices-udev $version: the archive is not the one pinned (sha256 $(sha256sum "$archive" | cut -d' ' -f1), expected $sha256)"; return 1; }
  mkdir "$tmp/src"
  tar -xzf "$archive" -C "$tmp/src" --strip-components=1 --no-same-owner --no-same-permissions

  # Plain files with a plain name, nothing else: a rule file is read by
  # udev as root.
  for f in "$tmp"/src/src/*.rules; do
    name="${f##*/}"
    if [[ ! -f "$f" || -L "$f" || ! "$name" =~ ^[a-z0-9_-]+\.rules$ ]]; then
      err "game-devices-udev $version: $name is not a plain rules file"; return 1
    fi
    sources+=("$f")
  done
  [[ -f "$tmp/src/LICENSE" && ! -L "$tmp/src/LICENSE" ]] \
    || { err "game-devices-udev $version: no LICENSE in the archive"; return 1; }

  # The older copy goes first: ublue-os-udev-rules ships the rules of tag
  # 0.23 in rules.d and once more, with the README, in a folder of its own,
  # which is the list of what it installed. Two copies would be two answers
  # to "who may open this controller", the older one first.
  if [[ -d "$base_copy" ]]; then
    for f in "$base_copy"/*.rules; do
      [[ -e "$f" ]] || continue
      rm -f "$rules/${f##*/}"
    done
    rm -rf "$base_copy"
    log "game-devices-udev: removed the older copy of ublue-os-udev-rules"
  fi

  GAME_DEVICES_UDEV_INSTALLED=()
  for f in "${sources[@]}"; do
    name="$GAME_DEVICES_UDEV_PRIORITY-${f##*/}"
    install -Dm0644 "$f" "$rules/$name"
    GAME_DEVICES_UDEV_INSTALLED+=("$rules/$name")
  done
  install -Dm0644 "$tmp/src/LICENSE" "$root/usr/share/licenses/game-devices-udev/LICENSE"

  # One copy, whatever that package does next: no file of this priority
  # may carry one of these makers' names under another spelling (upstream's
  # were NN-<maker>-controllers.rules and NN-<maker>-vr.rules until 1.0,
  # NN-<maker>-gdu.rules since), and no -gdu file may be left from a tag
  # that had a maker this one dropped.
  for f in "$rules/$GAME_DEVICES_UDEV_PRIORITY"-*.rules; do
    [[ -e "$f" ]] || continue
    [[ " ${GAME_DEVICES_UDEV_INSTALLED[*]} " == *" $f "* ]] && continue
    name="${f##*/}"
    if [[ "$name" == *-gdu.rules ]]; then stale+=("$name"); continue; fi
    for stem in "${sources[@]}"; do
      stem="${stem##*/}"; stem="${stem%.rules}"; stem="${stem%-gdu}"
      case "$name" in
        "$GAME_DEVICES_UDEV_PRIORITY-$stem.rules"|"$GAME_DEVICES_UDEV_PRIORITY-$stem"-controllers.rules|"$GAME_DEVICES_UDEV_PRIORITY-$stem"-vr.rules)
          stale+=("$name") ;;
      esac
    done
  done
  if (( ${#stale[@]} )); then
    err "game-devices-udev $version: an older copy of its rules is still in $rules: ${stale[*]}"; return 1
  fi

  # udev skips a rule it cannot parse and says so only in the journal.
  udevadm verify --resolve-names=never --no-style "${GAME_DEVICES_UDEV_INSTALLED[@]}" >/dev/null \
    || { err "game-devices-udev $version: udevadm verify refuses the rules"; return 1; }

  rm -rf "$tmp"
  log "game-devices-udev $version: ${#GAME_DEVICES_UDEV_INSTALLED[@]} rule files in $rules"
}
