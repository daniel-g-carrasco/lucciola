#!/usr/bin/env bash
# Is the game-devices-udev pin of this pull request one somebody set, tag
# and sha256 together?
#
#   usage: game-devices-pin.sh <base-commit> [<head-commit>]   (default HEAD)
#   exit:  0 the pin is the base's, or it changed and the archive at the
#            tag's address has the pinned sha256
#          1 the tag moved and the sha256 stayed, or the archive is not the
#            pinned one, or it could not be downloaded
#
# The pin is GAME_DEVICES_UDEV_VERSION and GAME_DEVICES_UDEV_SHA256 in
# build_files/65-game-devices/install.sh. Renovate proposes a new tag by
# changing the first line only, and no pull request builds the image
# (build.yml runs on main): until 2026-12-14 such a pull request had every
# check green, and the first build of main after the merge stopped at the
# sha256. Here it fails before the merge, without the network: a new tag
# with the old sha256 is a pin nobody finished.
#
# When the pin did change whole, the archive is downloaded with the build's
# own function (game_devices_udev_fetch, which also compares the sha256)
# and thrown away. It is never unpacked and nothing in it runs: this says
# that the pinned bytes are what the tag's address serves today, not that
# anyone read the rules. Reading them is the reviewer's part (install.sh
# says what to look for).
#
# The functions come from the checkout, the two pins from git.
set -euo pipefail

BASE="${1:?usage: game-devices-pin.sh <base-commit> [<head-commit>]}"
HEAD="${2:-HEAD}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
STEP=build_files/65-game-devices/install.sh
# shellcheck source=build_files/00-common.sh
. "$ROOT/build_files/00-common.sh"
# shellcheck source=build_files/65-game-devices/game-devices-udev.sh
. "$ROOT/build_files/65-game-devices/game-devices-udev.sh"

# pin <commit> VERSION|SHA256: the value at that commit, empty when the
# commit has no such step.
pin() { { git -C "$ROOT" show "$1:$STEP" 2>/dev/null || true; } | sed -nE "s/^GAME_DEVICES_UDEV_$2=([0-9a-f.]+)\$/\\1/p" | head -n1; }

base_version="$(pin "$BASE" VERSION)"; base_sha="$(pin "$BASE" SHA256)"
version="$(pin "$HEAD" VERSION)";      sha="$(pin "$HEAD" SHA256)"

if [[ -z "$version$sha" ]] && ! git -C "$ROOT" cat-file -e "$HEAD:$STEP" 2>/dev/null; then
  echo "game-devices-udev: no step in this tree, nothing to check"; exit 0
fi
if [[ -z "$version" || ! "$sha" =~ ^[0-9a-f]{64}$ ]]; then
  echo "::error::$STEP does not pin a version and a sha256 (GAME_DEVICES_UDEV_VERSION, GAME_DEVICES_UDEV_SHA256)"; exit 1
fi
if [[ "$version" == "$base_version" && "$sha" == "$base_sha" ]]; then
  echo "game-devices-udev pin unchanged ($version)"; exit 0
fi
if [[ -n "$base_version" && "$version" != "$base_version" && "$sha" == "$base_sha" ]]; then
  echo "::error::game-devices-udev moves from $base_version to $version with the sha256 of $base_version: read the rules of tag $version, then set GAME_DEVICES_UDEV_SHA256 in $STEP (the file says what to read and how to get the sha256)"
  exit 1
fi

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
if ! game_devices_udev_fetch "$version" "$sha" "$T/archive"; then
  echo "::error::game-devices-udev $version: the archive at $(game_devices_udev_url "$version") could not be downloaded or is not the one $STEP pins"
  exit 1
fi
echo "game-devices-udev $version: the archive at the tag's address has the pinned sha256 ($sha)"
