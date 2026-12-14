# shellcheck shell=bash
# game-devices-udev in the image, sourced by 65-game-devices/install.sh (the
# why is there) and by the pull request check of the pin
# (.github/scripts/game-devices-pin.sh), and tested by
# tests/game-devices-udev.test.sh with a fake curl and udevadm. Needs log
# and err from 00-common.sh.

# The address of a tag's archive.
game_devices_udev_url() {  # game_devices_udev_url VERSION
  printf 'https://codeberg.org/fabiscafe/game-devices-udev/archive/%s.tar.gz\n' "$1"
}

# The priority upstream's own build gives its rules (meson_options.txt,
# udev_priority): after 70-uaccess.rules, before 73-seat-late.rules, which
# is where a TAG+="uaccess" turns into an ACL for the person at the seat.
GAME_DEVICES_UDEV_PRIORITY=71

# Download the tag's archive to FILE and check that it is the pinned one.
# The one place that knows how: the build (below) and the pull request
# check both come here, so what a reviewer's check hashed is what the
# build will accept. Nothing is unpacked.
game_devices_udev_fetch() {  # game_devices_udev_fetch VERSION SHA256 FILE
  local version="$1" sha256="$2" archive="$3"
  curl --fail --silent --show-error --location --retry 5 --retry-all-errors --retry-delay 15 \
    -o "$archive" "$(game_devices_udev_url "$version")" \
    || { err "game-devices-udev $version: the download failed"; return 1; }
  # The archive comes from the network and its rules decide who may open a
  # device: only the bytes that were read when the tag was pinned go in.
  echo "$sha256  $archive" | sha256sum -c - >/dev/null \
    || { err "game-devices-udev $version: the archive is not the one pinned (sha256 $(sha256sum "$archive" | cut -d' ' -f1), expected $sha256)"; return 1; }
}

# Is NAME, a file of a rules.d folder, a copy of one of the tag's rule files
# (SOURCE...) under a name the project has used? Whatever its priority
# (the digits in front): upstream installs at 71, a packager may choose
# another. The names: SOURCE's own; any <maker>-gdu.rules, the spelling
# since 1.0, also for a maker this tag no longer has; <maker>-controllers
# and <maker>-vr, the spellings until 1.0, for the makers of this tag.
# A maker's bare name is not one of them: 60-nvidia.rules is the graphics
# driver's.
game_devices_udev_is_copy() {  # game_devices_udev_is_copy NAME SOURCE...
  local base="$1" src stem
  shift
  [[ "$base" =~ ^[0-9]+-(.+)$ ]] && base="${BASH_REMATCH[1]}"
  [[ "$base" == *-gdu.rules ]] && return 0
  for src in "$@"; do
    src="${src##*/}"
    [[ "$base" == "$src" ]] && return 0
    [[ "$src" == *-gdu.rules ]] || continue
    stem="${src%-gdu.rules}"
    [[ "$base" == "$stem-controllers.rules" || "$base" == "$stem-vr.rules" ]] && return 0
  done
  return 1
}

# Download the tag's archive, check it and put its rules in ROOT (the image;
# a throwaway folder in the test), in place of the copy ublue-os-udev-rules
# carries.
# The files it installed are left in GAME_DEVICES_UDEV_INSTALLED.
game_devices_udev_install() {  # game_devices_udev_install VERSION SHA256 [ROOT]
  local version="$1" sha256="$2" root="${3:-}"
  local rules="$root/usr/lib/udev/rules.d" base_copy="$root/usr/share/ublue-os/game-devices-udev"
  local tmp archive f name dir
  local -a sources=() stale=()
  tmp="$(mktemp -d)"
  archive="$tmp/game-devices-udev-$version.tar.gz"

  game_devices_udev_fetch "$version" "$sha256" "$archive" || return 1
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

  # One copy of the project's files, whatever that package does next: no
  # other file of the image's two rules.d folders (/usr/lib and /etc, where
  # a file of the same name would even take the place of the one above) may
  # be one of these under a name the project has used, at any priority
  # (game_devices_udev_is_copy). What this does not see: a copy under a name
  # of someone's own, a pre-1.0 file of a maker this tag dropped, and rules
  # of other projects for the same devices (steam-devices, Sunshine), which
  # stay on purpose.
  for dir in "$rules" "$root/etc/udev/rules.d"; do
    for f in "$dir"/*.rules; do
      [[ -e "$f" || -L "$f" ]] || continue
      [[ " ${GAME_DEVICES_UDEV_INSTALLED[*]} " == *" $f "* ]] && continue
      ! game_devices_udev_is_copy "${f##*/}" "${sources[@]}" || stale+=("${f#"$root"}")
    done
  done
  if (( ${#stale[@]} )); then
    err "game-devices-udev $version: an older copy of its rules is still in the image: ${stale[*]}"; return 1
  fi

  # udev skips a rule it cannot parse and says so only in the journal.
  udevadm verify --resolve-names=never --no-style "${GAME_DEVICES_UDEV_INSTALLED[@]}" >/dev/null \
    || { err "game-devices-udev $version: udevadm verify refuses the rules"; return 1; }

  rm -rf "$tmp"
  log "game-devices-udev $version: ${#GAME_DEVICES_UDEV_INSTALLED[@]} rule files in $rules"
}
