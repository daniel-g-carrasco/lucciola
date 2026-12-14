#!/usr/bin/env bash
# Does an on-demand layer resolve against this image, the way its ujust
# recipe will layer it?
#
#   usage: layer-resolve.sh <image-ref> <layer>
#          layer: gaming-native  (ujust lucciola-gaming-native)
#                 developer      (ujust lucciola-devmode)
#   exit:  0 resolves, 1 does not resolve, or resolves with an i686
#          package off its x86_64 twin's version (or no package list, or
#          the layer's repository cannot be set up), 2 could not tell (the
#          repositories did not load, three attempts)
#
# Each layer's package list lives in the image (/usr/share/margine/), the
# same file its recipe reads. The developer layer needs a repository the
# image does not enable (Microsoft's, for VS Code): the check adds it with
# the image's own helper, `devmode repo`, as the recipe does, so a rotated
# signing key fails here before it fails on users' machines.
#
# Until 2026-10-18 the image carried steam's 32-bit chain (about 200 i686
# packages), so the gaming layer only ever added the applications. Now the
# layer brings the chain, and it must fit the image as it is: the moment
# one i686 library needs a newer version of something the image ships,
# `ujust lucciola-gaming-native` and every update of a machine that has the
# layer stop depsolving. The developer layer (VS Code, gcc, flatpak-builder)
# has the same edge in a smaller way: gcc must match the image's glibc and
# libgcc exactly. smoke-boot's rpm-ostree dry runs check this on the booted
# image; this check runs right after the build, before anything is pushed,
# and needs no VM. base-watch.yml runs it again against :stable every six
# hours (layer-watch.sh), since Fedora can replace a package the layer
# needs after the image is out.
#
# rpm-ostree cannot change a package of the image when it layers. dnf in a
# container could, so it is held to the same rule: every installed package
# is version-locked at its installed version and architecture, while the
# other architecture of the same name (the i686 twin of an x86_64 library)
# stays free, as it is for rpm-ostree. Then `dnf install --assumeno` of the
# recipe's list, in a throwaway container: only metadata is downloaded,
# nothing is kept.
#
# The verdict is the depsolve, as for the smoke-boot dry run, and two
# things the depsolve does not say (plan_verdict in layer-plan.sh): a
# requested package dnf left out, and an i686 package that would land at a
# version other than its x86_64 twin's. rpm-ostree accepts such a pair only
# when the files the two share are identical, so a transaction that
# resolves can still stop at "File exists": since 2026-12-14 that is a
# FAIL, exit 1, with the pairs named (until then they were named and the
# verdict stayed PASS). The twin is the image's package or, for a library
# the layer brings in both builds (the name.i686 lines of the gaming list),
# the x86_64 build of the same transaction; an i686 package with no x86_64
# build anywhere has nothing to match.
#
# The table is read and judged by layer-plan.sh, beside this script and
# tested on its own (tests/layer-resolve.test.sh); the container gets its
# functions in front of the script below.
set -euo pipefail

IMAGE_REF="${1:?usage: layer-resolve.sh <image-ref> <gaming-native|developer|phone>}"
LAYER="${2:?usage: layer-resolve.sh <image-ref> <gaming-native|developer|phone>}"

case "$LAYER" in
  gaming-native)
    LIST=/usr/share/margine/gaming-native-packages.txt
    MARK=MARGINE-GAMING-RESOLVE
    RECIPE="ujust lucciola-gaming-native"
    SETUP="" ;;
  developer)
    LIST=/usr/share/margine/developer-packages.txt
    MARK=MARGINE-DEVELOPER-RESOLVE
    RECIPE="ujust lucciola-devmode"
    SETUP="/usr/libexec/margine/devmode repo" ;;
  phone)
    LIST=/usr/share/margine/phone-packages.txt
    MARK=MARGINE-PHONE-RESOLVE
    RECIPE="ujust lucciola-phone"
    SETUP="" ;;
  *) echo "layer-resolve.sh: unknown layer '$LAYER'" >&2; exit 2 ;;
esac

podman run --rm --network=host --entrypoint /usr/bin/bash \
  -e LIST="$LIST" -e MARK="$MARK" -e RECIPE="$RECIPE" -e SETUP="$SETUP" \
  "$IMAGE_REF" -c "$(< "$(dirname "$0")/layer-plan.sh")"'
set -uo pipefail
if [[ ! -r "$LIST" ]]; then
  echo "$MARK: FAIL $LIST is missing: $RECIPE cannot run"; exit 1
fi
mapfile -t pkgs < <(grep -vE "^[[:space:]]*(#|$)" "$LIST")
if (( ${#pkgs[@]} == 0 )); then
  echo "$MARK: FAIL $LIST lists no package"; exit 1
fi

# The repository the layer needs, set up by the image itself. A refused
# key or repository file is a failure (the recipe would refuse too; layer-repo
# says "refusing"); a download that does not happen is no verdict, like an
# unreachable Fedora mirror.
if [[ -n "$SETUP" ]]; then
  if ! out="$($SETUP 2>&1)"; then
    echo "$out" | tail -n 10
    if grep -q "refusing" <<<"$out"; then
      echo "$MARK: FAIL $SETUP refused the repository signing key or file: $RECIPE cannot run"; exit 1
    fi
    echo "$MARK: UNKNOWN $SETUP could not set up the repository (network?)"; exit 2
  fi
  echo "$out"
fi

# Each installed package at its version and architecture; for an x86_64
# package, its i686 twin unconstrained. gpg-pubkey is not a package any
# repository serves.
entry() {  # name, then key=value conditions
  local name="$1" kv; shift
  printf "\n[[packages]]\nname = \"%s\"\n" "$name"
  for kv in "$@"; do
    printf "\n[[packages.conditions]]\nkey = \"%s\"\ncomparator = \"=\"\nvalue = \"%s\"\n" "${kv%%=*}" "${kv#*=}"
  done
}
rpm -qa --qf "%{NAME} %{ARCH} %{EPOCHNUM}:%{VERSION}-%{RELEASE}\n" | grep -v "^gpg-pubkey " | sort -u > /tmp/installed
mkdir -p /etc/dnf
{
  echo "version = \"1.0\""
  while read -r name arch evr; do
    entry "$name" "evr=${evr#0:}" "arch=$arch"
  done < /tmp/installed
  awk "\$2 == \"x86_64\" {print \$1}" /tmp/installed | sort -u | comm -23 - <(awk "\$2 == \"i686\" {print \$1}" /tmp/installed | sort -u) |
  while read -r name; do
    entry "$name" "arch=i686"
  done
} > /etc/dnf/versionlock.toml
echo "locked $(wc -l < /tmp/installed) installed packages at their version and architecture"

for attempt in 1 2 3; do
  out="$(dnf5 install --assumeno "${pkgs[@]}" 2>&1)"
  if grep -q "^Nothing to do" <<<"$out"; then
    echo "$MARK: PASS (${#pkgs[@]} requested, all already in the image)"
    exit 0
  fi
  if grep -q "^Transaction Summary" <<<"$out"; then
    # A transaction that resolves is judged by plan_verdict (layer-plan.sh):
    # installs only, every request in it, no i686 package off its x86_64
    # twin. (No apostrophe in this script: it is one single-quoted string.)
    plan_verdict "$MARK" /tmp/installed "${pkgs[@]}" <<<"$out"
    exit $?
  fi
  if grep -qE "^Failed to resolve the transaction|^Problem" <<<"$out"; then
    echo "$out" | tail -n 60
    why="$(grep -E "^Problem|^  - " <<<"$out" | head -n 4 | tr -s " \n" " ")"
    echo "$MARK: FAIL does not resolve: ${why}"
    exit 1
  fi
  echo "attempt $attempt: no verdict from dnf (repositories?):"
  echo "$out" | tail -n 15
  sleep 20
done
echo "$MARK: UNKNOWN dnf gave no verdict in three attempts"
exit 2
'
