#!/usr/bin/env bash
# Layer C: offline-inject the GUI smoke probe into a freshly built
# qcow2 (smoke user with a password + greetd autologin into the Lucciola
# session + the greetd login driver + the probe oneshots + a
# permissive-SELinux karg for this throwaway boot).
#
#   usage: sudo .github/scripts/inject-gui-probe.sh <image.qcow2>
#
# Extracted from smoke-boot.yml's inline run: block (2026-06-12
# review, phase 3); the probe script and unit it installs live as real
# files under .github/smoke/ where shellcheck and reviewers see them.
#
# Exit 1 + a ::warning:: means "couldn't inject" — the caller runs
# this step with continue-on-error so an injection failure never
# blocks the Layer B gate.
#
# 2026-06-13 hardening (run 27471537033 recurring "no btrfs partition
# found"): the recurring failure was NOT a missing partition but
# MISSING partition NODES. `modprobe nbd max_part=16` is a silent
# no-op when nbd is already loaded (the ubuntu-24.04 runner / qemu
# tooling often loads it first without max_part), so the kernel kept
# max_part=0 and created only the whole-disk /dev/nbd0 with NO
# /dev/nbd0pN nodes. The detection glob then ran with nullglob OFF and
# fed the LITERAL string '/dev/nbd0p*' to blkid -> empty -> exit 1
# every run. Fixes here: force a fresh nbd load so max_part takes
# effect, re-read the partition table (partprobe/partx), actively WAIT
# for the nodes, and use nullglob + explicit existence checks so blkid
# can never run on a literal glob. Needs qemu-utils (qemu-nbd), parted
# (partprobe) and util-linux (partx) — see smoke-boot.yml install step.
set -euo pipefail
# An unexpanded /dev/nbd0p* glob must become an EMPTY list, never a
# literal arg passed to blkid/mount — this is half the root-cause bug.
shopt -s nullglob

QCOW="${1:?usage: inject-gui-probe.sh <image.qcow2>}"
SMOKE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../smoke" && pwd)"
[[ -f "$SMOKE_DIR/gui-probe.sh" && -f "$SMOKE_DIR/margine-gui-smoke.service" \
   && -f "$SMOKE_DIR/greetd-login.py" && -f "$SMOKE_DIR/margine-greetd-login.service" ]] \
  || { echo "::warning::Layer C: payloads missing under $SMOKE_DIR"; exit 1; }

NBD=/dev/nbd0

# Trap installed BEFORE qemu-nbd connects, covering BOTH mountpoints:
# a mid-injection failure must not disconnect nbd under a mounted rw
# boot partition (dirty journal on the very qcow2 Layer B then boots —
# review finding A5). `sync` before the disconnect flushes any pending
# writes; the umounts are retried since a busy umount would otherwise
# leave nbd detached under a live mount.
cleanup() {
  for mp in /mnt/smokeboot /mnt/smoke; do
    for _ in 1 2 3; do
      mountpoint -q "$mp" || break
      umount -R "$mp" 2>/dev/null && break
      sleep 1
    done
  done
  sync
  qemu-nbd --disconnect "$NBD" 2>/dev/null || true
}
trap cleanup EXIT

# --- Reliable nbd partition exposure -----------------------------------
# modprobe on an ALREADY-loaded module is a silent no-op and would keep
# whatever max_part the prior load used (default 0 -> no /dev/nbd0pN
# nodes ever appear). Disconnect any stale device from a previous step,
# then force a clean reload so max_part=16 actually applies. If the
# module is busy (can't be removed) we proceed and lean on
# partprobe/partx below to create the nodes.
qemu-nbd --disconnect "$NBD" 2>/dev/null || true
modprobe -r nbd 2>/dev/null || true
modprobe nbd max_part=16 || modprobe nbd || true

qemu-nbd --connect="$NBD" "$QCOW"

# NBD devices are not reliably made partitionable by the kernel at
# connect time; force a partition-table re-read so the kernel emits the
# p1/p2 uevents even if max_part was already 0 on a busy module.
partprobe "$NBD" 2>/dev/null || partx -a "$NBD" 2>/dev/null || true

# Actively WAIT for the first partition node — a one-shot `udevadm
# settle` only drains already-queued uevents and returns before the
# nodes the kernel never emitted could appear. Re-run partprobe a few
# times in case the connect was still settling.
for t in $(seq 1 30); do
  udevadm settle 2>/dev/null || true
  [[ -b "${NBD}p1" ]] && break
  (( t % 6 == 0 )) && { partprobe "$NBD" 2>/dev/null || partx -a "$NBD" 2>/dev/null || true; }
  sleep 1
done

# Explicit existence check — with nullglob a missing node yields an
# empty glob, so without this guard the script would fall through to a
# misleading "no btrfs partition" rather than the real diagnosis.
if ! compgen -G "${NBD}p*" >/dev/null; then
  echo "::warning::Layer C: no partition nodes under ${NBD} after reload+partprobe+30s wait"
  echo "DEBUG: nbd max_part=$(cat /sys/module/nbd/parameters/max_part 2>/dev/null || echo '?')"
  echo "DEBUG: lsblk ${NBD}:"; lsblk -o NAME,FSTYPE,SIZE,LABEL "$NBD" 2>/dev/null || true
  exit 1
fi

# Debuggability: show what the kernel actually exposed and the fstype
# of every node before we pick one.
echo "DEBUG: nbd max_part=$(cat /sys/module/nbd/parameters/max_part 2>/dev/null || echo '?')"
echo "DEBUG: partitions under ${NBD}:"
lsblk -o NAME,FSTYPE,SIZE,LABEL "$NBD" 2>/dev/null || true
for part in "${NBD}"p*; do
  echo "DEBUG:   $part -> $(blkid -s TYPE -o value "$part" 2>/dev/null || echo '?')"
done

# Root = the btrfs partition (BIB --rootfs btrfs).
ROOTPART=""
for part in "${NBD}"p*; do
  [[ "$(blkid -s TYPE -o value "$part" 2>/dev/null)" == "btrfs" ]] && ROOTPART="$part"
done
[[ -n "$ROOTPART" ]] || { echo "::warning::Layer C: no btrfs partition found, skipping injection"; exit 1; }
mkdir -p /mnt/smoke
mount "$ROOTPART" /mnt/smoke
R=/mnt/smoke
if [[ ! -d "$R/ostree" ]]; then
  # content may live in a 'root' subvolume
  umount /mnt/smoke
  mount -o subvol=root "$ROOTPART" /mnt/smoke
fi
[[ -d "$R/ostree" ]] || { echo "::warning::Layer C: ostree root not found on $ROOTPART"; exit 1; }

DEP=$(sh -c 'ls -d '"$R"'/ostree/deploy/*/deploy/*.0' | head -1)
ETC="$DEP/etc"
VAR=$(dirname "$(dirname "$DEP")")/var
[[ -d "$ETC" && -d "$VAR" ]] || { echo "::warning::Layer C: deployment etc/var not found"; exit 1; }
echo "deployment: $DEP"

# 1. Test user (uid/gid 1010), offline useradd, with a password: the
#    login driver logs in with it through greetd, so pam_unix checks it and
#    pam_oo7 opens the Login keyring with it. Random for every run (this VM
#    is thrown away); the driver reads it from a root-only file.
#    gnome-initial-setup-done keeps GNOME's first-login wizard away if the
#    session ever falls back to GNOME.
SMOKE_PW="$(openssl rand -hex 16)"
SMOKE_HASH="$(openssl passwd -6 "$SMOKE_PW")"
tee -a "$ETC/passwd" >/dev/null <<<'smoke:x:1010:1010:GUI smoke:/var/home/smoke:/bin/bash'
tee -a "$ETC/group"  >/dev/null <<<'smoke:x:1010:'
tee -a "$ETC/shadow" >/dev/null <<<"smoke:${SMOKE_HASH}:20000:0:99999:7:::"
tee -a "$ETC/gshadow" >/dev/null <<<'smoke:!::'
#    welcome-seen keeps Lucciola's first-login welcome window closed: the
#    probes only ask Umbriel and Noctalia over IPC, but a window nobody reads
#    is one more thing starting during the measured boot.
#    The VM has no 3D acceleration, and Umbriel draws with Mesa's software
#    renderer only when told it may (WLR_RENDERER_ALLOW_SOFTWARE): set for
#    this account alone, through its user manager's environment, so the
#    session gets a screen and the probe can look for the bar on it.
mkdir -p "$VAR/home/smoke/.config/environment.d" "$VAR/home/smoke/.local/state/lucciola"
touch "$VAR/home/smoke/.config/gnome-initial-setup-done"
touch "$VAR/home/smoke/.local/state/lucciola/welcome-seen"
printf '%s\n' '# CI only (inject-gui-probe.sh): no GPU in the VM.' 'WLR_RENDERER_ALLOW_SOFTWARE=1' \
  > "$VAR/home/smoke/.config/environment.d/50-ci-software-rendering.conf"
chown -R 1010:1010 "$VAR/home/smoke"
mkdir -p "$ETC/margine-smoke"
( umask 077; printf '%s\n' "$SMOKE_PW" > "$ETC/margine-smoke/smoke-password" )

# 2. greetd autologin into the Lucciola session: the [initial_session]
#    `ujust lucciola-autologin on smoke` writes (same command line as
#    AUTOLOGIN_CMD in build_files/system_files/usr/bin/lucciola-autologin:
#    keep the two in step). The launcher starts the session recorded in
#    the user's AccountsService record; the smoke user has none, so
#    accounts-daemon fills it from the image's user template
#    (Session=lucciola), exactly as for the user a fresh install creates.
#    The login driver checks that session, logs it out, checks that the
#    greeter comes back and logs in again with the password.
CONF="$ETC/greetd/config.toml"
[[ -f "$CONF" ]] || { echo "::warning::Layer C: $CONF missing: the image has no greetd login screen"; exit 1; }
if grep -qE '^[[:space:]]*\[[[:space:]]*initial_session[[:space:]]*\]' "$CONF"; then
  echo "::warning::Layer C: the image's $CONF already has an [initial_session]"; exit 1
fi
tee -a "$CONF" >/dev/null <<'GREETDEOF'

[initial_session]
# Autologin, set by `ujust lucciola-autologin on`: greetd starts this
# user's session at boot, once per boot, without asking for a password.
command = "/usr/libexec/lucciola/autologin-session"
user = "smoke"
GREETDEOF

# 3. Probe script + oneshot unit. The wants-symlink MUST live in
#    graphical.target.wants: the unit is After=graphical.target, and
#    hooking it into multi-user.target.wants (as the first deployment
#    did) creates an ordering cycle that makes systemd skip the unit
#    entirely — the silent no-verdict failure of run 27438544775.
mkdir -p "$ETC/margine-smoke" "$ETC/systemd/system/graphical.target.wants"
install -m 0755 "$SMOKE_DIR/gui-probe.sh" "$ETC/margine-smoke/gui-probe.sh"
install -m 0644 "$SMOKE_DIR/margine-gui-smoke.service" "$ETC/systemd/system/margine-gui-smoke.service"
ln -sf ../margine-gui-smoke.service "$ETC/systemd/system/graphical.target.wants/margine-gui-smoke.service"
# The login driver (greetd-login.py): autologin, logout, greeter, password
# login over greetd's IPC socket. Both probes are ordered after it.
install -m 0755 "$SMOKE_DIR/greetd-login.py" "$ETC/margine-smoke/greetd-login.py"
install -m 0644 "$SMOKE_DIR/margine-greetd-login.service" "$ETC/systemd/system/margine-greetd-login.service"
ln -sf ../margine-greetd-login.service "$ETC/systemd/system/graphical.target.wants/margine-greetd-login.service"

# 3a. Security probe (GATING, 2026-10-07). Lives in multi-user.target.wants:
#     it is After=multi-user.target only, so there is no ordering cycle.
#     The image reference under test comes from the caller (IMAGE_REF), so
#     the probe verifies the signature of exactly the digest being booted.
#     The GUI probe powers the VM off when it is done, so it must wait for
#     this one: a drop-in orders it after the security probe.
if [[ -f "$SMOKE_DIR/security-probe.sh" && -f "$SMOKE_DIR/margine-security-smoke.service" ]]; then
  install -m 0755 "$SMOKE_DIR/security-probe.sh" "$ETC/margine-smoke/security-probe.sh"
  install -m 0644 "$SMOKE_DIR/listeners-allow.txt" "$ETC/margine-smoke/listeners-allow.txt"
  install -m 0644 "$SMOKE_DIR/selinux-allow.txt" "$ETC/margine-smoke/selinux-allow.txt"
  printf '%s\n' "${IMAGE_REF:-}" > "$ETC/margine-smoke/image-ref"
  install -m 0644 "$SMOKE_DIR/margine-security-smoke.service" "$ETC/systemd/system/margine-security-smoke.service"
  mkdir -p "$ETC/systemd/system/multi-user.target.wants" "$ETC/systemd/system/margine-gui-smoke.service.d"
  ln -sf ../margine-security-smoke.service "$ETC/systemd/system/multi-user.target.wants/margine-security-smoke.service"
  printf '[Unit]\nAfter=margine-security-smoke.service\n' > "$ETC/systemd/system/margine-gui-smoke.service.d/10-after-security.conf"
  echo "security probe injected (image ref: ${IMAGE_REF:-none})"
else
  echo "::error::security probe payloads missing under $SMOKE_DIR"
  exit 1
fi

# 3b. User-smoke SOFT identity probe (warn-only, promotion never blocked).
#     Guarded: if its payloads are absent, warn and skip — the Layer C GUI
#     injection above is unaffected. The wants-symlink goes in
#     graphical.target.wants too (same After=graphical.target ordering rule;
#     multi-user.target.wants would re-create the ordering-cycle skip bug).
if [[ -f "$SMOKE_DIR/user-smoke-probe.sh" && -f "$SMOKE_DIR/margine-user-smoke.service" ]]; then
  install -m 0755 "$SMOKE_DIR/user-smoke-probe.sh" "$ETC/margine-smoke/user-smoke-probe.sh"
  install -m 0644 "$SMOKE_DIR/margine-user-smoke.service" "$ETC/systemd/system/margine-user-smoke.service"
  ln -sf ../margine-user-smoke.service "$ETC/systemd/system/graphical.target.wants/margine-user-smoke.service"
  echo "Layer C: user-smoke soft-gate probe injected"
else
  echo "::warning::Layer C: user-smoke payloads missing under $SMOKE_DIR — soft gate skipped (GUI probe unaffected)"
fi

# 4. Label what was injected, with the image's own policy, so the VM boots
#    enforcing like an install (register item E3, 2026-12-07; before, it
#    booted with enforcing=0 because these files carried no labels).
#    setfiles comes from the image under test: same policy, same
#    file_contexts, and it labels from this runner, which has no SELinux of
#    its own. The probe scripts then become bin_t, so systemd starts them as
#    unconfined_service_t like any service binary; under their default
#    etc_t they would run in init_t. Every path is checked afterwards: an
#    unlabelled file would be denied at boot and read as a broken image.
STATEROOT="$(dirname "$VAR")"
LABEL_ETC=("$ETC/margine-smoke" "$ETC/systemd/system/margine-gui-smoke.service"
           "$ETC/systemd/system/margine-greetd-login.service" "$ETC/systemd/system/margine-security-smoke.service"
           "$ETC/systemd/system/margine-gui-smoke.service.d" "$ETC/systemd/system/graphical.target.wants"
           "$ETC/systemd/system/multi-user.target.wants")
[[ -f "$ETC/systemd/system/margine-user-smoke.service" ]] && LABEL_ETC+=("$ETC/systemd/system/margine-user-smoke.service")
LABEL_EXEC=("$ETC/margine-smoke/gui-probe.sh" "$ETC/margine-smoke/security-probe.sh")
[[ -f "$ETC/margine-smoke/user-smoke-probe.sh" ]] && LABEL_EXEC+=("$ETC/margine-smoke/user-smoke-probe.sh")
[[ -n "${IMAGE_REF:-}" ]] || { echo "::error::Layer C: IMAGE_REF unset, cannot label the injected files"; exit 1; }
# Inside the container the disk is at /run/smokeroot: the image's /mnt is a
# link to var/mnt, which a container of it does not have, so the runner's
# /mnt/smoke cannot be mounted at the same place (run 47721320960).
# --privileged: on a host without SELinux, writing security.selinux needs
# CAP_SYS_ADMIN (run 47725648611); bootc-image-builder runs the same way.
IN=/run/smokeroot
inside() { local p; for p in "$@"; do printf '%s\n' "$IN${p#"$R"}"; done; }
mapfile -t IN_EXEC < <(inside "${LABEL_EXEC[@]}")
mapfile -t IN_ETC < <(inside "${LABEL_ETC[@]}")
podman run --rm --privileged --network none --security-opt label=disable -v "$R:$IN" "$IMAGE_REF" bash -euo pipefail -c '
  FC=/etc/selinux/targeted/contexts/files/file_contexts
  dep="$1" stateroot="$2" nexec="$3"; shift 3
  exe=("${@:1:$nexec}"); etc=("${@:$((nexec + 1))}")
  setfiles -F -r "$dep" "$FC" "${etc[@]}"
  setfiles -F -r "$stateroot" "$FC" "$stateroot/var/home/smoke"
  for f in "${exe[@]}"; do
    python3 -c "import os,sys; os.setxattr(sys.argv[1], \"security.selinux\", b\"system_u:object_r:bin_t:s0\\0\")" "$f"
  done
  bad=0
  while IFS= read -r -d "" f; do
    ctx="$(getfattr --absolute-names --only-values -h -n security.selinux "$f" 2>/dev/null | tr -d "\\0")" || ctx=""
    case "$ctx" in system_u:object_r:*|unconfined_u:object_r:*) ;; *) echo "unlabelled: $f"; bad=1 ;; esac
  done < <(find "${etc[@]}" "$stateroot/var/home/smoke" -print0)
  for f in "${exe[@]}"; do
    ctx="$(getfattr --absolute-names --only-values -n security.selinux "$f" | tr -d "\\0")"
    [[ "$ctx" == system_u:object_r:bin_t:s0 ]] || { echo "not bin_t: $f ($ctx)"; bad=1; }
  done
  exit "$bad"
' _ "$(inside "$DEP")" "$(inside "$STATEROOT")" "${#IN_EXEC[@]}" "${IN_EXEC[@]}" "${IN_ETC[@]}" \
  || { echo "::error::Layer C: labelling the injected files failed"; exit 1; }
echo "labelled with the image's policy: ${#LABEL_ETC[@]} paths under /etc, /var/home/smoke; bin_t: ${LABEL_EXEC[*]##*/}"

# 5. BLS entries live on the separate /boot partition, mounted on its
#    own. We force console=ttyS0 onto the cmdline: the probe writes
#    its verdict to /dev/console, and the watcher reads -serial; if a
#    BLS entry only carries a graphics console the markers would go to
#    tty0 (the GPU, -display none) and never reach serial.log -> a
#    spurious gui=timeout (audit finding).
BOOTPART=""
for part in "${NBD}"p*; do
  T="$(blkid -s TYPE -o value "$part" 2>/dev/null)"
  if [[ "$T" == "ext4" || "$T" == "xfs" ]]; then
    mkdir -p /mnt/smokeboot
    if mount -o ro "$part" /mnt/smokeboot 2>/dev/null; then
      if compgen -G '/mnt/smokeboot/loader/entries/*.conf' >/dev/null; then
        BOOTPART="$part"
        mount -o remount,rw /mnt/smokeboot
        break
      fi
      umount /mnt/smokeboot
    fi
  fi
done
if [[ -n "$BOOTPART" ]]; then
  for bls in /mnt/smokeboot/loader/entries/*.conf; do
    # Append each karg robustly: if an `options` line exists, extend it
    # (only when the karg isn't already present); otherwise add a fresh
    # `options` line so an entry with no options still gets the karg.
    add_karg() {
      local karg="$1" file="$2"
      grep -qE "(^|[[:space:]])${karg}([[:space:]]|\$)" "$file" && return 0
      if grep -q '^options ' "$file"; then
        sed -i "s|^options \(.*\)\$|options \1 ${karg}|" "$file"
      else
        printf 'options %s\n' "$karg" >> "$file"
      fi
    }
    add_karg "console=ttyS0,115200" "$bls"
    echo "kargs: console=ttyS0,115200 -> $bls"
  done
  umount /mnt/smokeboot
else
  echo "::warning::Layer C: BLS entries not found — the probe markers may not reach the serial console"
fi

# Explicit success-path teardown, then let the trap also run idempotently
# (cleanup is safe to invoke twice). sync flushes the btrfs before the
# nbd device is detached so the qcow2 Layer B boots is clean.
sync
umount -R /mnt/smoke
sync
qemu-nbd --disconnect "$NBD" 2>/dev/null || true
trap - EXIT
echo "Layer C injection complete"