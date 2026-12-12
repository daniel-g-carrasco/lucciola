#!/usr/bin/env bash
# retroarch-data (/usr/libexec/lucciola/retroarch-data) against fake curl,
# rpm and margine-notify, in throwaway homes: nothing happens without the
# native RetroArch; the missing pieces land in the folders RetroArch reads
# by default, retroarch.cfg written as RetroArch writes it or absent; a second
# run downloads nothing; a RetroArch update refreshes Lucciola's pieces over
# what is there; a folder the user moved in retroarch.cfg, or filled, is
# left alone, and so is a core of their own; the system's cores are linked
# and the links of a core that left go; in a cores folder the user filled
# each core without a description gets its own and nothing else is written,
# RetroArch's cache is marked for a rebuild, a refresh renews Lucciola's
# files only, and what libretro does not have is not asked again; curl is asked for HTTPS and TLS 1.2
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
    RETROARCH_DATA_BIN="$T/usr/bin/retroarch" RETROARCH_DATA_CORES="${SYSCORES:-$T/cores}" \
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
check "no cache of RetroArch's there: no marker for it" bash -c "[ ! -e '$(RA)/cores/core_info.refresh' ]"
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

# The cores folder of a user who downloaded cores with RetroArch before
# Lucciola linked the system's (2026-12-13): their .so and .info and
# RetroArch's cache are there, the five linked cores had no description and
# "Load Core" listed them as bare file names.
SYSCORES="$T/cores5"; mkdir "$SYSCORES"
SYS="desmume2015 gw handy nestopia pcsx_rearmed"; OWN="gambatte mesen snes9x stella picodrive"
for c in $SYS gambatte; do echo so > "$SYSCORES/${c}_libretro.so"; done
info_server() {  # info_server <text>: info.zip with TEXT-NAME for the system's cores, two of the user's and one nobody has
  # shellcheck disable=SC2046  # one entry per word: the names have no spaces
  mkzip "$T/srv/info.zip" $(for c in $SYS gambatte stella mgba; do echo "${c}_libretro.info=$1-$c"; done)
}
info_downloads() { grep -c 'info\.zip' "$T/log" || true; }
# Nothing that was in the cores folder changed: the only differences are new files.
untouched() { [ -z "$(diff -r --no-dereference "$T/before" "$(RA)/cores" | grep -v "^Only in $(RA)/cores: ")" ]; }
newhome cores; ra_cfg; good_server; info_server libretro
for c in $OWN; do echo own > "$(RA)/cores/${c}_libretro.so"; echo "theirs-$c" > "$(RA)/cores/${c}_libretro.info"; done
ln -sf "$T/nowhere/stella.info" "$(RA)/cores/stella_libretro.info"  # a link of theirs, dangling
echo cache > "$(RA)/cores/core_info.cache"
for c in $SYS; do ln -s "$SYSCORES/${c}_libretro.so" "$(RA)/cores/${c}_libretro.so"; done  # as Lucciola linked them, bare
mkdir -p "$(RA)/database/rdb" "$H/.local/state/lucciola"  # the other pieces: assets theirs, two Lucciola's
echo theirs > "$(RA)/assets/COPYING"; echo pad > "$(RA)/autoconfig/Pad.cfg"; echo rdb > "$(RA)/database/rdb/a.rdb"
printf 'piece.autoconfig=1.22.2-3.fc45\npiece.database-rdb=1.22.2-3.fc45\nretroarch=1.22.2-3.fc45\n' > "$H/.local/state/lucciola/retroarch-data"
cp -a "$(RA)/cores" "$T/before"
run status
check "status: a core without a description is named as such" grep -q 'info: a core there has no description yet' "$T/out"
: > "$T/log"; run sync --timer
check "a folder with the user's cores: info.zip alone is downloaded, once (rc $RC)" bash -c "[ $RC = 0 ] && [ \"\$(grep -c '^curl ' '$T/log')\" = 1 ] && grep -q 'info\.zip' '$T/log'"
check "each of the five linked cores gets its description" bash -c "for c in $SYS; do [ -L '$(RA)/cores/'\${c}_libretro.so ] && grep -qx libretro-\$c '$(RA)/cores/'\${c}_libretro.info || exit 1; done"
check "the user's cores, their .info (one a dangling link) and RetroArch's cache are as they were" untouched
check "nothing is written through the user's dangling link" bash -c "[ ! -e '$T/nowhere' ]"
check "only the descriptions of the cores there are laid, not the rest of the archive" bash -c "[ ! -e '$(RA)/cores/mgba_libretro.info' ] && [ \"\$(ls '$(RA)/cores' | grep -c '\.info\$')\" = 10 ]"
check "RetroArch's cache is marked for a rebuild, as RetroArch marks it" bash -c "[ \"\$(stat -c %s '$(RA)/cores/core_info.refresh')\" = 1 ]"
check "the stamp names the files Lucciola laid" grep -qx 'info.ours=desmume2015_libretro.info/gw_libretro.info/handy_libretro.info/nestopia_libretro.info/pcsx_rearmed_libretro.info' "$H/.local/state/lucciola/retroarch-data"
run status
check "status: the folder is the user's, with Lucciola's descriptions" grep -q 'info: yours, with the descriptions Lucciola added' "$T/out"
: > "$T/log"; run sync --timer
check "second run in the shared folder: nothing downloaded (rc $RC)" bash -c "[ $RC = 0 ] && [ ! -s '$T/log' ]"
# A RetroArch update, then refresh: Lucciola's five files again, the user's never.
rm "$(RA)/cores/core_info.refresh"; info_server newer
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run sync --timer
check "after a RetroArch update Lucciola's descriptions are renewed" bash -c "[ $RC = 0 ] && [ \"\$(grep -c 'info\.zip' '$T/log')\" = 1 ] && for c in $SYS; do grep -qx newer-\$c '$(RA)/cores/'\${c}_libretro.info || exit 1; done"
check "...the user's own stay as they were, the one libretro has too" bash -c "for c in gambatte mesen snes9x picodrive; do grep -qx theirs-\$c '$(RA)/cores/'\${c}_libretro.info || exit 1; done; [ \"\$(readlink '$(RA)/cores/stella_libretro.info')\" = '$T/nowhere/stella.info' ] && grep -qx cache '$(RA)/cores/core_info.cache' && [ ! -e '$(RA)/cores/mgba_libretro.info' ]"
info_server newest
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run refresh
check "refresh renews Lucciola's descriptions and none of the user's" bash -c "[ $RC = 0 ] && grep -qx newest-gw '$(RA)/cores/gw_libretro.info' && grep -qx theirs-gambatte '$(RA)/cores/gambatte_libretro.info' && [ ! -e '$T/nowhere' ] && [ \"\$(ls '$(RA)/cores' | grep -c '\.info\$')\" = 10 ]"
# A package adds a core to the system later: linked and described in the same run.
echo so > "$SYSCORES/mgba_libretro.so"
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run sync --timer
check "a core the system gains later is linked and described in one run" bash -c "[ $RC = 0 ] && [ -L '$(RA)/cores/mgba_libretro.so' ] && grep -qx newest-mgba '$(RA)/cores/mgba_libretro.info' && [ \"\$(grep -c 'info\.zip' '$T/log')\" = 1 ] && grep -q '^info.ours=.*/mgba_libretro.info/' '$H/.local/state/lucciola/retroarch-data'"
# Cores libretro has no description for, one with a name no core of libretro's has.
echo own > "$(RA)/cores/homebrew_libretro.so"; echo own > "$(RA)/cores/"$'odd\nname_libretro.so'; echo own > "$(RA)/cores/"$'odd\rname_libretro.so'
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run sync --timer
check "a core libretro does not describe: asked once, remembered" bash -c "[ $RC = 0 ] && [ \"\$(grep -c 'info\.zip' '$T/log')\" = 1 ] && grep -qx 'info.absent=homebrew_libretro.info' '$H/.local/state/lucciola/retroarch-data'"
: > "$T/log"; RPM_ANSWER="RetroArch 1.22.3-1.fc45" run sync --timer
check "...and not asked again every hour (rc $RC)" bash -c "[ $RC = 0 ] && [ ! -s '$T/log' ]"
RPM_ANSWER="RetroArch 1.22.3-1.fc45" run status
check "status names the core libretro does not describe" grep -q 'info: libretro has no description for homebrew_libretro.info' "$T/out"
unset SYSCORES

# No network: fails, one notification after three timer runs, then recovers.
newhome offline; ra_cfg; touch "$T/offline"
run sync --timer
check "offline: rc 1 ($RC), the retry command named, nothing placed" bash -c "[ $RC = 1 ] && grep -q 'ujust lucciola-retroarch-data' '$T/out' && [ ! -e '$(RA)/assets/COPYING' ]"
check "offline: the system's cores are linked anyway" bash -c "[ -L '$(RA)/cores/mgba_libretro.so' ]"
run sync --timer
check "two failed runs: no notification yet" bash -c "! grep -q '^notify' '$T/log'"
run sync --timer; run sync --timer
check "after three failed runs: one notification, without buttons" bash -c "[ \"\$(grep -c '^notify' '$T/log')\" = 1 ] && grep -q 'ujust lucciola-retroarch-data' '$T/log'"
echo cache > "$(RA)/cores/core_info.cache"  # RetroArch was started meanwhile: it cached the cores without a description
rm -f "$T/offline"; : > "$T/log"; run sync --timer
check "...and RetroArch's cache of the cores is marked for a rebuild, not touched" bash -c "[ \"\$(stat -c %s '$(RA)/cores/core_info.refresh')\" = 1 ] && grep -qx cache '$(RA)/cores/core_info.cache'"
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
