#!/usr/bin/env bash
# Resolve the base image ONCE, for the build and for the labels.
#
#   usage: resolve-base.sh <image-ref>
#          resolve-base.sh --default    (only prints the reference the
#                                        Containerfile names)
#   prints (for $GITHUB_OUTPUT):
#     name=<the reference as given, e.g. ghcr.io/ublue-os/silverblue-main:45>
#     digest=sha256:<64 hex>
#     base=<repository>@<digest>   (what the Containerfile's FROM gets)
#   exit:  0 resolved, 1 not resolved (registry unreachable, no such image,
#          no digest, not signed or not what it says): the build must not go
#          on without it.
#
# Until 2026-10-20 (review R9) build.yml looked the digest up best-effort
# for the base.digest label only and built FROM the tag: a tag that moved
# between the lookup and buildah's pull gave an image labelled with a base
# it was not built on, and the kernel reserve (build-fedora-kernel.yml),
# which builds FROM the labelled digest, then used a different base from
# the image it backs up. Now the build uses the digest it records.
# base-watch and the reserve keep reading the same two labels: base.name,
# the human-readable reference, and base.digest.
#
# A digest says which image, not whose. Universal Blue signs every image it
# publishes, and the digest is checked against their keys before anything is
# built on it: the two keys the image itself accepts, in the reviewed copy the
# security baseline keeps. Fedora does not sign its Silverblue image, but it
# signs every package in it: verify-fedora-image.sh checks each file of that
# digest against them. A base from anywhere else cannot be checked: only a
# build that declares itself a trial (TRIAL=true, published as :trial) goes on
# without. A new default base needs its check first.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
keys="$here/../security-baseline/configs/etc/pki/containers"
ref="${1:?usage: resolve-base.sh <image-ref> | --default}"

if [[ "$ref" == --default ]]; then
  default="$(sed -nE '0,/^ARG BASE_IMAGE=/s/^ARG BASE_IMAGE=(.+)$/\1/p' "$here/../../Containerfile")"
  [[ -n "$default" ]] || { echo "::error::no base image (ARG BASE_IMAGE missing from the Containerfile)" >&2; exit 1; }
  echo "$default"
  exit 0
fi

# The repository: the reference without its digest and without its tag (a
# tag is a ':' in the last path component; an earlier one is a port).
repo="${ref%%@*}"
last="${repo##*/}"
[[ "$last" == *:* ]] && repo="${repo%:*}"

if ! digest="$(skopeo inspect --retry-times 3 --no-tags --format '{{.Digest}}' "docker://${ref}")"; then
  echo "::error::cannot resolve the base image ${ref}: no build without its digest" >&2
  exit 1
fi
# A reference that already names a digest keeps it: that is what was asked.
[[ "$ref" == *@sha256:* ]] && digest="${ref##*@}"
if [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
  echo "::error::the base image ${ref} resolved to '${digest}', not a sha256 digest" >&2
  exit 1
fi

case "$repo" in
  ghcr.io/ublue-os/*)
    # The tag moves a moment before its signature is pushed: a base picked
    # up in between is not signed yet, so look again before giving up.
    signed_with=""
    for wait in 0 ${COSIGN_WAITS-30 60}; do
      sleep "$wait"
      for key in ublue-os ublue-os-backup; do
        if said="$(cosign verify --key "$keys/$key.pub" "${repo}@${digest}" 2>&1 >/dev/null)"; then signed_with="$key"; break 2; fi
        echo "$key: ${said##*$'\n'}" >&2
      done
    done
    if [[ -z "$signed_with" ]]; then
      # Not signed, or cosign could not tell (registry, network): its own
      # words are above, one line for each key and try.
      echo "::error::no signature of Universal Blue could be verified on the base image ${repo}@${digest}" >&2
      exit 1
    fi
    echo "signed with $signed_with.pub" >&2 ;;
  quay.io/fedora/fedora-silverblue)
    # On a trial too: the check exists, and the kernel is signed there.
    if ! "${FEDORA_CHECK:-$here/verify-fedora-image.sh}" "${repo}@${digest}" >&2; then
      echo "::error::${repo}@${digest} is not the image Fedora's signed packages make, or could not be checked" >&2
      exit 1
    fi ;;
  *)
    if [[ "${TRIAL:-}" != true ]]; then
      echo "::error::no key to check ${repo} against: only a trial build may use a base that is not verified" >&2
      exit 1
    fi
    echo "::warning::no key to check ${repo} against: the base of this trial is not verified" >&2 ;;
esac
printf 'name=%s\ndigest=%s\nbase=%s@%s\n' "$ref" "$digest" "$repo" "$digest"
