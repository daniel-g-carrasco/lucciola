#!/usr/bin/env bash
# Backfill the developer stack Bluefin DX used to ship, when the base lacks it.
#
# WHY THIS EXISTS (2026-08-25)
#
# Margine is FROM Bluefin DX because DX carried the virtualisation and
# container tooling Margine relies on: libvirt, qemu, virt-manager,
# docker, incus, VS Code, and a boot-time service that puts wheel users in
# the docker/incus-admin/libvirt groups. Universal Blue has announced the
# end of the -dx images: developer tooling moves to userspace ("ujust
# devmode"), and the Fedora DX variants are "Soon" on the migration list.
#
# This script makes the base swappable. On today's Bluefin DX every check
# below finds the package already present and does nothing, so the image
# is byte-for-byte what it was. On a base without DX (ghcr.io/projectbluefin/
# bluefin, or plain Bluefin) it installs exactly the pieces Margine's
# declarations (margine-atomic.yaml) and validators (group membership)
# depend on. Two classes: the virtualisation/container/IDE stack (sections
# 1-4), and the host packages margine-atomic.yaml declares that were only
# ever present because DX shipped them (section 1b: diagnostics, fonts,
# tmux, rocminfo...). Found
# by diffing a build on the plain base against today's image (2026-08-25:
# 418 packages present today and absent there; 17 of them declared).
# Nothing more: DX also ships cockpit, bpf tooling, the rest of rocm,
# qemu for a dozen foreign architectures and others that Margine never
# asked for, and this is not the place to start.
#
# Since 2026-10-18 the virtualisation stack is not part of it: libvirt,
# QEMU/KVM, virt-manager, OVMF, swtpm and podman-machine are layered on
# demand with `ujust lucciola-vm`.
#
# Third-party repos are handled the way custom-kernel handles RPMFusion
# and NVIDIA (#363): fetch the key, verify its fingerprint, only then let
# dnf use the repo, and remove the repo file afterwards so the image ships
# no third-party repo enabled.
set -euo pipefail
. /ctx/00-common.sh
log() { printf '[devstack] %s\n' "$*"; }
err() { printf '[devstack] ERROR: %s\n' "$*" >&2; }

# Verified 2026-08-25 against https://download.docker.com/linux/fedora/gpg
# and https://packages.microsoft.com/keys/microsoft.asc. A rotation fails
# this build loudly, which is the point.
# shellcheck disable=SC2034  # read indirectly by verify_key_fpr callers below
# shellcheck disable=SC2034

missing() {
  # Print the members of "$@" that are not installed.
  local p
  for p in "$@"; do rpm -q "$p" >/dev/null 2>&1 || echo "$p"; done
}

# --- 1. Container tooling from Fedora's own repos --------------------------
# The podman extras DX carried. podman-docker answers to `docker` for
# scripts: Margine ships Podman only (2026-10-10), Docker CE is
# `ujust lucciola-docker`.
# The virtualisation stack (libvirt, qemu-kvm, virt-manager, virt-viewer,
# virt-install, edk2-ovmf, swtpm, dnsmasq, the qemu display and USB
# modules) and podman-machine, which runs on the same QEMU, left the image
# on 2026-10-18 (about 290 MiB): `ujust lucciola-vm` layers them.
FEDORA_PKGS=(
  podman-compose podman-docker
)
mapfile -t NEED < <(missing "${FEDORA_PKGS[@]}")
if (( ${#NEED[@]} == 0 )); then
  log "container tooling already in the base (${#FEDORA_PKGS[@]} packages present)"
else
  log "base lacks ${#NEED[@]} packages, installing: ${NEED[*]}"
  retry 3 30 dnf -y install --setopt=install_weak_deps=False "${NEED[@]}"
fi

# --- 1b. Host packages the declaration promises, that only DX carried ----
# Each of these is listed in margine-atomic.yaml (section in the comment)
# and is present in today's image only because Bluefin DX ships it; the
# plain Bluefin base has none of them (trial build of 2026-08-25). Same
# rule: install only what is missing, so today's base sees no change.
# google-noto-sans-cjk-fonts is deliberately absent: the plain base ships
# its successor google-noto-sans-cjk-vf-fonts, and 14-fonts (separate PR
# from main) moves the declaration and today's image to the vf package.
# No GNOME Shell extension is installed here (2026-10-18): GNOME is
# Lucciola's stock fallback session, and the four Margine enabled
# (AppIndicator, Dash to Dock, Caffeine, GSConnect) went with the rest of
# Margine's Shell customisation.
# vkBasalt, mangohud and goverlay are not backfilled: the gaming layer is
# the user's (ujust lucciola-gaming, ujust lucciola-gaming-native). Until
# 2026-10-18 the image carried all three: custom-kernel installed mangohud
# and goverlay, and vkBasalt came as goverlay's weak dependency (with
# mesa-demos and vulkan-tools).
# Left on 2026-10-18 because nothing in the image calls them: mesa-demos
# (glxinfo and eglinfo, which the diagnostics run only when present),
# glow, podman-tui, python3-pip (toolbox packages in the declaration, not
# host ones). vulkan-tools stays: validate-gaming-runtime needs vulkaninfo
# once Steam is installed. tmux is the base's own.
DECLARED_PKGS=(
  vulkan-tools                             # media_diagnostics; vulkaninfo for validate-gaming-runtime
  rocminfo rocm-opencl                     # amd_gpu_extras
  lm_sensors powertop powerstat smartmontools  # hardware_diagnostics
  nautilus-python                          # gnome_tools: Files extensions (Spola's sync emblems)
  # libappindicator-gtk3 left on 2026-10-18 with the Koofr tray shim: only
  # Koofr Desktop's GUI used it, and Spola replaced Koofr Desktop.
  jetbrains-mono-fonts cascadia-code-fonts # fonts
  tmux                                     # core_cli (the base ships it)
  btop                                     # Lucciola's system monitor: Mod+Ctrl+T in the Umbriel config
  # zenity: Noctalia, distrobox-export and gnome-session call it, and the
  # validator's desktop list expects it. silverblue-main lacks it; until
  # 2026-10-18 it was in the image only as a dependency of steam left behind
  # by the gaming bake in custom-kernel.
  zenity
  # Bluefin shipped it; Universal Blue's main images do not (silverblue-main
  # trial, 2026-10-10). fastfetch is what 50-branding configures.
  fastfetch
  # Found by diffing the last Bluefin DX image against the first on
  # silverblue-main (2026-10-11): users had these, the new base lacks them.
  ptyxis                                   # THE terminal: Super+Return, ujust recipes, the dconf default
  nautilus gnome-system-monitor gnome-bluetooth   # the desktop's own applications: the base ships them, 12-base-trim's cascade took them once (2026-10-11)
  rocm-hip                                 # HIP runtime for Blender; the compiler it drags in goes in 1c
  zsh fish                                 # login shells a user may have chosen: a missing shell locks the account out of GDM
  fuse-libs                                # libfuse.so.2, what AppImages open
  gnome-tweaks                             # GNOME's own extra settings
  xdg-terminal-exec ncurses-term libxcrypt-compat   # GNOME's terminal launcher; terminfo for other terminals; libcrypt.so.1 for old binaries
  # Found by diffing silverblue-main:44 against :45 (2026-10-16): Fedora 45
  # dropped these from the base, Margine on 44 shipped them. A user may have
  # SSH VPN connections, and the full connection editor reaches what GNOME
  # Settings does not show. The vpnc plugin cannot come back: Fedora 45
  # retired it (NetworkManager 1.58 Obsoletes NetworkManager-vpnc{,-gnome}).
  NetworkManager-ssh-gnome sshpass nm-connection-editor
  # Universal Blue's base became a Fedora Remix on 2026-12-15
  # (ublue-os/main#3187), which leaves Toolbox out. The declaration's
  # default toolbox (fedora-toolbox:45), update-all and the diagnostics
  # use it, and users have toolboxes of their own.
  toolbox
  # What Universal Blue adds to Fedora (ublue-os/main, packages.json) and
  # Fedora's own image therefore lacks (2026-12-26). The codecs of that list
  # are custom-kernel/full-codecs.sh's.
  distrobox flatpak-spawn just fuse                       # containers, ujust, FUSE 2 for AppImages
  fzf htop nvtop vim-enhanced net-tools lshw traceroute tcpdump symlinks squashfs-tools grub2-tools-extra
  pam-u2f pamu2fcfg pam_yubico yubikey-manager            # security keys
  alsa-firmware libcamera-gstreamer libcamera-tools       # sound cards, laptop cameras
  libratbag-ratbagd openrgb-udev-rules solaar-udev        # mice, lights, Logitech receivers
  gvfs-nfs libimobiledevice-utils                         # NFS shares and iPhones in Files
  adw-gtk3-theme                                          # GTK 3 apps in the look of GTK 4's
  ibus-mozc zinnia-tomoe-ja qt5-qtwayland ibus-unikey     # Japanese input (its handwriting and settings window), Vietnamese
  qadwaitadecorations-qt5 qt5-qtsvg qt5-qttranslations    # borders, icons and languages for Qt 5 windows: that one, RetroArch
  google-noto-sans-balinese-fonts google-noto-sans-egyptian-hieroglyphs-fonts
  google-noto-sans-javanese-fonts google-noto-sans-sundanese-fonts
)
# margine-rocm-hip-runtime: provides the name `hipcc`, nothing else (see 1c).
install_hip_stub() {
  # rpm-build is not in the image (custom-kernel removes it with the other
  # build-only packages): borrow it for one rpmbuild and take back exactly
  # what the borrowing added.
  before="$(rpm -qa --qf '%{NAME}\n' | sort)"
  dnf -y install --setopt=install_weak_deps=False rpm-build
  mapfile -t borrowed < <(comm -13 <(echo "$before") <(rpm -qa --qf '%{NAME}\n' | sort))
  stub=/run/margine-rocm-hip-runtime
  mkdir -p "$stub"
  cat > "$stub/margine-rocm-hip-runtime.spec" <<'SPEC'
Name:           margine-rocm-hip-runtime
Version:        1
Release:        1
Summary:        The ROCm HIP runtime without the HIP compiler
License:        MIT
BuildArch:      noarch
# rocm-hip requires hipcc by name; the compiler and its 2 GB of LLVM are
# not in the Margine image (build_files/15-devstack/install.sh). This
# package satisfies the name so the rpm database stays consistent and
# rpm-ostree can layer packages. It compiles nothing: `rpm-ostree install
# hipcc` brings the real compiler, next to this package.
Provides:       hipcc

%description
Satisfies rocm-hip's packaging requirement on hipcc in an image that
ships the HIP runtime (for Blender) but not the HIP compiler.

%files

%changelog
* Sat Oct 10 2026 Margine - 1-1
- rocm-hip without hipcc: the requirement, not the compiler
SPEC
  rpmbuild --quiet --define "_topdir $stub/top" -bb "$stub/margine-rocm-hip-runtime.spec"
  # Built here and never signed: rpm 6.1 (Fedora 45) verifies signatures on
  # every install (%_pkgverify_level all) and refuses it without the flag.
  rpm -i --nosignature "$stub"/top/RPMS/noarch/margine-rocm-hip-runtime-*.noarch.rpm
  rm -rf "$stub"
  if (( ${#borrowed[@]} )); then
    dnf -y remove --setopt=clean_requirements_on_remove=False "${borrowed[@]}"
  fi
  log "margine-rocm-hip-runtime provides hipcc: rocm-hip's requirement is met without the compiler"
}

# The stub goes in BEFORE rocm-hip (2026-10-18). Installed after, as until
# then, it came too late: dnf had already pulled hipcc, and with it
# rocm-device-libs, rocm-llvm-static and the rest of the HIP compiler, only
# for 1c to delete them with rpm a minute later. Measured on
# silverblue-main:45 for rocminfo, rocm-opencl and rocm-hip: 84 packages,
# 437 MiB downloaded and 3 GiB unpacked without the stub; 7 packages,
# 44 MiB and 166 MiB with it. With `hipcc` already provided, rocm-hip
# installs without any of the compiler; 1c stays as the guard for a base
# that ships it.
if ! rpm -q hipcc >/dev/null 2>&1 && ! rpm -q margine-rocm-hip-runtime >/dev/null 2>&1; then
  install_hip_stub
fi

mapfile -t NEED < <(missing "${DECLARED_PKGS[@]}")
if (( ${#NEED[@]} == 0 )); then
  log "declared host packages already in the base (${#DECLARED_PKGS[@]} present)"
else
  log "base lacks ${#NEED[@]} declared host packages, installing: ${NEED[*]}"
  retry 3 30 dnf -y install --setopt=install_weak_deps=False "${NEED[@]}"
fi

# --- 1c. ROCm: keep OpenCL and the HIP runtime, drop the HIP compiler ------
# Lived in 12-base-trim while the base shipped rocm-hip; Universal Blue's
# main does not, so rocm-hip is installed above (DECLARED_PKGS), after the
# stub that keeps it from dragging the compiler in. What follows removes
# the compiler where a base ships it anyway.
# rocm-hip requires hipcc, and rocm-device-libs requires rocm-llvm-static
# (1963 MB), by packaging, not at run time: with all of them gone,
# rocm-opencl still builds every one of darktable's 42 kernels and
# libamdhip64 and libamdocl64 resolve (tested in a fedora:44 container,
# 2026-10-10). dnf would cascade the removal up to rocm-hip, so these go
# through rpm alone. That leaves rocm-hip requiring a name nothing
# provides, and rpm-ostree re-solves every installed package when it
# layers: the first image built this way failed the smoke test's
# gaming-native dry run (2026-10-10). So a package of Margine's own,
# margine-rocm-hip-runtime, provides the name `hipcc` and nothing else,
# and the prove-it of this script asks dnf for every unmet dependency.
ROCM_DEV=(hipcc rocm-device-libs rocm-llvm-static rocm-clang rocm-llvm rocm-lld
          rocm-clang-devel rocm-llvm-devel rocm-libc++-devel rocm-clang-runtime-devel rocm-runtime-devel)
ROCM_PRESENT=()
for p in "${ROCM_DEV[@]}"; do
  rpm -q "$p" >/dev/null 2>&1 && ROCM_PRESENT+=("$p")
done
if (( ${#ROCM_PRESENT[@]} )); then
  log "removing the HIP compiler and ROCm development packages: ${ROCM_PRESENT[*]}"
  rpm -e --nodeps "${ROCM_PRESENT[@]}"
fi
if rpm -q rocm-hip >/dev/null 2>&1 && ! rpm -q hipcc >/dev/null 2>&1 && ! rpm -q margine-rocm-hip-runtime >/dev/null 2>&1; then
  # A base that shipped hipcc (removed just above) leaves rocm-hip without it.
  install_hip_stub
fi

# --- 2. Docker CE: not in the image since 2026-10-10 ---------------------
# 12-base-trim removes what a base ships; `ujust lucciola-docker` layers it
# from Docker's repository (key pinned by fingerprint, same as the key
# check here used to do) for the few tools wired to Docker's own daemon.

# --- 3. VS Code: on demand ------------------------------------------------
# The RPM a base ships is removed by 12-base-trim; `ujust lucciola-vscode`
# layers it from Microsoft's repository (key pinned) for whoever needs the
# native build, e.g. extensions that run host tools. The Flatpak
# (com.visualstudio.code) was preinstalled from 2026-10-10 to 2026-10-18;
# now it is in Bazaar like any other app.

# --- 3b. Universal Blue's own packages -------------------------------------
# From their ublue-os/packages COPR, key pinned by fingerprint, repo removed
# afterwards. uupd is the updater margine-update drives: Bluefin ships it,
# Universal Blue's main images do not (the package ships a preset that enables
# uupd.timer; enabled explicitly too). ublue-os-just is ujust itself,
# ublue-os-luks the initramfs modules that unlock the disk with the TPM or a
# security key, ublue-os-signing the keys and the policy 16-image-trust builds
# on, oversteer-udev the rules for steering wheels, not in Fedora: their main
# images have the four, Fedora's own has none (2026-12-26).
# Also ublue-os-udev-rules: Universal Blue's main images stopped shipping it
# on 2026-10-27 (silverblue-main:45), and with it went the udev rules for
# game controllers, FIDO/U2F and Titan security keys, Wooting keyboards and
# Framework input modules; the package-removal guard stopped every main build.
# Same package (0.10), same COPR. Its game controller rules are a tag of
# game-devices-udev from 2024: 65-game-devices replaces them with a pinned,
# current one, so the check below looks at the other rules.
UBLUE_PACKAGES_FPR="AB4670779555943799BE7ED916BC8535A444A78A"
UBLUE_PKGS=(uupd ublue-os-udev-rules ublue-os-just ublue-os-luks ublue-os-signing oversteer-udev)
mapfile -t NEED < <(missing "${UBLUE_PKGS[@]}")
if (( ${#NEED[@]} == 0 )); then
  log "Universal Blue's packages already in the base (${UBLUE_PKGS[*]})"
else
  log "base lacks ${NEED[*]}, installing from the ublue-os/packages COPR"
  copr_enable_direct ublue-os/packages "$UBLUE_PACKAGES_FPR" || exit 1
  retry 3 30 dnf -y install --setopt=install_weak_deps=False "${NEED[@]}"
  rm -f /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:ublue-os:packages.repo /run/copr-packages.gpg
fi
rpm -q "${UBLUE_PKGS[@]}" >/dev/null || { err "missing after the COPR step: $(missing "${UBLUE_PKGS[@]}" | tr '\n' ' ')"; exit 1; }
[[ -f /usr/lib/udev/rules.d/70-u2f.rules && -f /usr/lib/udev/rules.d/50-framework-inputmodule.rules ]] \
  || { err "ublue-os-udev-rules installed but its rules are not in /usr/lib/udev/rules.d"; exit 1; }
systemctl enable uupd.timer
# One updater. Universal Blue's main images enable their own timers:
# rpm-ostreed-automatic.timer (stages the next deployment by itself),
# flatpak-system-update.timer and the per-user flatpak-user-update.timer
# (ublue-os-update-services). Margine updates through uupd and its own
# margine-flatpak-update timers; a second set would race them (rpm-ostreed
# runs one transaction at a time). Masked, so a preset cannot bring them
# back; the Bluefin base did not ship them enabled either.
for t in rpm-ostreed-automatic.timer flatpak-system-update.timer; do
  systemctl disable "$t" >/dev/null 2>&1 || true
  systemctl mask "$t" >/dev/null
  [[ "$(readlink -f /etc/systemd/system/$t)" == /dev/null ]] || { err "$t not masked"; exit 1; }
done
systemctl --global disable flatpak-user-update.timer >/dev/null 2>&1 || true
systemctl --global mask flatpak-user-update.timer >/dev/null
[[ "$(readlink -f /etc/systemd/user/flatpak-user-update.timer)" == /dev/null ]] || { err "flatpak-user-update.timer not masked"; exit 1; }

# Homebrew's folder in the PATH of sudo, as Universal Blue's images have it.
if ! grep -q '^Defaults *secure_path = .*/home/linuxbrew/.linuxbrew/bin' /etc/sudoers; then
  sed -Ei 's|^(Defaults +secure_path = .*)$|\1:/home/linuxbrew/.linuxbrew/bin|' /etc/sudoers
  grep -q '^Defaults *secure_path = .*/home/linuxbrew/.linuxbrew/bin' /etc/sudoers && visudo -cqf /etc/sudoers \
    || { err "secure_path in /etc/sudoers is not what this step expects"; exit 1; }
fi

# --- 4. Boot-time services DX provided ------------------------------------
# Group membership is Margine's job on every base (2026-10-10): the base's
# bluefin-dx-groups expects the docker and incus-admin groups, which left
# the image with Docker CE and incus, and it restarts every 30 s when
# usermod fails. lucciola-dev-groups adds wheel users to the groups that
# exist (libvirt after `ujust lucciola-vm`, docker after
# `ujust lucciola-docker`), every boot. margine-libvirt-workaround relabels
# libvirt's directories where /var/lib/libvirt exists, which since 2026-12-05
# is everywhere: its tmpfiles create it, as Universal Blue's do (packages
# #1469). On a system without libvirt that is a restorecon of two empty
# directories at boot.
if [[ -f /usr/lib/systemd/system/bluefin-dx-groups.service ]]; then
  systemctl mask bluefin-dx-groups.service
  log "masked the base's bluefin-dx-groups.service (its groups are gone)"
fi
systemctl enable margine-dev-groups.service
log "enabled margine-dev-groups.service (wheel -> libvirt, docker when present, at boot)"
if [[ -f /usr/lib/systemd/system/libvirt-workaround.service ]]; then
  log "libvirt-workaround.service present in the base"
else
  systemctl enable margine-libvirt-workaround.service
  log "enabled margine-libvirt-workaround.service"
fi
if systemctl is-enabled podman.socket >/dev/null 2>&1; then
  log "podman.socket already enabled"
else
  systemctl enable podman.socket; log "enabled podman.socket"
fi

# --- 5. Prove it ---------------------------------------------------------
# What this script promises the rest of the image. A base that still lacks
# any of these after the steps above is not something to ship.
for p in podman-docker uupd "${DECLARED_PKGS[@]}"; do
  rpm -q "$p" >/dev/null 2>&1 || { err "$p still missing after devstack"; exit 1; }
done
# The VM stack is layered on demand (ujust lucciola-vm), never shipped.
for p in libvirt-daemon qemu-kvm virt-manager swtpm edk2-ovmf podman-machine; do
  if rpm -q "$p" >/dev/null 2>&1; then err "$p is in the image: the VM stack is layered on demand (ujust lucciola-vm)"; exit 1; fi
done
for p in "${ROCM_DEV[@]}"; do
  if rpm -q "$p" >/dev/null 2>&1; then err "$p still present after the ROCm trim"; exit 1; fi
done
for lib in /usr/lib64/libamdhip64.so.* /usr/lib64/libamdocl64.so.*; do
  [[ -e "$lib" ]] || continue
  if ! deps="$(ldd "$lib")" || grep -q 'not found' <<<"$deps"; then err "$lib no longer resolves after the ROCm trim"; exit 1; fi
done
# Every installed package must still have what it requires: rpm-ostree
# re-solves the whole set on each layering, so one dangling requirement
# breaks every `rpm-ostree install` (the gaming layer first).
if ! unmet="$(dnf check --dependencies 2>&1)"; then
  err "unmet dependencies after devstack:"; echo "$unmet" >&2; exit 1
fi
[[ -f /usr/lib/systemd/system/flatpak-preinstall.service ]] || { err "flatpak-preinstall.service missing: no Flatpak would be installed at first boot"; exit 1; }
if rpm -q docker-ce >/dev/null 2>&1 || rpm -q incus >/dev/null 2>&1; then
  err "docker-ce or incus still in the image after base-trim"; exit 1
fi
log "developer stack complete"
