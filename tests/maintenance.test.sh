#!/usr/bin/env bash
# Run only against fake devices, service units and a fake Secret Service.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
SF=build_files/system_files/usr
export HOME="$T" XDG_CONFIG_HOME="$T/config" PATH="$T/bin:$PATH"
mkdir "$T/bin"
cat > "$T/bin/busctl" <<'STUB'
#!/usr/bin/env bash
echo called >> "$HOME/calls"
case "$REPLY_TYPE" in
  fail) exit 1 ;;
  *) echo "$REPLY_TYPE" ;;
esac
STUB
for tool in systemctl flatpak rpm-ostree; do
  printf '#!/bin/sh\necho "$0 $*" >> "$HOME/log"\n' > "$T/bin/$tool"
done
chmod +x "$T"/bin/*
for reply in 'b true' 'b false' 's false' fail; do
  : > "$T/calls"
  REPLY_TYPE="$reply" bash "$SF/bin/lucciola-keyring" status > "$T/out"
  [[ $(wc -l < "$T/calls") == 1 ]]
  case "$reply" in
    'b true') grep -Fq 'keyring: LOCKED' "$T/out" ;;
    'b false') grep -Fq 'keyring: unlocked' "$T/out" ;;
    *) grep -Fq 'did not answer' "$T/out" ;;
  esac
done
# No root commands, no access to the user's service manager.
sed -e 's|/dev/uinput|$HOME/input|g' -e 's|/dev/uhid|$HOME/gamepad|g' \
    -e 's|/var/lib/flatpak/app|$HOME/apps|g' -e 's/"$EUID" != 0/1 != 0/' \
    "$SF/libexec/lucciola/feature" > "$T/f"
sunshine() { bash "$T/f" sunshine "$@"; }
sunshine status > "$T/out"
grep -q 'cannot access virtual input' "$T/out"
ln -s /dev/null "$T/input"
sunshine status > "$T/out"
grep -q 'gamepad emulation needs UHID' "$T/out"
ln -s /dev/null "$T/gamepad"
sunshine status > "$T/out"
grep -qx 'state=installed' "$T/out"
app=dev.lizardbyte.app.Sunshine
service="app-$app.service"
src="$T/apps/$app/current/active/files/share/sunshine/systemd/user/$service"
dest="$XDG_CONFIG_HOME/systemd/user/$service"
mkdir -p "$(dirname "$src")"
touch "$src"
sunshine setup-user
sunshine setup-user
[[ $(readlink "$dest") == "$src" ]]
sunshine remove-user
[[ ! -L "$dest" && -e "$src" ]]
echo personal > "$dest"
sunshine setup-user
sunshine remove-user
grep -qx personal "$dest"
if grep -E 'additional-(un)?install.sh|60-sunshine.rules|uinput.conf' "$T/f" "$SF/libexec/margine/system-gui" build_files/60-custom.just; then exit 1; fi
# Exercise the exact image filter without running the removal commands.
eval "$(sed -n '/^QEMU_KEEP=/p; /^trim_family() {/,/^}/p' build_files/12-base-trim/install.sh)"
for pkg in qemu-user-static qemu-system-ppc edk2-aarch64 wine-core mingw32-gcc cockpit-ws; do
  trim_family "$pkg"
done
for pkg in qemu-img qemu-system-x86-core qemu-user-static-arm edk2-ovmf libvirt; do
  if trim_family "$pkg"; then exit 1; fi
done
# Read GDM settings without the personal profile. Reject unreadable values.
eval "$(sed -n '/^gdm_setting() {/,/^}/p' build_files/40-spec-scripts/scripts/validate-margine-system)"
gsettings() {
  [[ "$DCONF_PROFILE" == gdm && "$XDG_CONFIG_HOME" == /dev/null && "$GSETTINGS_BACKEND" == dconf ]] || return 1
  case "$2" in
    missing) return 1 ;;
    bad) echo false ;;
    *) echo "'file:///background with spaces'" ;;
  esac
}
[[ "$(gdm_setting picture uri)" == "file:///background with spaces" ]]
if gdm_setting missing || gdm_setting bad; then exit 1; fi
# Exercise the validator's live image check, including deployment selection.
validator=build_files/40-spec-scripts/scripts/validate-margine-system
image_check=$(sed -n '/^EXPECTED_GHCR_IMAGE=/p; /^BOOTED_IMAGE=/,/^fi  # IS_LIVE/{ /^fi  # IS_LIVE/!p; }' "$validator")
rpm-ostree() {
  printf '{"deployments":[{"staged":true,"container-image-reference":"%s"},{"booted":true,"container-image-reference":"%s"}]}\n' "$staged" "$booted"
}
bootc() { printf '{"status":{"booted":{"image":{"image":{"image":"%s"}}}}}\n' "$fallback"; }
ok() { echo PASS; }
bad() { echo FAIL; }
warn() { echo WARN; }
check_image() {
  local booted=$1 expected=$2 fallback=${3:-} staged=other/image:stable result
  [[ "$expected" == PASS ]] || staged="$repo:stable"
  result=$(eval "$image_check")
  if [[ "$result" != "$expected" ]]; then
    echo "expected $expected for '$booted', got '$result'" >&2
    exit 1
  fi
}
repo=ghcr.io/daniel-g-carrasco/lucciola
printf -v digest 'sha256:%064d' 1
check_image "ostree-unverified-registry:$repo@$digest" PASS
check_image "ostree-image-signed:docker://$repo:stable" PASS
check_image "ostree-unverified-image:docker://$repo:fedora-kernel" PASS
check_image "ostree-unverified-registry:$repo:stable" PASS
check_image "$repo" PASS
check_image "$repo:stable@$digest" PASS
check_image "" WARN
( image_check=${image_check//\$EUID/0}; check_image "" PASS "$repo@$digest" )
check_image "ostree-unverified-registry:$repo-other@$digest" FAIL
check_image "ostree-image-signed:docker://other.example/$repo:stable" FAIL
check_image "other://$repo:stable" FAIL
check_image "ostree-image-signed:docker://$repo:stable/foo" FAIL
check_image "ostree-unverified-registry:$repo@sha256:abc" FAIL
# Every version the Containerfile pins must be one Renovate reads, with its own
# expression: luminous and the greeter had none, and nobody was told of
# luminous 0.1.22 for seven weeks (2026-12-30).
python3 -I - <<'PY'
import re, sys
containerfile = open("Containerfile").read()
renovate = open(".github/renovate.json5").read()
# JSON5 doubles the backslashes; Renovate's named groups are (?P<name>...) here.
expressions = [e.replace("\\\\", "\\").replace("(?<", "(?P<") for e in re.findall(r"'(# renovate: depName=[^']+)'", renovate)]
followed = {re.search(r"ARG (\w+)=", m[0])[1] for e in expressions for m in re.finditer(e, containerfile)}
pinned = re.findall(r"^ARG ([A-Z_]+_(?:VERSION|VR))=\d+\.\d+\.\d+", containerfile, re.M)
missing = [name for name in pinned if name not in followed]
if not pinned or missing:
    sys.exit(f"pinned in the Containerfile without a renovate line: {missing or 'nothing found'}")
PY
echo "maintenance checks passed"
