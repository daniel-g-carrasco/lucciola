#!/usr/bin/env bash
# Margine image build — section: 60-ujust-services
# Sub-script of the build.sh orchestrator. Decomposed on 2026-06-06
# (audit §8 rec #22 — split build.sh into per-area install scripts).
# See build_files/00-common.sh + build_files/build.sh.
set -euo pipefail
. /ctx/00-common.sh

# 5. Margine ujust recipes (gaming layer opt-in)
# ---------------------------------------------------------------------------
# Bluefin's /usr/share/ublue-os/just/00-entry.just hardcodes the list
# of imported recipe files. The ONLY one declared as optional is
# 60-custom.just (via `import?`) — that's the documented extension
# point for downstream distros. Files dropped under any other name
# (e.g. 99-margine.just) are simply ignored by `ujust --list`, even
# if syntactically valid. Use 60-custom.just so our recipes appear.
# (Steam Flatpak + Lutris/Heroic/Bottles + gamescope/mangohud/vkBasalt/
# gamemode/goverlay/steam-devices layered via rpm-ostree).
#
# Modeled after Bazzite's gaming bake, but opt-in: Margine default stays
# minimal; gamers run one command and get a working stack.
log "Installing Margine ujust recipes"
install -Dm0644 /ctx/60-custom.just /usr/share/ublue-os/just/60-custom.just

# Single source of truth for the native gaming RPM set. Both the
# margine-gaming-native recipe (above) and the smoke-boot dry-run check
# (.github/smoke/gui-probe.sh) read this exact file, so the CI guard can
# never drift from what `ujust lucciola-gaming-native` installs.
install -Dm0644 /ctx/60-ujust-services/gaming-native-packages.txt \
  /usr/share/margine/gaming-native-packages.txt
# Same rule for the developer layer: `ujust lucciola-devmode` (through
# /usr/libexec/margine/devmode), the build's resolve check and the
# smoke-boot dry run all read this one list.
install -Dm0644 /ctx/60-ujust-services/developer-packages.txt \
  /usr/share/margine/developer-packages.txt
# And for the phone layer: `ujust lucciola-phone` and the Phone row of
# Lucciola System (through /usr/libexec/lucciola/feature), the build's
# resolve check and the smoke-boot dry run read this one list.
install -Dm0644 /ctx/60-ujust-services/phone-packages.txt \
  /usr/share/margine/phone-packages.txt

# ---------------------------------------------------------------------------
# 5b. First-login bootstrap: not automatic in Lucciola
# ---------------------------------------------------------------------------
# Margine runs `ujust lucciola-bootstrap unattended` at a user's first GNOME
# login through an XDG autostart entry (OnlyShowIn=GNOME). Lucciola ships
# no such entry (2026-10-18; lucciola/build.sh deleted it before): what is
# left of the bootstrap (default applications, Zen, darktable) runs only by
# hand, `ujust lucciola-bootstrap`. Margine's home layout (~/data, ~/dev,
# ~/scratch) is not part of it since 2026-10-18: new accounts keep the
# standard XDG folders (Fedora's /etc/xdg/user-dirs.defaults, untouched),
# and lucciola-configure-home-layout --apply sets the layout on purpose.
# ---------------------------------------------------------------------------
# 5c. Mask systemd-remount-fs.service (Bug 8 — composefs noise)
# ---------------------------------------------------------------------------
# The legacy "remount root rw from /etc/fstab" service is incompatible
# with composefs root: the overlay refuses reconfigure and the unit
# always lands in `failed` state. The system works fine — `/` is
# already rw via the overlay upper layer — but `systemctl --failed`
# always shows it and confuses humans. Mask it so the unit never
# starts and `--failed` returns empty on a clean boot.
log "Masking systemd-remount-fs.service (overlay rejects remount; see Bug 8 in lessons-learned)"
ln -sf /dev/null /etc/systemd/system/systemd-remount-fs.service

# /etc/skel default: disable Bluefin MOTD banner at terminal open.
# Bluefin ships /etc/profile.d/ublue-motd.sh which prints the
# "Welcome to Bluefin / ujust --choose / brew help" banner unless
# ~/.config/no-show-user-motd exists. We ship that marker in the
# skeleton so EVERY new user account inherits the off-by-default
# behavior. Existing users got the file from configure-home-layout when
# `ujust lucciola-bootstrap` still ran it (until 2026-10-18).
mkdir -p /etc/skel/.config
touch /etc/skel/.config/no-show-user-motd
log "Installed: /etc/skel/.config/no-show-user-motd (disables Bluefin MOTD for new users)"

# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Network printers: nothing to enable, CUPS already finds them
# ---------------------------------------------------------------------------
# This block used to force-enable cups-browsed. It was reverted on
# 2026-08-22 after it stopped a print on the reference host: see the
# long note in system_files/etc/cups/cups-browsed.conf.
#
# Short version: CUPS discovers driverless printers itself. avahi-daemon
# is enabled by Fedora's preset, nss-mdns is already in nsswitch.conf,
# and the print dialog lists the printer with nothing installed and
# nothing enabled. cups-browsed on top of that produced a second,
# permanent queue for the same machine, one that accepts jobs and then
# stops the printer as soon as its discovery state goes stale.
#
# Nothing replaces the systemctl call because nothing needs to: the
# working path was already there. validate-margine-system checks the
# pieces it depends on, so a regression is caught by CI rather than by
# someone standing at a printer.
log "Printing: relying on CUPS driverless discovery (cups-browsed left disabled)"

# ---------------------------------------------------------------------------
# Flatpak updates: Margine's own timers, not uupd's module
# ---------------------------------------------------------------------------
# Why it was switched off: until uupd 1.5.8 its per-user Flatpak step ran
# `flatpak update -y` without --user and could not be configured; from a
# service polkit refuses it any system work, so every leftover of the system
# step turned into "uupd failed" (2026-09-15 and 09-19; full story in
# margine-flatpak-update.service). uupd 1.5.8 (2026-11, ublue-os/uupd#243)
# runs it with --user and then `flatpak remove --unused --system`, so that
# reason is gone. The module stays off all the same: margine-flatpak-update
# (system) and margine-flatpak-user-update (per user) do the work with the
# timeout and the update watchdog a hung extra-data download needs, and
# going back to uupd's module would be a change of its own. uupd keeps the
# OS image, brew's catalog and distrobox as before. /etc is
# three-way merged on update: a machine that never edited this file
# receives the new default, one that did keeps its own.
UUPD_CONF=/etc/uupd/config.json
mkdir -p /etc/uupd
python3 - "$UUPD_CONF" <<'PY'
import json, os, sys
p = sys.argv[1]
conf = {}
if os.path.exists(p):
    with open(p) as f:
        conf = json.load(f)
conf.setdefault("modules", {}).setdefault("flatpak", {})["disable"] = True
with open(p, "w") as f:
    json.dump(conf, f, indent=4)
    f.write("\n")
PY
python3 -c 'import json,sys; c=json.load(open(sys.argv[1])); assert c["modules"]["flatpak"]["disable"] is True' "$UUPD_CONF" \
  || { err "uupd config: flatpak module not disabled"; exit 1; }
log "uupd: flatpak module disabled; Flatpak updates run from margine-flatpak-update.timer and margine-flatpak-user-update.timer"
