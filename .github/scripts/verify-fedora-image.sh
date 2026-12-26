#!/usr/bin/env bash
# Check an image Fedora publishes without a signature, before anything is
# built on it: its packages are signed, and every file must be theirs. What
# is checked, and what is not, is said in verify-fedora-image.py.
#
#   usage: verify-fedora-image.sh <repository@digest>
#   exit:  0 it is Fedora's image, 1 it is not or it could not be checked
#
# The key is the one of the release the tree was reviewed for
# (build_files/11-fedora-release-gate/expected-release), in
# .github/fedora-image. A new release needs its key there first: take it from
# an image whose signature was checked, and compare the fingerprint with
# https://fedoraproject.org/security/.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ref="${1:?usage: verify-fedora-image.sh <repository@digest>}"
[[ "$ref" == *@sha256:* ]] || { echo "::error::$ref names no digest" >&2; exit 1; }
release="$(tr -d '[:space:]' < "$here/../../build_files/11-fedora-release-gate/expected-release")"
data="$(cd "$here/../fedora-image" && pwd)"
key="$data/RPM-GPG-KEY-fedora-${release}-primary"
[[ -s "$key" ]] || { echo "::error::no key for Fedora $release in .github/fedora-image" >&2; exit 1; }

# rpm for Python from the runner's own distribution, never from the image.
if ! /usr/bin/python3 -c 'import rpm' 2>/dev/null; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends python3-rpm > /dev/null
fi

tmp="$(mktemp -d)"
trap 'sudo podman image unmount "$ref" > /dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
# Into root's storage, where the build looks for it: not a second download.
for wait in 15 30 0; do
  if sudo podman pull --quiet "$ref" > /dev/null; then break; fi
  [[ "$wait" != 0 ]] || { echo "::error::could not pull $ref" >&2; exit 1; }
  sleep "$wait"
done
root="$(sudo podman image mount "$ref")"
config="$(sudo podman image inspect "$ref")"
printf '%s\n' "$config" > "$tmp/inspect"
sudo /usr/bin/python3 -I "$here/verify-fedora-image.py" image "$root" --inspect "$tmp/inspect" \
  --key "$key" --data "$data" --again "$tmp/again"
# The rest needs the image's own tools, verified a moment ago: no network,
# nothing writable but /tmp, no privilege.
sudo podman run --rm --pull=never --network=none --read-only --tmpfs=/tmp --cap-drop=all \
  --security-opt=no-new-privileges \
  -v "$here/verify-fedora-image.py:/verify.py:ro" -v "$tmp/again:/again:ro" \
  --entrypoint /usr/bin/python3 "$ref" \
  -I -S -X pycache_prefix=/nonexistent /verify.py again /again
