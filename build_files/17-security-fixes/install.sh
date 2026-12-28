#!/usr/bin/env bash
# Install the security fixes Fedora has shipped and the base does not have yet.
#
# WHY THIS EXISTS (2026-12-26)
#
# The image had its fixes from the base alone, a snapshot somebody else
# takes. When the Fedora image under Universal Blue's stops (it stopped on
# 2026-12-22), so do the fixes: hplip 3.26.10 and realmd 0.17.1-23 were in
# Fedora's updates on the 24th, and the image published on the 25th still
# had the vulnerable ones, 29 High advisories in the published-image scan.
#
# Only packages with an advisory Fedora rates critical or important, and
# what they need: 5 packages on that image, 47 on one twelve days old. The
# rest keeps the base's pace, so that the image stays the one Universal Blue
# tested but for its known holes. On a current base this is a no-op.
#
# Left out, because each is more than a package: the kernel (custom-kernel
# chooses it, signs it and builds modules for it) and the boot loader (its
# files reach the disk through bootupd, from metadata made with the base).
# Their fixes still come with the base; the published-image scan names what
# is missing.
set -euo pipefail
. /ctx/00-common.sh
log() { printf '[security-fixes] %s\n' "$*"; }

before="$(mktemp)" after="$(mktemp)"
rpm -qa | sort > "$before"
# No weak dependencies: a fix must not bring in packages nobody chose.
retry 3 30 dnf -y upgrade --refresh --setopt=install_weak_deps=False \
  --advisory-severities=critical,important \
  --exclude='kernel*,grub2*,shim*,bootupd*'
rpm -qa | sort > "$after"
changed="$(comm -13 "$before" "$after")"
rm -f "$before" "$after"
if [[ -n "$changed" ]]; then
  log "fixes the base did not have:"
  log "$(tr '\n' ' ' <<<"$changed")"
else
  log "nothing to install"
fi
