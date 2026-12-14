#!/usr/bin/env bash
# How layer-resolve.sh reads dnf's transaction table
# (.github/scripts/layer-plan.sh), on tables written here:
#   - a request the transaction leaves out is named, and a plain name is not
#     satisfied by the i686 row that a name.i686 request already claims
#     (dnf, asked for libFAudio and libFAudio.i686, installs the i686 build
#     alone: 2026-12-14);
#   - an i686 package off its x86_64 twin's version is named, the twin being
#     the image's package or, for a library the image does not carry, the
#     x86_64 row of the same transaction;
#   - what dnf lists under "Skipping packages" is not installed;
#   - layer-resolve.sh hands these functions to the container with its
#     script, and the two together parse.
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

# What dnf5 prints, with the builds it passed over at the end.
plan() {
  cat <<'PLAN'
Package                Arch    Version              Repository         Size
Installing:
 steam                 i686    0:1.0.0.87-3.fc45    fedora-multimedia    4.0 MiB
 vkBasalt              i686    0:0.3.2.10-9.fc45    fedora               1.8 MiB
 libFAudio             i686    0:25.05-5.fc45       fedora             270.8 KiB
 containerd.io         x86_64  0:2.2.1-1.fc45       docker-ce           30.0 MiB
Installing dependencies:
 glibc                 i686    0:2.42-2.fc45        updates              2.0 MiB
 expat                 i686    0:2.9.0-1.fc45       updates            300.0 KiB
 libfoo                i686    0:1.1-1.fc45         updates             10.0 KiB
 libfoo                x86_64  0:1.0-1.fc45         fedora              10.0 KiB
Installing weak dependencies:
 vkBasalt              x86_64  0:0.3.2.10-9.fc45    fedora               1.8 MiB

Transaction Summary:
 Installing:         9 packages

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
  bash -c 'grep -q "^plan_missing() {" "$1" && grep -q "^set -uo pipefail" "$1" && bash -n "$1"' _ "$T/script"
check "  and uses it for what is left out and for the twins" \
  bash -c 'grep -q "plan_missing \"\${pkgs\[@\]}\"" "$1" && grep -q "plan_skew /tmp/installed" "$1"' _ "$T/script"
check "  a requested build that is already in the image is not left out" \
  grep -q 'rpm -q "$p" >/dev/null 2>&1 && continue' "$T/script"

[ "$fails" = 0 ] && echo "layer-resolve: all checks passed" || { echo "layer-resolve: $fails check(s) failed"; exit 1; }
