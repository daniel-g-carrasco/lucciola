#!/usr/bin/env bash
# Margine Phone Camera — use an Android phone as a webcam, with a GUI.
#
# Ingredients baked here:
#   - v4l2loopback is already built+signed by custom-kernel; this module
#     makes it LOAD at boot with a deterministic device: /dev/video21,
#     labeled "Lucciola Phone Cam". exclusive_caps=1 means apps only see
#     a capture device while a producer is feeding it, so the idle node
#     never clutters camera pickers.
#   - scrcpy from the OFFICIAL release tarball, pinned by version+sha256.
#     Not in Fedora proper (COPR only), and the release bundle ships the
#     matching scrcpy-server, which MUST match the client version.
#   - adb from Fedora android-tools; gstreamer1-plugin-gtk4 for the
#     GUI's embedded preview (Gtk4PaintableSink).
#   - The window is the Phone page of Lucciola System (usr/libexec/margine/
#     system-gui, Camera section of the phone's card; until 2026-10-21 a
#     separate phone-cam-gui); dev.margine.PhoneCam.desktop opens that page.
set ${SET_X:+-x} -eou pipefail
source /ctx/00-common.sh

log "Installing phone-cam dependencies (android-tools, gtk4 gst sink)"
dnf -y install --no-docs --setopt=install_weak_deps=False \
  android-tools gstreamer1-plugin-gtk4 qrencode

SCRCPY_VERSION=5.2
SCRCPY_SHA256=b5a13b73dd82d39dd2816b68e28c2f1ef8944d116b29b21b7f0ffd4cda174a9d
SCRCPY_TAR="scrcpy-linux-x86_64-v${SCRCPY_VERSION}.tar.gz"

log "Installing scrcpy v${SCRCPY_VERSION} from the official release tarball"
curl -fsSL --retry 5 --retry-delay 10 -o "/tmp/${SCRCPY_TAR}" \
  "https://github.com/Genymobile/scrcpy/releases/download/v${SCRCPY_VERSION}/${SCRCPY_TAR}"
echo "${SCRCPY_SHA256}  /tmp/${SCRCPY_TAR}" | sha256sum -c -

mkdir -p /usr/lib/margine/scrcpy
tar xzf "/tmp/${SCRCPY_TAR}" -C /usr/lib/margine/scrcpy --strip-components=1
rm -f "/tmp/${SCRCPY_TAR}"
# The release bundle carries its own adb; prefer the distro one (updated
# by the image) and keep the bundle's server+client together.
rm -f /usr/lib/margine/scrcpy/adb
# Lucciola System starts the bundle's server on the phone itself, and the
# server refuses to run unless it is told its own version. It reads the
# version here (lucciola_system.py, scrcpy_version), so the line above is
# the only place that names it.
echo "${SCRCPY_VERSION}" > /usr/lib/margine/scrcpy/VERSION

cat > /usr/bin/scrcpy <<'WRAP'
#!/usr/bin/env bash
# Margine wrapper: the release-tarball client must run with ITS OWN
# matching scrcpy-server (version-paired protocol).
#
# ADB is load-bearing here: the release client looks for an `adb` NEXT
# TO ITSELF before falling back to PATH, and this install deliberately
# drops the bundled copy in favour of the distro one (kept current by
# image updates). Without the explicit ADB env var the client dies with
# "Command not found: [/usr/lib/margine/scrcpy/adb]" even though adb is
# perfectly installed (field failure 2026-08-09, first run from the
# shipped image).
export ADB=/usr/bin/adb
export SCRCPY_SERVER_PATH=/usr/lib/margine/scrcpy/scrcpy-server
export SCRCPY_ICON_PATH=/usr/lib/margine/scrcpy/scrcpy.png
exec /usr/lib/margine/scrcpy/scrcpy "$@"
WRAP
chmod 0755 /usr/bin/scrcpy

/usr/bin/scrcpy --version >/dev/null || { echo "scrcpy smoke test failed" >&2; exit 1; }
# Assert the wrapper's adb wiring: --list-camera-sizes with no device
# must fail on "no device", NOT on a missing adb binary (the 2026-08-09
# regression). Any other output is fine; the adb-not-found string is not.
camera_probe="$(/usr/bin/scrcpy --list-camera-sizes 2>&1 || true)"
if grep -q "Command not found.*adb" <<<"$camera_probe"; then
  echo "scrcpy cannot find adb — check the ADB env var in the wrapper" >&2
  exit 1
fi
# The smoke test above starts an adb server, which generates a key pair
# in root's home (/var/roothome/.android) and keeps running. Stop it and
# drop the keys: otherwise every system installed from the same build
# shares one adb private key, and the fresh pair made each build moved a
# whole image layer on every update (found 2026-10-03).
/usr/bin/adb kill-server >/dev/null 2>&1 || true
rm -rf /root/.android /var/roothome/.android
log "scrcpy $( /usr/bin/scrcpy --version | head -1 ) installed"
# No RPM owns these files, so the SBOM would not know scrcpy is here
# (review N9): record it (/usr/share/margine/sbom/scrcpy.spdx.json, merged
# into the published SBOM by CI). The release bundle is statically linked
# (FFmpeg, SDL and libusb inside), as the note says.
python3 /ctx/sbom-component.py --name scrcpy --version "${SCRCPY_VERSION}" \
  --supplier "Organization: Genymobile" \
  --url "https://github.com/Genymobile/scrcpy/releases/download/v${SCRCPY_VERSION}/${SCRCPY_TAR}" \
  --sha256 "${SCRCPY_SHA256}" --license Apache-2.0 \
  --purl "pkg:github/Genymobile/scrcpy@v${SCRCPY_VERSION}" \
  --cpe "cpe:2.3:a:genymobile:scrcpy:${SCRCPY_VERSION}:*:*:*:*:*:*:*" \
  --note "Official Linux release bundle, statically linked with FFmpeg, SDL and libusb; the bundled adb is removed, /usr/bin/adb (android-tools RPM) is used." \
  /usr/lib/margine/scrcpy
