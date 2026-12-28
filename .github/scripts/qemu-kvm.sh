#!/usr/bin/env bash
# The CachyOS image requires x86-64-v3. KVM alone still exposes QEMU's
# generic CPU, which lacks AVX. Kernel 7.4 then panics in nap_fpu_check.
# These single-host CI guests never migrate between machines.
set -euo pipefail
exec qemu-system-x86_64 -enable-kvm -cpu host -smp 4 "$@"
