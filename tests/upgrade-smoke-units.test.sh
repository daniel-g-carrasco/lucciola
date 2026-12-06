#!/usr/bin/env bash
# The upgrade smoke's failed-unit parser (.github/scripts/upgrade-smoke.py,
# failed_unit_names): the names it hands to journalctl come from the text
# the serial console captured, so only real unit names may pass, never a
# prompt, an echo or a shell fragment; and the smoke dumps each failed
# unit's journal, with bootupctl status for the bootloader update. Also the
# package it layers: one package name, given to rpm-ostree with no `--`.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SMOKE="$ROOT/.github/scripts/upgrade-smoke.py"
out="$(python3 -I - "$SMOKE" <<'PY'
import importlib.util, json, shlex, subprocess, sys, tempfile
from pathlib import Path
spec = importlib.util.spec_from_file_location("smoke", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
listing = "\n".join([
    "bootloader-update.service loaded failed failed Update bootloader on boot",
    "getty@tty1.service loaded failed failed Getty on tty1",
    "dev-disk.swap loaded failed failed Swap",
    "; rm -rf / loaded failed failed nasty",
    "$(reboot).service loaded failed failed nasty",
    "MPROMPT> ",
    "",
])
print(" ".join(m.failed_unit_names(listing)))
print(len(m.failed_unit_names("")))

with tempfile.TemporaryDirectory() as tmp:
    key, policy = Path(tmp) / "synthetic.pub", Path(tmp) / "policy.json"
    key.touch()
    repo = "example.invalid/test/image"
    command = shlex.split(m.signature_policy_command(repo))
    command[2] = command[2].replace("/etc/containers/policy.json", str(policy))
    docker = {"": [{"type": "insecureAcceptAnything"}]}
    rules = {"transports": {"docker": docker}}
    policy.write_text(json.dumps(rules))
    print(subprocess.run(command, capture_output=True).returncode)
    docker[repo] = [{"type": "sigstoreSigned", "keyPath": str(key)}]
    policy.write_text(json.dumps(rules))
    print(subprocess.check_output(command, text=True).strip())

print(" ".join(n for n in ("cowsay", "steam", "gcc-c++", "python3.14", "-y", "--", "a b", "x;reboot", "")
               if m.LAYER_NAME.fullmatch(n)))

partial = "  x FAIL: rpm-layered lutris MISSING - gaming-layer install was partial; re-run 'ujust lucciola-gaming-native'"
other = "  x FAIL: uupd.timer is not enabled"
print(m.partial_gaming_only(f"{partial}\n{partial}\n  ! WARN: goverlay not on PATH\nx 2 CHECK(S) FAILED (1 warnings)."),
      m.partial_gaming_only(f"{partial}\n{other}\nx 2 CHECK(S) FAILED (0 warnings)."),
      m.partial_gaming_only(f"{partial}\nx 30 CHECK(S) FAILED (0 warnings)."),
      m.partial_gaming_only("ok Lucciola acceptance test PASSED (0 warnings)."))
PY
)"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fails=$((fails+1)); fi; }
check "real unit names pass, prompts and shell fragments do not" "$(sed -n 1p <<<"$out")" "bootloader-update.service getty@tty1.service dev-disk.swap"
check "an empty listing names nothing" "$(sed -n 2p <<<"$out")" "0"
check "a catch-all policy cannot prove a signed upgrade" "$(sed -n 3p <<<"$out")" "1"
check "a repository-scoped signature policy is accepted" "$(sed -n 4p <<<"$out")" "SCOPE=sigstoreSigned"
check "--layer takes one package name, never an option or a shell fragment" "$(sed -n 5p <<<"$out")" "cowsay steam gcc-c++ python3.14"
check "only a partial gaming layer, fully listed, counts as the steam cell's expected report" "$(sed -n 6p <<<"$out")" "True False False False"
# rpm-ostree reads `--` as the end of its options and then finds no
# PACKAGE: both layered cells failed that way from 2026-11-26 to 2026-12-06.
if grep -qF 'rpm-ostree install -y --idempotent {shlex.quote(a.layer)}' "$SMOKE" && ! grep -q 'rpm-ostree install[^"]* -- ' "$SMOKE"; then
  echo "ok   the layer is installed as rpm-ostree's argument, with no -- before it"
else
  echo "FAIL the layering command changed: rpm-ostree install must get the package with no -- before it"; fails=$((fails+1))
fi
if grep -q 'journalctl -b -u {unit} -o cat --no-pager' "$SMOKE" && grep -q 'bootupctl status' "$SMOKE"; then
  echo "ok   the smoke dumps each failed unit's journal, and bootupctl status"
else
  echo "FAIL the smoke no longer dumps the failed units' journal"; fails=$((fails+1))
fi
[ "$fails" = 0 ] && echo "upgrade-smoke units: all checks passed" || exit 1
