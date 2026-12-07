#!/usr/bin/env bash
# retroarch-data (/usr/libexec/lucciola/retroarch-data) against fake curl,
# rpm and margine-notify, in throwaway homes: nothing happens without the
# native RetroArch; the missing pieces land in the folders RetroArch reads
# by default, retroarch.cfg written as RetroArch writes it or absent; a second
# run downloads nothing; a RetroArch update refreshes Lucciola's pieces over
# what is there; a folder the user moved in retroarch.cfg, or filled, is
# left alone, and so is a core of their own; the system's cores are linked
# and the links of a core that left go; curl is asked for HTTPS and TLS 1.2
# only; archives too big, too big unpacked, with a path out of the folder,
# an absolute path or a link are refused; without a network it fails, one
# notification after three timer runs, and recovers; never as root.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RD="$ROOT/lucciola/system_files/usr/libexec/lucciola/retroarch-data"
UNITS="$ROOT/lucciola/system_files/usr/lib/systemd/user"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" 2>/dev/null; fails=$((fails+1)); fi
}

mkdir -p "$T/bin" "$T/srv" "$T/usr/bin" "$T/cores"
touch "$T/usr/bin/retroarch"
for c in mgba nestopia gambatte; do echo so > "$T/cores/${c}_libretro.so"; echo ini > "$T/cores/$c.libretro"; done

# mkzip <archive> <entry>...: NAME=TEXT a file, NAME/ a folder,
# link:NAME=TARGET a symbolic link, zeros:NAME=BYTES a file of zeros.
mkzip() {
  python3 -I - "$@" <<'PY'
import stat, sys, zipfile
out, entries = sys.argv[1], sys.argv[2:]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for e in entries:
        if e.startswith("link:"):
            name, target = e[5:].split("=", 1)
            i = zipfile.ZipInfo(name); i.external_attr = (stat.S_IFLNK | 0o777) << 16
            z.writestr(i, target)
        elif e.startswith("zeros:"):
            name, n = e[6:].split("=", 1)
            z.writestr(name, b"\0" * int(n))
        elif e.endswith("/"):
            z.writestr(zipfile.ZipInfo(e), b"")
        else:
            name, text = e.split("=", 1)
            z.writestr(name, text)
PY
}
good_server() {
  rm -rf "${T:?}/srv"; mkdir -p "$T/srv"
  mkzip "$T/srv/info.zip" "mgba_libretro.info=display_name = \"mGBA\"" "nestopia_libretro.info=x"
  mkzip "$T/srv/autoconfig.zip" "udev/" "udev/Xbox Controller.cfg=xbox" "sdl2/Pad.cfg=pad"
  mkzip "$T/srv/database-rdb.zip" "Nintendo - Game Boy Advance.rdb=rdb"
  mkzip "$T/srv/assets.zip" "COPYING=gpl" "ozone/png/icons/folder.png=png" "xmb/monochrome/png/core.png=png"
}

cat > "$T/bin/curl" <<'SH'
#!/bin/sh
# Records every call; copies the archive named by the URL from the fake
# server; --max-filesize is ignored, as for a server that sends no length.
echo "curl $*" >> "$FAKE_LOG"
[ -e "$FAKE_OFFLINE" ] && { echo "curl: (6) Could not resolve host" >&2; exit 6; }
out=""; url=""
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift ;; --proto|--proto-redir|--max-filesize|--connect-timeout|--max-time|--retry|--retry-delay) shift ;; -*) ;; *) url=$1 ;; esac; shift; done
src="$FAKE_SRV/${url##*/}"
[ -f "$src" ] || exit 22
cp "$src" "$out"
SH
cat > "$T/bin/rpm" <<'SH'
#!/bin/sh
# rpm -qf --qf FORMAT PATH
echo "$FAKE_RPM"
SH
cat > "$T/bin/notify" <<'SH'
#!/bin/sh
echo "notify $*" >> "$FAKE_LOG"
SH
chmod +x "$T/bin/"*

H=""
newhome() { H="$T/home-$1"; rm -rf "$H"; mkdir -p "$H"; : > "$T/log"; rm -f "$T/offline"; }
run() {  # run <args...>; RC, output in $T/out
  RC=0
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$H" FAKE_LOG="$T/log" FAKE_SRV="$T/srv" FAKE_OFFLINE="$T/offline" \
    FAKE_RPM="${RPM_ANSWER:-RetroArch 1.22.2-3.fc45}" \
    RETROARCH_DATA_BIN="$T/usr/bin/retroarch" RETROARCH_DATA_CORES="$T/cores" \
    RETROARCH_DATA_URL="https://fake/assets/frontend" RETROARCH_DATA_NOTIFY="$T/bin/notify" \
    ${MAXDL:+RETROARCH_DATA_MAX_DOWNLOAD=$MAXDL} ${MAXUN:+RETROARCH_DATA_MAX_UNPACKED=$MAXUN} \
    python3 "$RD" "$@" > "$T/out" 2>&1 || RC=$?
}
downloads() { grep -c '^curl ' "$T/log" || true; }
# retroarch.cfg as RetroArch 1.22 writes it on its first exit.
ra_cfg() {
  mkdir -p "$H/.config/retroarch"
  cat > "$H/.config/retroarch/retroarch.cfg" <<'EOF'
assets_directory = "~/.config/retroarch/assets"
content_database_path = "~/.config/retroarch/database/rdb"
joypad_autoconfig_dir = "~/.config/retroarch/autoconfig"
libretro_directory = "~/.config/retroarch/cores"
libretro_info_path = "~/.config/retroarch/cores"
config_save_on_exit = "true"
EOF
  mkdir -p "$H/.config/retroarch/"{assets,autoconfig,cores,database}
}
RA() { echo "$H/.config/retroarch"; }
good_server

# Not the native package: nothing at all.
newhome none; RPM_ANSWER="retroarch 1.22.2-1.fc45" run sync --timer
check "Fedora's retroarch, not negativo17's: nothing downloaded, rc 0 ($RC)" bash -c "[ $RC = 0 ] && [ \"\$(grep -c '^curl ' '$T/log' || true)\" = 0 ] && [ ! -e '$H/.config/retroarch' ]"
rm "$T/usr/bin/retroarch"; newhome nobin; run sync --timer
check "no /usr/bin/retroarch: nothing downloaded" bash -c "[ $RC = 0 ] && [ ! -s '$T/log' ]"
touch "$T/usr/bin/retroarch"

# A user who already started RetroArch (the usual case on an installed laptop): the cfg on the defaults, empty folders.
newhome owner; ra_cfg; run sync --timer
check "sync: rc 0 ($RC), four archives downloaded" bash -c "[ $RC = 0 ] && [ \"\$(grep -c '^curl ' '$T/log')\" = 4 ]"
check "the menu icons land in assets_directory" bash -c "[ -f '$(RA)/assets/ozone/png/icons/folder.png' ] && [ -f '$(RA)/assets/xmb/monochrome/png/core.png' ]"
check "controller profiles in autoconfig, databases in database/rdb, core information in cores" bash -c "[ -f '$(RA)/autoconfig/udev/Xbox Controller.cfg' ] && [ -f '$(RA)/database/rdb/Nintendo - Game Boy Advance.rdb' ] && [ -f '$(RA)/cores/mgba_libretro.info' ]"
check "the system's cores are linked into the cores folder, not the .libretro files" bash -c "[ \"\$(readlink '$(RA)/cores/mgba_libretro.so')\" = '$T/cores/mgba_libretro.so' ] && [ -L '$(RA)/cores/gambatte_libretro.so' ] && ! ls '$(RA)/cores/'*.libretro 2>/dev/null"
check "retroarch.cfg is not written" bash -c "grep -qx 'config_save_on_exit = \"true\"' '$(RA)/retroarch.cfg' && [ \"\$(wc -l < '$(RA)/retroarch.cfg')\" = 6 ]"
check "curl: HTTPS only, TLS 1.2 or newer, no redirect to HTTP, a size cap" bash -c "grep -q -- '--proto =https --tlsv1.2' '$T/log' && grep -q -- '--proto-redir =https' '$T/log' && grep -q -- '--max-filesize 268435456' '$T/log' && [ \"\$(grep -c -- '--proto =https --tlsv1.2' '$T/log')\" = 4 ]"
check "no temporary folder left behind" bash -c "! ls -d '$(RA)'/.lucciola-download-* 2>/dev/null"
check "the stamp names each piece and the RetroArch it was for" bash -c "grep -qx 'piece.assets=1.22.2-3.fc45' '$H/.local/state/lucciola/retroarch-data' && grep -qx 'piece.info=1.22.2-3.fc45' '$H/.local/state/lucciola/retroarch-data'"
: > "$T/log"; run sync --timer
check "second run: nothing downloaded (rc $RC)" bash -c "[ $RC = 0 ] && [ ! -s '$T/log' ]"
run status
check "status: Lucciola's pieces and the linked cores" bash -c "grep -q 'assets: downloaded by Lucciola' '$T/out' && grep -q 'cores: 3 of the system' '$T/out'"

# A RetroArch update: Lucciola's pieces again, over what is there.
echo mine > "$(RA)/autoconfig/udev/My pad.cfg"
mkzip "$T/srv/autoconfig.zip" "udev/Xbox Controller.cfg=xbox2"
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run sync --timer
check "after a RetroArch update its four pieces are downloaded again" bash -c "[ $RC = 0 ] && [ \"\$(grep -c '^curl ' '$T/log')\" = 4 ] && grep -qx xbox2 '$(RA)/autoconfig/udev/Xbox Controller.cfg'"
check "a refresh keeps the user's own files beside Lucciola's" grep -qx mine "$(RA)/autoconfig/udev/My pad.cfg"
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run refresh
check "refresh downloads Lucciola's pieces again" bash -c "[ $RC = 0 ] && [ \"\$(grep -c '^curl ' '$T/log')\" = 4 ]"
good_server

# A core leaves the system; the user's own core and link stay.
rm "$T/cores/gambatte_libretro.so"; echo own > "$(RA)/cores/nestopia_libretro.so.tmp"
rm "$(RA)/cores/nestopia_libretro.so"; mv "$(RA)/cores/nestopia_libretro.so.tmp" "$(RA)/cores/nestopia_libretro.so"
ln -s /elsewhere/fceumm_libretro.so "$(RA)/cores/fceumm_libretro.so"
run sync --timer
check "the link of a core that left the system goes" bash -c "[ ! -L '$(RA)/cores/gambatte_libretro.so' ]"
check "a core of the user's own is never replaced by a link" bash -c "[ ! -L '$(RA)/cores/nestopia_libretro.so' ] && grep -qx own '$(RA)/cores/nestopia_libretro.so'"
check "a link of the user's own stays, even dangling" bash -c "[ -L '$(RA)/cores/fceumm_libretro.so' ]"
echo so > "$T/cores/gambatte_libretro.so"

# No retroarch.cfg yet (RetroArch never started): the same default folders.
newhome fresh; run sync
check "no retroarch.cfg: everything lands in the default folders" bash -c "[ $RC = 0 ] && [ -f '$(RA)/assets/COPYING' ] && [ -f '$(RA)/cores/mgba_libretro.info' ] && [ -L '$(RA)/cores/mgba_libretro.so' ]"

# Folders the user moved, or filled.
newhome moved; ra_cfg
mkdir -p "$H/Games/ra-assets" "$H/Games/ra-cores"
sed -i 's|^assets_directory = .*|assets_directory = "~/Games/ra-assets"|; s|^libretro_directory = .*|libretro_directory = "~/Games/ra-cores"|' "$(RA)/retroarch.cfg"
run sync --timer
check "a moved assets_directory: no assets downloaded, neither there nor in the default" bash -c "[ $RC = 0 ] && ! grep -q 'assets.zip' '$T/log' && [ -z \"\$(ls -A '$H/Games/ra-assets')\" ] && [ -z \"\$(ls -A '$(RA)/assets')\" ]"
check "a moved libretro_directory: no core links anywhere" bash -c "[ -z \"\$(ls -A '$H/Games/ra-cores')\" ] && ! ls '$(RA)/cores/'*.so 2>/dev/null"
check "the other pieces still arrive" bash -c "[ -f '$(RA)/database/rdb/Nintendo - Game Boy Advance.rdb' ]"
run status; check "status: the moved folder is named as left alone" grep -q 'assets: moved in retroarch.cfg' "$T/out"

newhome filled; ra_cfg; echo theirs > "$(RA)/assets/COPYING"
run sync --timer
check "assets filled by someone else: not downloaded, not touched" bash -c "[ $RC = 0 ] && ! grep -q 'assets.zip' '$T/log' && grep -qx theirs '$(RA)/assets/COPYING' && [ ! -e '$(RA)/assets/ozone' ]"
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run sync --timer
check "...and not after a RetroArch update either" bash -c "! grep -q 'assets.zip' '$T/log' && grep -qx theirs '$(RA)/assets/COPYING'"

# No network: fails, one notification after three timer runs, then recovers.
newhome offline; ra_cfg; touch "$T/offline"
run sync --timer
check "offline: rc 1 ($RC), the retry command named, nothing placed" bash -c "[ $RC = 1 ] && grep -q 'ujust lucciola-retroarch-data' '$T/out' && [ ! -e '$(RA)/assets/COPYING' ]"
check "offline: the system's cores are linked anyway" bash -c "[ -L '$(RA)/cores/mgba_libretro.so' ]"
run sync --timer
check "two failed runs: no notification yet" bash -c "! grep -q '^notify' '$T/log'"
run sync --timer; run sync --timer
check "after three failed runs: one notification, without buttons" bash -c "[ \"\$(grep -c '^notify' '$T/log')\" = 1 ] && grep -q 'ujust lucciola-retroarch-data' '$T/log'"
rm -f "$T/offline"; : > "$T/log"; run sync --timer
check "back online: everything arrives, the failure count is reset" bash -c "[ $RC = 0 ] && [ -f '$(RA)/assets/COPYING' ] && ! grep -q '^failures=' '$H/.local/state/lucciola/retroarch-data'"

# Hostile or oversized archives: refused, nothing outside the folder.
bad() {  # bad <label> <entries...>: info.zip replaced, a fresh home, one sync
  newhome "bad-$1"; ra_cfg; good_server; shift
  mkzip "$T/srv/info.zip" "$@"
  run sync --timer
}
bad slip "ok_libretro.info=x" "../../escaped=x"
check "a path out of the folder is refused (rc $RC), nothing written" bash -c "[ $RC = 1 ] && [ ! -e '$H/.config/escaped' ] && [ ! -e '$(RA)/escaped' ] && [ ! -e '$(RA)/cores/ok_libretro.info' ] && grep -q 'unsafe name' '$T/out'"
check "...the other pieces still arrive" bash -c "[ -f '$(RA)/assets/COPYING' ]"
bad abs "/tmp/retroarch-data-abs-$$=x"
check "an absolute path is refused" bash -c "[ $RC = 1 ] && [ ! -e '/tmp/retroarch-data-abs-$$' ] && grep -q 'unsafe name' '$T/out'"
bad link "link:evil_libretro.info=/etc/passwd"
check "a link in the archive is refused" bash -c "[ $RC = 1 ] && [ ! -e '$(RA)/cores/evil_libretro.info' ] && grep -q 'not a plain file' '$T/out'"
MAXUN=2048 bad bomb "zeros:big_libretro.info=4096"
check "an archive that unpacks beyond the cap is refused" bash -c "[ $RC = 1 ] && [ ! -e '$(RA)/cores/big_libretro.info' ] && grep -q 'unpack to more than' '$T/out'"
newhome corrupt; ra_cfg; good_server
python3 -I - "$T/srv/info.zip" <<'PY2'
import sys, zipfile
p = sys.argv[1]
with zipfile.ZipFile(p, "w", zipfile.ZIP_STORED) as z:
    z.writestr("mgba_libretro.info", "display_name = mGBA")
b = bytearray(open(p, "rb").read())
b[b.index(b"display_name")] ^= 0xFF  # the stored text no longer matches its CRC
open(p, "wb").write(bytes(b))
PY2
run sync --timer
check "a corrupt archive fails cleanly (rc $RC), nothing half-placed, the rest arrives" bash -c "[ $RC = 1 ] && ! grep -q Traceback '$T/out' && ! ls '$(RA)/cores/'*.info 2>/dev/null && [ -f '$(RA)/assets/COPYING' ] && ! ls -d '$(RA)'/.lucciola-download-* 2>/dev/null"
newhome big; ra_cfg; good_server
MAXDL=200 run sync --timer
check "a download beyond the cap is refused, even when the server sends no length" bash -c "[ $RC = 1 ] && [ ! -e '$(RA)/assets/COPYING' ] && grep -q 'larger than 200 bytes' '$T/out'"
check "the caps can only be lowered from outside" bash -c "grep -q 'MAX_DOWNLOAD = min(MAX_DOWNLOAD' '$RD' && grep -q 'MAX_UNPACKED = min(MAX_UNPACKED' '$RD'"

# Never as root.
newhome root; RC=0
env -i PATH="$T/bin:/usr/bin:/bin" HOME="$H" FAKE_LOG="$T/log" FAKE_SRV="$T/srv" FAKE_RPM="RetroArch 1.22.2-3.fc45" \
  RETROARCH_DATA_BIN="$T/usr/bin/retroarch" RETROARCH_DATA_URL="https://fake/assets/frontend" \
  python3 -c "import os, runpy, sys; os.geteuid = lambda: 0; sys.argv = ['retroarch-data', 'sync']; runpy.run_path('$RD', run_name='__main__')" \
  > "$T/out" 2>&1 || RC=$?
check "never as root (rc $RC)" bash -c "[ $RC != 0 ] && grep -q 'not as root' '$T/out' && [ ! -s '$T/log' ]"

# Wiring: the units, the build, the recipe.
check "the service runs sync --timer, only where /usr/bin/retroarch exists" bash -c "grep -qx 'ExecStart=/usr/libexec/lucciola/retroarch-data sync --timer' '$UNITS/lucciola-retroarch-data.service' && grep -qx 'ConditionPathExists=/usr/bin/retroarch' '$UNITS/lucciola-retroarch-data.service'"
check "the timer: after login, then hourly" bash -c "grep -qx 'OnStartupSec=2min' '$UNITS/lucciola-retroarch-data.timer' && grep -qx 'OnCalendar=hourly' '$UNITS/lucciola-retroarch-data.timer'"
check "the build enables the timer for every user" grep -qx 'systemctl --global enable lucciola-retroarch-data.timer' "$ROOT/lucciola/build.sh"
check "ujust lucciola-retroarch-data passes its action as data" bash -c "grep -q '^lucciola-retroarch-data \$ACTION=\"status\":' '$ROOT/build_files/60-custom.just' && grep -q 'exec /usr/libexec/lucciola/retroarch-data \"\$ACTION\"' '$ROOT/build_files/60-custom.just'"

if (( fails )); then echo "$fails retroarch-data check(s) failed"; exit 1; fi
echo "retroarch-data: all checks passed"
