#!/usr/bin/env bash
# The disk of a boot test, output/qcow2/*.qcow2, from an image, with
# bootc-image-builder (BIB): smoke-boot.yml, build-fedora-kernel.yml and
# upgrade-smoke.yml.
#
#   usage: build-qcow2.sh <image-ref> <disk config, .toml>
#
# BIB needs --privileged and the mounts below. It prints 'blueprint
# validation failed ... customizations.filesystem: not supported' for qcow2:
# a warning only, the config is applied. No LUKS.
set -euo pipefail
usage="usage: build-qcow2.sh <image-ref> <disk config>"
image="${1:?$usage}"; config="$(realpath -e "${2:?$usage}")"
here="$(cd "$(dirname "$0")" && pwd)"
BIB=quay.io/centos-bootc/bootc-image-builder@sha256:7ae88b8d6f2cabfa971d7836b96d6cac19cd1384e658031bd154f9687e929905

echo "Building qcow2 from: $image"
mkdir -p output
# Into root's storage, which BIB reads the image from.
for ref in "$image" "$BIB"; do
  sudo "$here/pull-image.sh" "$ref" || { echo "::error::could not pull $ref"; exit 1; }
done
sudo podman run --rm --pull=never \
  --privileged \
  --security-opt label=type:unconfined_t \
  -v "$PWD/output:/output" \
  -v /var/lib/containers/storage:/var/lib/containers/storage \
  -v "$config:/config.toml:ro" \
  "$BIB" \
  --type qcow2 \
  --rootfs btrfs \
  "$image"
ls -la output/qcow2/
sudo chown "$(id -u):$(id -g)" -R output/
