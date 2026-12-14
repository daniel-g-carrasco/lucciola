#!/usr/bin/env bash
# Lucciola image build — section: 65-game-devices
#
# Controllers, VR headsets and other game devices open for the person at
# the seat, for every install and not only for those with a gaming layer:
# a Flatpak Steam, RetroArch or a browser's Gamepad API reads a controller
# through /dev/hidraw* and /dev/uinput as much as the native Steam does.
#
# The rules are game-devices-udev (https://codeberg.org/fabiscafe/game-devices-udev,
# MIT, Fabian Bornschein), the set Bazzite installs as a package. Fedora
# does not package it. The image did carry it, inside Universal Blue's
# ublue-os-udev-rules (15-devstack), but at tag 0.23 of May 2024 (the 24
# files of that tag, byte for byte, checked on 2026-12-14): no 8BitDo
# Ultimate 2 or Pro 3, no Xbox Elite 2, no Switch 2 GameCube controller, no
# Thrustmaster sticks, no Bigscreen Beyond, and a PDP pad left
# world-writable (MODE="0666"; every rule is 0660 plus the seat's ACL
# since). So the image takes the rules from a pinned tag itself and drops
# that copy: game-devices-udev.sh, beside this file. The package's other
# rules (U2F keys, Framework input modules, Wooting, ...) stay.
#
# What a tag brings besides access, read at 1.1:
#   - valve: USB devices of Valve (28de) may wake the machine from sleep,
#     so that a Steam Controller's receiver can. Only with such a device
#     plugged in.
#   - nintendo: a Switch Pro Controller's motion sensor is kept away from
#     iio-sensor-proxy, which would otherwise rotate the screen with it.
#   - uinput-dev-early-creation: /dev/uinput exists, with the seat's ACL,
#     before the module is loaded. steam-devices (60-steam-input.rules) and
#     ublue-os-udev-rules (60-sunshine-ublue.rules) say the same; the three
#     agree.
#     No modules-load.d entry goes with it: the node is a static one
#     (modules.devname), and opening it loads the module.
# steam-devices, in the image from Fedora, stays: its two files cover
# Valve's own list and the two sets only ever add access (TAG+="uaccess",
# MODE="0660"), so a device named by both gets the same answer twice.
#
# To move the tag: set the version and the sha256 of the archive
# game_devices_udev_url prints (curl -L ... | sha256sum), read the tag's
# NEWS.md and the diff of src/ for anything that is not a uaccess rule (an
# ATTR{...}= or RUN+= line changes the machine, not just who may open a
# device), and plug a controller into a test boot. Renovate proposes new
# tags (.github/renovate.json5); the sha256 is set by hand, and the build
# stops at the check until it is.
set -euo pipefail
. /ctx/00-common.sh
. /ctx/65-game-devices/game-devices-udev.sh

GAME_DEVICES_UDEV_VERSION=1.1
GAME_DEVICES_UDEV_SHA256=56527bb4f6f33563c8879f0ba140a9baacf282bf6481b22737b04998dbe7f7af

log "Installing game-devices-udev ${GAME_DEVICES_UDEV_VERSION} (controller and VR udev rules)"
game_devices_udev_install "$GAME_DEVICES_UDEV_VERSION" "$GAME_DEVICES_UDEV_SHA256"

# No RPM owns these files: recorded for the SBOM like scrcpy (review N9).
python3 /ctx/sbom-component.py --name game-devices-udev --version "${GAME_DEVICES_UDEV_VERSION}" \
  --supplier "Person: Fabian Bornschein" \
  --url "$(game_devices_udev_url "$GAME_DEVICES_UDEV_VERSION")" \
  --sha256 "${GAME_DEVICES_UDEV_SHA256}" --license MIT \
  --purl "pkg:generic/game-devices-udev@${GAME_DEVICES_UDEV_VERSION}?download_url=$(game_devices_udev_url "$GAME_DEVICES_UDEV_VERSION")" \
  --note "udev rules only, installed as ${GAME_DEVICES_UDEV_PRIORITY}-<name>.rules in place of the copy of tag 0.23 in ublue-os-udev-rules." \
  "${GAME_DEVICES_UDEV_INSTALLED[@]}" /usr/share/licenses/game-devices-udev/LICENSE
