#!/usr/bin/env bash
# Exercise both launchers without KVM, firmware, networking or a real guest.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$PATH" GITHUB_OUTPUT="$tmp/result"
touch disk OVMF_CODE_4M.fd OVMF_VARS_4M.fd
cat > qemu-system-x86_64 <<'VM'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" > arguments
while (($#)); do
  case "$1" in
    -pidfile) shift; pid=$1 ;;
    -serial) shift; log=${1#file:} ;;
  esac
  shift
done
sleep 30 </dev/null >/dev/null 2>&1 &
echo "$!" > "$pid"
printf '%s\n' "$CONSOLE" > "$log"
VM
chmod +x qemu-system-x86_64
# Substitute only the OVMF directory. Keep the runner beside its helpers.
mkdir scripts
cp "$root"/.github/scripts/qemu*.sh scripts/
sed -i "s|/usr/share/OVMF/|$tmp/|g" scripts/qemu-boot-wait.sh
run() { bash scripts/qemu-boot-wait.sh --disk disk --timeout 2 > out; }
CONSOLE='Reached target graphical.target' run
grep -qx 'passed=true' result
grep -A1 -x -- '-cpu' arguments > cpu
grep -qx host cpu
grep -qx -- '-enable-kvm' arguments
: > result
if CONSOLE=$'Kernel panic - not syncing: Fatal exception in interrupt\nReached target graphical.target' run; then
  echo 'FAIL panic accepted as a good boot'
  exit 1
fi
grep -qx 'passed=false' result
if grep -qx 'passed=true' result; then exit 1; fi
grep -Fq 'Kernel panic' out
python3 - "$root/.github/scripts/upgrade-smoke.py" <<'PY'
import runpy
import sys
from unittest.mock import Mock, patch

smoke = runpy.run_path(sys.argv[1])
with patch("os.path.exists", return_value=True), patch("os.chmod"), patch("shutil.copyfile"), \
     patch("tempfile.mkdtemp", return_value="tpm"), patch("subprocess.run"), patch("subprocess.Popen") as popen:
    smoke["start_vm"]("disk", "vars", 4096, "serial")
cmd = popen.call_args.args[0]
assert cmd[0].endswith("/qemu-kvm.sh") and "-cpu" not in cmd, cmd
assert "-tpmdev" in cmd and "q35,smm=on,kernel-irqchip=split" in cmd
serial = smoke["Serial"].__new__(smoke["Serial"])
serial.sock, serial.log, serial.buf = Mock(), Mock(), ""
serial.sock.recv.side_effect = [b"Kernel pan", b"ic - not syncing: error\nlogin: "]
try:
    serial.expect("login:", 1)
except SystemExit as exc:
    assert "kernel panic" in str(exc)
else:
    raise AssertionError("upgrade accepted a panic before login")
PY
echo 'KVM CPU and panic checks passed'
