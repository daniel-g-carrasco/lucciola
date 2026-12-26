#!/usr/bin/env bash
# podman pull, three attempts: the one way the workflows and their scripts
# pull an image.
#
#   usage: pull-image.sh <image-ref>     (under sudo for root's storage)
#   env:   PULL_PAUSE    seconds between two attempts (default 15)
#   exit:  0 when the image is there; 1 after the third failure, podman's
#          error on stderr. What that means is for the caller to say.
#
# podman retries by itself, but not a download cut off halfway. On 2026-12-26
# quay.io dropped the connection while the boot test pulled its disk builder
# ("happened during read: unexpected EOF"), and :stable stayed behind until
# somebody ran the test again.
set -euo pipefail
image="${1:?usage: pull-image.sh <image-ref>}"
for attempt in 1 2 3; do
  if podman pull --quiet "$image" > /dev/null; then exit 0; fi
  if (( attempt < 3 )); then
    echo "pull of $image, attempt $attempt, failed; retrying in ${PULL_PAUSE:-15} s" >&2
    sleep "${PULL_PAUSE:-15}"
  fi
done
exit 1
