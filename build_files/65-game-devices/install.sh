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
# world-writable (MODE="0666" in 71-pdp-controllers.rules). So the image
# takes the rules from a pinned tag itself and drops that copy:
# game-devices-udev.sh, beside this file. The package's other rules (U2F
# keys, Framework input modules, Wooting, ...) stay.
#
# What that does to the package, said plainly: 23 of its rule files are
# deleted, with the folder that held the same rules a second time, and
# one, 71-uinput-dev-early-creation.rules, is replaced by the tag's file
# of the same name. The RPM database lists the 24 as ublue-os-udev-rules'
# (checked on :stable, 2026-12-14) and this step does not touch the
# database, so `rpm -V` of that package reports them missing or changed:
# that is this step, not damage. The SBOM names the new files under
# game-devices-udev (below).
#
# What the rules of tag 1.1 assign, counted in the archive on 2026-12-14
# (grep over src/*.rules; nothing here was tried on a device):
#   - TAG+="uaccess" 175 times, 130 of them with MODE="0660" and 45 with no
#     MODE at all (the node keeps the kernel's mode, and the seat's ACL is
#     what opens it); no MODE="0666" anywhere;
#   - ENV{ID_INPUT_JOYSTICK}="1" 33 times and ENV{ID_INPUT_MOUSE}="" twice
#     (8bitdo, nintendo, nvidia, personal_communication_systems_inc): the
#     device is announced as a joystick, and for two NVIDIA pads not as a
#     mouse;
#   - valve: ATTR{power/wakeup}="enabled" for USB devices of Valve (28de),
#     so that a Steam Controller's receiver may wake the machine from
#     sleep. Only with such a device plugged in;
#   - nintendo: ENV{IIO_SENSOR_PROXY_TYPE}="" and ENV{SYSTEMD_WANTS}="" for
#     a Switch Pro Controller's motion sensor, which keeps iio-sensor-proxy
#     from rotating the screen with it;
#   - powera: one RUN{program}, a shell as root that runs `udevadm
#     test-builtin uaccess` on the hidraw node of a pad that reports no
#     vendor or product id ("Lic Pro Controller"). The same line was in
#     0.23, and so in the image before;
#   - uinput-dev-early-creation: OPTIONS+="static_node=uinput" with the
#     seat's ACL, so /dev/uinput exists before the module is loaded.
#     steam-devices (60-steam-input.rules) and ublue-os-udev-rules
#     (60-sunshine-ublue.rules) carry a rule for the same node.
#     No modules-load.d entry goes with it: the node is a static one
#     (modules.devname), and opening it loads the module.
# steam-devices, in the image from Fedora, stays, and so do Sunshine's
# rule and the wheel rules at priority 99: other projects' rules for some
# of the same devices. "One copy" below means one copy of this project's
# files, not one rule per device; where two files name a device, each adds
# its own access.
#
# To move the tag: set the version and the sha256 of the archive
# game_devices_udev_url prints (curl -L ... | sha256sum), read the tag's
# NEWS.md and the diff of src/ for anything that is not a uaccess rule (an
# ATTR{...}=, ENV{...}= or RUN line changes the machine, not just who may
# open a device; the list above is what 1.1 has), bring that list up to
# date, and plug a controller into a test boot. Renovate proposes new tags
# (.github/renovate.json5) by changing the version alone: the pull
# request's own check (.github/scripts/game-devices-pin.sh, in lint.yml)
# is red until the sha256 is set too and is the archive's, and the build
# checks it again.
set -euo pipefail
. /ctx/00-common.sh
. /ctx/65-game-devices/game-devices-udev.sh

GAME_DEVICES_UDEV_VERSION=1.1
GAME_DEVICES_UDEV_SHA256=56527bb4f6f33563c8879f0ba140a9baacf282bf6481b22737b04998dbe7f7af

log "Installing game-devices-udev ${GAME_DEVICES_UDEV_VERSION} (controller and VR udev rules)"
game_devices_udev_install "$GAME_DEVICES_UDEV_VERSION" "$GAME_DEVICES_UDEV_SHA256"

# No RPM ships these bytes: recorded for the SBOM like scrcpy (review N9),
# and required there (build_files/sbom-required-components.txt).
python3 /ctx/sbom-component.py --name game-devices-udev --version "${GAME_DEVICES_UDEV_VERSION}" \
  --supplier "Person: Fabian Bornschein" \
  --url "$(game_devices_udev_url "$GAME_DEVICES_UDEV_VERSION")" \
  --sha256 "${GAME_DEVICES_UDEV_SHA256}" --license MIT \
  --purl "pkg:generic/game-devices-udev@${GAME_DEVICES_UDEV_VERSION}?download_url=$(game_devices_udev_url "$GAME_DEVICES_UDEV_VERSION")" \
  --note "udev rules only, installed as ${GAME_DEVICES_UDEV_PRIORITY}-<name>.rules in place of the copy of tag 0.23 in ublue-os-udev-rules." \
  "${GAME_DEVICES_UDEV_INSTALLED[@]}" /usr/share/licenses/game-devices-udev/LICENSE
