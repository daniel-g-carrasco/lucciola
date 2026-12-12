#!/usr/bin/env bash
# Build the umbriel and xdg-desktop-portal-umbriel RPMs from their pinned
# release tags (the Containerfile's umbriel-rpm stage), into /out. Each
# archive is GitHub's archive of the tag, checked against its sha256 before
# rpmbuild runs; the specs say the rest.
set -euo pipefail
: "${UMBRIEL_VERSION:?must be set (the pinned umbriel tag, without the v)}"
: "${UMBRIEL_SHA256:?must be set (sha256 of the tag archive)}"
: "${UMBRIEL_PORTAL_VERSION:?must be set (the pinned xdg-desktop-portal-umbriel tag, without the v)}"
: "${UMBRIEL_PORTAL_SHA256:?must be set (sha256 of the tag archive)}"
log() { echo "[umbriel-rpm] $*"; }
TOP=/tmp/rpmbuild
OUT=/out
mkdir -p "$TOP/SOURCES" "$OUT"
dnf5 -y --setopt=install_weak_deps=False install rpm-build

# Saved as <repo>-<version>.tar.gz, the name each spec's Source0 gives it:
# both tag archives are v<version>.tar.gz upstream.
fetch() {  # fetch REPO VERSION SHA256
  local url="https://github.com/noctalia-dev/$1/archive/refs/tags/v$2.tar.gz"
  local file="$TOP/SOURCES/$1-$2.tar.gz"
  log "source: $url"
  curl --fail --silent --show-error --location --retry 5 --retry-all-errors --retry-delay 15 \
    -o "$file" "$url"
  echo "$3  $file" | sha256sum -c -
}

build() {  # build SPEC DEFINES...
  local spec="$1"; shift
  local defines=()
  for d in "$@"; do defines+=(--define "$d"); done
  mapfile -t deps < <(rpmspec -q --buildrequires "${defines[@]}" "$spec")
  dnf5 -y --setopt=install_weak_deps=False install "${deps[@]}"
  rpmbuild -bb --define "_topdir $TOP" "${defines[@]}" \
    --define "_buildhost lucciola-build" \
    --define "source_date_epoch_from_changelog 1" \
    --define "use_source_date_epoch_as_buildtime 1" \
    --define "clamp_mtime_to_source_epoch 1" "$spec"
}

fetch umbriel "$UMBRIEL_VERSION" "$UMBRIEL_SHA256"
fetch xdg-desktop-portal-umbriel "$UMBRIEL_PORTAL_VERSION" "$UMBRIEL_PORTAL_SHA256"
cp /src/0001-sdr-transfer-for-staged-sdr-mapping.patch \
   /src/0002-srgb-tagged-like-untagged-under-sdr-mapping.patch \
   /src/0003-vcgt-stays-with-the-gamma-ramp.patch "$TOP/SOURCES/"

build /src/umbriel.spec "umbriel_version $UMBRIEL_VERSION"
# the portal requires the umbriel package: install the one just built
dnf5 -y --setopt=install_weak_deps=False install "$TOP"/RPMS/*/umbriel-"$UMBRIEL_VERSION"-*.rpm
build /src/xdg-desktop-portal-umbriel.spec "portal_version $UMBRIEL_PORTAL_VERSION"

shopt -s nullglob
rpms=("$TOP"/RPMS/*/umbriel-"$UMBRIEL_VERSION"-*.rpm
      "$TOP"/RPMS/*/xdg-desktop-portal-umbriel-"$UMBRIEL_PORTAL_VERSION"-*.rpm)
(( ${#rpms[@]} == 2 )) || { echo "ERROR: expected two RPMs, got: ${rpms[*]:-none}" >&2; exit 1; }
cp "${rpms[@]}" "$OUT/"
for r in "${rpms[@]}"; do
  log "built $(basename "$r")"
  rpm -qlp "$r"
done
