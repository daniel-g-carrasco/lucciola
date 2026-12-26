#!/usr/bin/env bash
# The packages of an image just built against those of a published one:
# collects what package-removal-guard.py judges, and why it is judged is
# written there.
#
#   usage: compare-packages.sh [--enforce] [--base IMAGE] [--without REGEX]
#                              <new image> <published image>
#     --enforce   a problem ends the build (else it is a warning)
#     --base      the image the new one was built FROM, already local: whose
#                 a removal is
#     --without   packages of the published image the new one is not meant to
#                 have (an awk regular expression, on the names)
#   run from the root of the checkout; writes to $GITHUB_STEP_SUMMARY.
#
# build.yml compares with the :candidate of the registry; the kernel reserve
# (build-fedora-kernel.yml) with the :stable it is built for, without the
# CachyOS kernel. The reserve comes from the same commit and base an hour or
# more later, and the repositories can have moved in between.
#
# A published image that cannot be inspected or pulled is a warning: the
# registry must not hold back a good image.
set -euo pipefail
enforce=() base="" without=""
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --enforce) enforce=(--enforce); shift ;;
    --base) base="${2:?--base IMAGE}"; shift 2 ;;
    --without) without="${2:?--without REGEX}"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 64 ;;
  esac
done
new="${1:?usage: compare-packages.sh [options] <new image> <published image>}"
published="${2:?usage: compare-packages.sh [options] <new image> <published image>}"
published="${published,,}"
here="$(cd "$(dirname "$0")" && pwd)"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"

not_run() {  # not_run <what could not be done> [detail]
  echo "::warning::$published could not be $1${2:+ ($2)}: the package guard did not run"
  { echo "### Packages since the published image"; echo; echo "The guard did not run: $published could not be $1."; } >> "$summary"
  exit 0
}
if ! sudo skopeo inspect --retry-times 3 --no-tags "docker://$published" > /dev/null 2> inspect.err; then
  if grep -qiE 'manifest unknown|name unknown|not found' inspect.err; then
    echo "no published $published yet: nothing to compare with"
    exit 0
  fi
  not_run inspected "$(tail -n1 inspect.err)"
fi
sudo "$here/pull-image.sh" "$published" || not_run pulled

packages() {  # packages <image already in the local storage>
  sudo podman run --rm --pull=never --entrypoint /usr/bin/rpm "$1" -qa --qf '%{NAME}\t%{VENDOR}\n' | sort -u
}
packages "$published" > published-packages.txt
packages "$new" > new-packages.txt
if [[ -n "$without" ]]; then
  awk -F'\t' -v re="$without" '$1 !~ re' published-packages.txt > kept-packages.txt
  mv kept-packages.txt published-packages.txt
fi
# Every name that is gone; the guard decides which of them count
# (a kernel module rebuilt for a new kernel does not).
mapfile -t gone < <(comm -23 <(cut -f1 published-packages.txt | sort -u) <(cut -f1 new-packages.txt | sort -u))
facts=()
if (( ${#gone[@]} )); then
  if sudo podman run --rm --network=none -v "$here/package-facts.sh:/facts.sh:ro" \
       --entrypoint /usr/bin/bash "$published" /facts.sh "${gone[@]}" | cat > facts.tsv; then
    facts=(--facts facts.tsv --sources Containerfile build_files lucciola)
  else
    echo "::notice::what the removed packages held could not be read: each needs its line"
  fi
fi
sudo podman rmi -f "$published" > /dev/null 2>&1 || true
base_list=()
if [[ -n "$base" ]]; then
  if packages "$base" 2> base.err > base-packages.txt && [ -s base-packages.txt ]; then
    base_list=(--base-packages base-packages.txt)
  else
    echo "::notice::the base's package list is not available ($(tail -n1 base.err)): the guard cannot say whose a removal is"
  fi
fi
rc=0
python3 "$here/package-removal-guard.py" --new new-packages.txt --published published-packages.txt \
  --expected build_files/expected-removals.txt --expected-vendors build_files/expected-vendor-changes.txt \
  --summary packages.md "${base_list[@]}" "${facts[@]}" "${enforce[@]}" || rc=$?
# A list or a line it cannot read: the guard has no summary to give.
[ ! -f packages.md ] || cat packages.md >> "$summary"
exit "$rc"
