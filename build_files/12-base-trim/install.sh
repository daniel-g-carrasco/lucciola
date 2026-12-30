#!/usr/bin/env bash
# Remove what the base ships and Margine does not want in an installed system.
#
# WHAT IS LISTED
#
# The list names what the base, or the kernel and codec step before this one,
# puts in the image (2026-12-30). Until 2026-12-26 the base was Universal
# Blue's, and Bluefin DX before that, so the list also named an installer,
# Docker, VS Code, tailscale, incus, tracing tools and a compiler: 47 packages
# that neither Fedora's Silverblue nor Universal Blue's main image has. What
# of those Lucciola offers comes on demand (`ujust lucciola-docker`,
# `lucciola-devtools`, `lucciola-tailscale`, `lucciola-vscode`, `lucciola-vm`).
# A base that brings something new shows in the build log and in the package
# list; it is added here then.
#
# Orphan cleanup (clean_requirements_on_remove) would also take fuse (FUSE 2,
# AppImages), python3-rpm, python3-systemd and NetworkManager-team; so it
# stays off and the orphaned libraries are left alone on purpose.
#
# The families (wine, mingw, cockpit, qemu for other architectures, the
# release's wallpapers) are matched by name pattern, whatever the base's
# version of them; the prove-it block then checks that none is left.
#
# THE CASCADE (2026-10-12)
#
# `dnf remove` takes the packages that require what it removes, and
# clean_requirements_on_remove=False does not change that: it only keeps
# the orphans. On silverblue-main the negativo17 build of
# gstreamer1-plugins-bad links libWildMidi, gtk4 requires that plugin
# set, and removing wildmidi-libs (or the soundfont patches it requires,
# which the first rehearsal of this fix tried) took 65 dependents: gtk4,
# libadwaita, GNOME Shell, GDM, Nautilus, Ptyxis, the GNOME portal, the
# Bluetooth panel, the System Monitor, the VPN plugins, the GTK 4 input
# method. Later build steps pulled the Shell and GDM back as dependencies
# of what they install; Files, Ptyxis and the rest did not come back, and
# the images of 2026-10-11 shipped without them. Neither the keep list
# nor `dnf check` saw it: the result was consistent, only smaller. Since
# then the trim compares the package set before and after the removal and
# fails the build when dnf took anything the list does not name, the
# desktop's own packages are in the keep list, and the system validator
# checks that the desktop is whole (section 1b).
#
# FEDORA'S OWN IMAGE AS THE BASE (2026-12-26)
#
# quay.io/fedora/fedora-silverblue is Fedora's product and carries its marks:
# the logos, the wallpapers, the bookmarks, the Chromium settings, the offer
# to enable third-party repositories. A system that is not Fedora does not
# ship them. Universal Blue's base has them out already, so there all of this
# finds nothing.
set -euo pipefail
. /ctx/00-common.sh
log() { printf '[base-trim] %s\n' "$*"; }
err() { printf '[base-trim] ERROR: %s\n' "$*" >&2; }

TRIM_PKGS=(
  firefox firefox-langpacks                                 # spec: no system Firefox RPM
  mozilla-openh264                                          # its codec plugin; the codec step brings it
  python3-boto3 python3-botocore python3-s3transfer         # AWS SDK, orphans
  gnome-user-docs yelp yelp-libs yelp-xsl                   # GNOME help, orphans
  # Two packages the new base brings and no Margine ever shipped (Bluefin
  # excluded both): GNOME Software, because Bazaar is the store and GNOME
  # Software would check, stage and announce OS and firmware updates on
  # its own, outside uupd and margine-update; and Fedora's desktop
  # watermark extension, which Margine's enabled set never lists.
  gnome-software gnome-software-rpm-ostree
  gnome-shell-extension-background-logo
  cpp                                                       # the C preprocessor: `ujust lucciola-devtools` has the compiler
  # Privileged programs few desktops need (docs/SECURITY-CLAIMS.md E6,
  # 2026-12-07). open-vm-tools-desktop carries the setuid
  # vmware-user-suid-wrapper, for VMware guests only (open-vm-tools and its
  # vmtoolsd, which starts only under VMware, stay). gnome-user-share is
  # GNOME's WebDAV file sharing; it is the one package that requires httpd,
  # whose suexec holds cap_setuid and cap_setgid. Nothing else needs them:
  # `rpm -e --test` of this set on lucciola.20261206 reported no dependent.
  # The apr libraries stay, as orphans (see the header).
  open-vm-tools-desktop
  gnome-user-share httpd httpd-core httpd-filesystem httpd-tools mod_dnssd mod_http2 mod_lua
  # Fedora's marks and its first-run offers (see the header). The f<N>-backgrounds
  # packages, named after the release, are a family below.
  fedora-logos-httpd fedora-bookmarks fedora-chromium-config fedora-chromium-config-gnome
  fedora-workstation-backgrounds desktop-backgrounds-gnome
  fedora-third-party fedora-workstation-repositories fedora-flathub-remote
)

# What the x86 VMs keep: the x86 system emulator with its UEFI firmware,
# the image tools, the plugins every qemu-system build requires, and the
# three user-mode emulators containers-common pulls for multi-arch podman.
QEMU_KEEP='^(qemu-system-x86(-core)?|qemu-kvm(-core)?|qemu-img|qemu-common|qemu-tools|qemu-pr-helper|qemu-guest-agent|qemu-user-static-(aarch64|arm|x86)|edk2-ovmf|qemu-(ui|device|char|audio|block)-.*)$'

# What the trim must never take with it. Checked against what was there
# BEFORE the trim: a base that never had one of these (silverblue-main
# has no python3-rpm, the kernel step's akmods tooling brings and removes
# it) is not the trim's doing, and must not fail the build here. (The x86
# virt stack left this list on 2026-10-18: silverblue-main never had it.)
KEEP_PKGS=(fuse python3-rpm python3-systemd NetworkManager-team
           podman podman-compose distrobox rocm-opencl rocm-hip rocm-comgr rocm-runtime rocminfo
           # the desktop: what gtk4 took with it on 2026-10-11 (THE CASCADE)
           gtk4 libadwaita gstreamer1-plugins-bad gnome-shell gdm mutter gnome-session gnome-settings-daemon
           gnome-control-center nautilus ptyxis vte291-gtk4 gnome-system-monitor gnome-bluetooth
           xdg-desktop-portal-gnome xdg-desktop-portal-gtk ibus-gtk4)
KEEP_BEFORE=()
for p in "${KEEP_PKGS[@]}"; do
  rpm -q "$p" >/dev/null 2>&1 && KEEP_BEFORE+=("$p")
done

# The logos are swapped, not removed: the desktop requires some.
if rpm -q fedora-logos >/dev/null 2>&1; then
  log "base ships Fedora's logos, swapping them for generic-logos"
  retry 3 30 dnf -y swap --setopt=install_weak_deps=False fedora-logos generic-logos
fi

PRESENT=()
for p in "${TRIM_PKGS[@]}"; do
  rpm -q "$p" >/dev/null 2>&1 && PRESENT+=("$p")
done
# Use the same family filter before and after removal. Keep rpm outside
# process substitution so a failed inventory stops the build.
trim_family() {
  [[ "$1" =~ ^(wine|mingw|cockpit|f[0-9]+-backgrounds) || ( "$1" =~ ^(qemu|edk2) && ! "$1" =~ $QEMU_KEEP ) ]]
}
inventory=$(rpm -qa --qf '%{NAME}\n')
while read -r p; do
  if trim_family "$p"; then PRESENT+=("$p"); fi
done <<<"$inventory"

if (( ${#PRESENT[@]} == 0 )); then
  log "base ships none of the ${#TRIM_PKGS[@]} trim candidates, nothing to do"
else
  log "base ships ${#PRESENT[@]} packages Margine does not install, removing: ${PRESENT[*]}"
  sort -u <<<"$inventory" > /tmp/base-trim.before
  dnf -y remove --setopt=clean_requirements_on_remove=False "${PRESENT[@]}"
  inventory=$(rpm -qa --qf '%{NAME}\n')
  sort -u <<<"$inventory" > /tmp/base-trim.after
  # dnf takes the packages that require what it removes. Everything it
  # took must be in the list: a dependent outside it means the list names
  # something the desktop stands on (THE CASCADE), and the build stops
  # here instead of shipping a smaller system that still looks consistent.
  mapfile -t taken < <(comm -23 /tmp/base-trim.before /tmp/base-trim.after)
  unlisted=()
  if (( ${#taken[@]} )); then
    mapfile -t unlisted < <(comm -23 <(printf '%s\n' "${taken[@]}") <(printf '%s\n' "${PRESENT[@]}" | sort -u))
  fi
  rm -f /tmp/base-trim.before /tmp/base-trim.after
  if (( ${#unlisted[@]} )); then
    err "dnf removed ${#unlisted[@]} packages the trim list does not name: ${unlisted[*]}"
    err "they require something the list names: find it with 'rpm -q --whatrequires <name>' on the base, then drop that entry or list its dependents on purpose"
    exit 1
  fi
  log "removed ${#taken[@]} packages, every one of them listed"
fi

# util-linux's setuid program to change one's own login shell, which Universal
# Blue's base leaves out: `sudo usermod --shell` does it.
rm -f /usr/bin/chsh

# --- Prove it -------------------------------------------------------------
if rpm -q fedora-logos >/dev/null 2>&1; then err "fedora-logos still present after base-trim"; exit 1; fi
for p in "${TRIM_PKGS[@]}"; do
  if rpm -q "$p" >/dev/null 2>&1; then err "$p still present after base-trim"; exit 1; fi
done
while read -r p; do
  if trim_family "$p"; then err "$p survived base-trim"; exit 1; fi
done <<<"$inventory"
# Every installed package must still have what it requires: rpm-ostree
# re-solves the whole set on each layering, so one dangling requirement
# breaks every `rpm-ostree install` (the gaming layer first).
if ! unmet="$(dnf check --dependencies 2>&1)"; then
  err "unmet dependencies after base-trim:"; echo "$unmet" >&2; exit 1
fi
# What the trim must never take with it, among what the base had.
for p in "${KEEP_BEFORE[@]}"; do
  rpm -q "$p" >/dev/null 2>&1 || { err "$p is gone: the trim removed more than it should"; exit 1; }
done
log "base trim complete"
