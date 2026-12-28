#!/usr/bin/env bash
# How layer-resolve.sh reads dnf's transaction table and judges it
# (.github/scripts/layer-plan.sh), on tables written here:
#   - a request the transaction leaves out is named, and a plain name is not
#     satisfied by the i686 row that a name.i686 request already claims
#     (dnf, asked for libFAudio and libFAudio.i686, installs the i686 build
#     alone: 2026-12-14);
#   - an i686 package off its x86_64 twin's version is named, the twin being
#     the image's package or, for a library the image does not carry, the
#     x86_64 row of the same transaction;
#   - what dnf lists under "Skipping packages" is not installed;
#   - the verdict (plan_verdict, run here on those tables and a fake rpm):
#     its last line and its status. PASS and 0 for a transaction with every
#     request and every i686 package at its twin's version; FAIL and 1 for
#     an i686 package off the image's twin, for one off the twin the layer
#     brings, for a request left out and for a change to an image package;
#   - layer-resolve.sh hands these functions to the container with its
#     script, the two together parse, and the script exits with the
#     verdict's status.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
# shellcheck source=.github/scripts/layer-plan.sh
. "$ROOT/.github/scripts/layer-plan.sh"
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails+1)); fi
}
is() { [[ "$1" == "$2" ]] || { printf '     got: %s\n     want: %s\n' "$1" "$2"; return 1; }; }

# What dnf5 prints, with the builds it passed over at the end. EXPAT and
# LIBFOO are the versions the two i686 builds land at: off their twins
# (the image's expat 2.8.5, the layer's libfoo 1.0) unless set.
plan() {
  cat <<PLAN
Package                Arch    Version              Repository         Size
Installing:
 steam                 i686    0:1.0.0.87-3.fc45    fedora-multimedia    4.0 MiB
 vkBasalt              i686    0:0.3.2.10-9.fc45    fedora               1.8 MiB
 libFAudio             i686    0:25.05-5.fc45       fedora             270.8 KiB
 containerd.io         x86_64  0:2.2.1-1.fc45       docker-ce           30.0 MiB
Installing dependencies:
 glibc                 i686    0:2.42-2.fc45        updates              2.0 MiB
 expat                 i686    ${EXPAT:-0:2.9.0-1.fc45}       updates            300.0 KiB
 libfoo                i686    ${LIBFOO:-0:1.1-1.fc45}         updates             10.0 KiB
 libfoo                x86_64  0:1.0-1.fc45         fedora              10.0 KiB
Installing weak dependencies:
 vkBasalt              x86_64  0:0.3.2.10-9.fc45    fedora               1.8 MiB

Transaction Summary:
 Installing:         9 packages

Total size of inbound packages is 40 MiB. Need to download 40 MiB.
Skipping packages with broken dependencies:
 mesa-libGL            i686    0:26.0.1-1.fc45      updates            500.0 KiB
PLAN
}
rows="$(plan | plan_rows)"

check "the rows: the nine of the transaction, not the build dnf passed over" \
  is "$(grep -c . <<<"$rows") $(grep -c mesa-libGL <<<"$rows" || true)" "9 0"

check "a transaction with every request leaves nothing out" \
  is "$(plan_missing steam vkBasalt.x86_64 vkBasalt.i686 containerd.io <<<"$rows")" ""
check "a plain name beside name.i686 wants a row of its own (libFAudio, 2026-12-14)" \
  is "$(plan_missing steam libFAudio libFAudio.i686 <<<"$rows")" "libFAudio"
check "name.x86_64 is not satisfied by the i686 row" \
  is "$(plan_missing libFAudio.x86_64 libFAudio.i686 <<<"$rows")" "libFAudio.x86_64"
check "name.i686 is not satisfied by the x86_64 row" \
  is "$(plan_missing containerd.io.i686 containerd.io <<<"$rows")" "containerd.io.i686"
check "a plain name takes the only build there is, i686 included (steam)" \
  is "$(plan_missing steam <<<"$rows")" ""
check "a package that is not in the table is named" \
  is "$(plan_missing steam winetricks input-remapper <<<"$rows" | tr '\n' ' ')" "winetricks input-remapper "

# The image: glibc at the version the i686 build lands at, expat one behind,
# no vkBasalt, no libfoo.
cat > "$T/installed" <<'EOF'
glibc x86_64 0:2.42-2.fc45
expat x86_64 0:2.8.5-1.fc45
bash x86_64 0:5.3-1.fc45
tzdata noarch 0:2026c-1.fc45
EOF
check "an i686 package off the image's twin, and one off the twin the layer brings" \
  is "$(plan_skew "$T/installed" <<<"$rows" | sort | tr '\n' '|')" \
     "expat (0:2.9.0-1.fc45, image 0:2.8.5-1.fc45)|libfoo (0:1.1-1.fc45, layer 0:1.0-1.fc45)|"
: > "$T/empty"
check "with no image package to compare, the layer's own twins still count" \
  is "$(plan_skew "$T/empty" <<<"$rows")" "libfoo (0:1.1-1.fc45, layer 0:1.0-1.fc45)"
check "an i686 package without a twin anywhere is not a skew (steam, libFAudio)" \
  bash -c '! grep -qE "^(steam|libFAudio) " <<<"$1"' _ "$(plan_skew "$T/installed" <<<"$rows")"

# The verdict, as layer-resolve.sh gives it for a transaction that
# resolves: the last line printed and the status. rpm, in the container,
# says what the image already has: here, the names in $T/in-image.
rpm() {  # rpm -q NAME | rpm -q --whatprovides NAME
  [[ "$1" == -q ]] || return 2
  [[ "$2" != --whatprovides ]] || return 1
  grep -qx -- "$2" "$T/in-image"
}
: > "$T/in-image"
ASKED=(steam vkBasalt.x86_64 vkBasalt.i686 containerd.io)
verdict() {  # verdict REQUEST...: plan_verdict on $T/plan; status in RC, output in $T/out
  RC=0
  plan_verdict MARGINE-T-RESOLVE "$T/installed" "$@" < "$T/plan" > "$T/out" 2>&1 || RC=$?
}
said() { is "$RC $(tail -n1 "$T/out")" "$1"; }

EXPAT=0:2.8.5-1.fc45 LIBFOO=0:1.0-1.fc45 plan > "$T/plan"
verdict "${ASKED[@]}"
check "verdict: every request, every i686 package at its twin's version: PASS, 0" \
  said "0 MARGINE-T-RESOLVE: PASS (4 requested, 9 packages to install, 6 of them i686, none off its twin version, 40 MiB)"
LIBFOO=0:1.0-1.fc45 plan > "$T/plan"
verdict "${ASKED[@]}"
check "verdict: an i686 package off the image's twin: FAIL, 1, the pair named" \
  said "1 MARGINE-T-RESOLVE: FAIL 1 i686 package(s) off their twin version (rpm-ostree may refuse the pair): expat (0:2.9.0-1.fc45, image 0:2.8.5-1.fc45)"
check "  and no PASS line anywhere in what it printed" bash -c '! grep -q ": PASS" "$1"' _ "$T/out"
EXPAT=0:2.8.5-1.fc45 plan > "$T/plan"
verdict "${ASKED[@]}"
check "verdict: an i686 package off the twin the layer brings: FAIL, 1, the pair named" \
  said "1 MARGINE-T-RESOLVE: FAIL 1 i686 package(s) off their twin version (rpm-ostree may refuse the pair): libfoo (0:1.1-1.fc45, layer 0:1.0-1.fc45)"
plan > "$T/plan"
verdict "${ASKED[@]}"
check "verdict: both: FAIL, 1, one line per pair above the verdict" \
  bash -c '[ "$1" = 1 ] && grep -qx "  expat (0:2.9.0-1.fc45, image 0:2.8.5-1.fc45)" "$2" && grep -qx "  libfoo (0:1.1-1.fc45, layer 0:1.0-1.fc45)" "$2" &&
           tail -n1 "$2" | grep -q "^MARGINE-T-RESOLVE: FAIL 2 i686 package(s) off their twin version"' _ "$RC" "$T/out"

EXPAT=0:2.8.5-1.fc45 LIBFOO=0:1.0-1.fc45 plan > "$T/plan"
verdict "${ASKED[@]}" winetricks
check "verdict: a request the transaction leaves out: FAIL, 1" \
  said "1 MARGINE-T-RESOLVE: FAIL dnf would leave out winetricks: not installable against this image"
echo winetricks > "$T/in-image"
verdict "${ASKED[@]}" winetricks
check "verdict: a request that is already in the image is not left out: PASS, 0" \
  bash -c '[ "$1" = 0 ] && tail -n1 "$2" | grep -q "^MARGINE-T-RESOLVE: PASS (5 requested, "' _ "$RC" "$T/out"
: > "$T/in-image"
{ EXPAT=0:2.8.5-1.fc45 LIBFOO=0:1.0-1.fc45 plan | sed '/^Transaction Summary/,$d'
  printf 'Upgrading:\n glib2                 x86_64  0:2.88.1-1.fc45      updates              3.0 MiB\n   replacing glib2     x86_64  0:2.88.0-1.fc45      <unknown>            3.0 MiB\n\nTransaction Summary:\n Installing:         9 packages\n Upgrading:          1 package\n'
} > "$T/plan"
verdict "${ASKED[@]}"
check "verdict: a transaction that changes an image package: FAIL, 1" \
  bash -c '[ "$1" = 1 ] && tail -n1 "$2" | grep -q "^MARGINE-T-RESOLVE: FAIL the layer would change image packages: Upgrading:"' _ "$RC" "$T/out"

# Without the inventory every i686 row lacks an image twin: the check on
# the pairs would pass on the layer alone, so the verdict is FAIL.
EXPAT=0:2.8.5-1.fc45 LIBFOO=0:1.0-1.fc45 plan > "$T/plan"
mv "$T/installed" "$T/installed.kept"
verdict "${ASKED[@]}"
check "verdict: no inventory of the image: FAIL, 1" \
  bash -c '[ "$1" = 1 ] && tail -n1 "$2" | grep -q "^MARGINE-T-RESOLVE: FAIL the package inventory of the image .* is missing or empty"' _ "$RC" "$T/out"
: > "$T/installed"
verdict "${ASKED[@]}"
check "verdict: an empty inventory of the image: FAIL, 1" \
  bash -c '[ "$1" = 1 ] && tail -n1 "$2" | grep -q "^MARGINE-T-RESOLVE: FAIL the package inventory of the image .* is missing or empty"' _ "$RC" "$T/out"
mv "$T/installed.kept" "$T/installed"
if [ "$(id -u)" != 0 ]; then
  chmod 000 "$T/installed"
  verdict "${ASKED[@]}"
  check "verdict: an inventory awk cannot read: FAIL, 1" \
    bash -c '[ "$1" = 1 ] && tail -n1 "$2" | grep -q "^MARGINE-T-RESOLVE: FAIL the i686 twins could not be compared"' _ "$RC" "$T/out"
  chmod 644 "$T/installed"
fi

# layer-resolve.sh: the functions travel with the script. A podman that
# keeps what it was asked to run shows the two parse as one.
mkdir "$T/bin"
cat > "$T/bin/podman" <<'SH'
#!/bin/sh
for a; do last="$a"; done
printf '%s\n' "$last" > "$PODMAN_SCRIPT"
SH
chmod +x "$T/bin/podman"
PODMAN_SCRIPT="$T/script" PATH="$T/bin:$PATH" bash "$ROOT/.github/scripts/layer-resolve.sh" localhost/none gaming-native
check "the container's script starts with the table reader and parses" \
  bash -c 'grep -q "^plan_missing() {" "$1" && grep -q "^plan_verdict() {" "$1" && grep -q "^set -uo pipefail" "$1" && bash -n "$1"' _ "$T/script"
check "  a transaction that resolves gets plan_verdict's verdict, and the script exits with its status" \
  bash -c '[ "$(grep -A1 -F "    plan_verdict \"\$MARK\" /tmp/installed \"\${pkgs[@]}\" <<<\"\$out\"" "$1" | tail -n1)" = "    exit \$?" ]' _ "$T/script"
check "  and nothing else in the script says PASS for a transaction with packages to install" \
  bash -c '[ "$(grep -c "echo \".*: PASS" "$1")" = 2 ] && grep -q "PASS (\${#pkgs\[@\]} requested, all already in the image)" "$1"' _ "$T/script"

[ "$fails" = 0 ] && echo "layer-resolve: all checks passed" || { echo "layer-resolve: $fails check(s) failed"; exit 1; }
