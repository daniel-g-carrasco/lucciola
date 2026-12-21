#!/usr/bin/env python3
"""Upgrade smoke: boot an installed system (built from an OLD image), layer a
package, rebase it to a NEW image, reboot, and check the result over the
serial console. Standard library only; runs on a GitHub runner or any host
with qemu-system-x86_64, swtpm and OVMF.

  upgrade-smoke.py --disk disk.qcow2 --sb-vars sb-vars.fd --to <image ref>
                   [--transport ostree-unverified-registry|ostree-image-signed]
                   [--layer htop] [--expect-id-like fedora] [--log serial.log]

--transport is how the rebase names the new image, i.e. which check the OLD
system's policy applies to it. ostree-image-signed verifies against the old
system's /etc/containers/policy.json, which proves something only when that
policy has a scope for the new repository; for a repository it does not
know, the docker catch-all accepts anything, so the honest transport is
ostree-unverified-registry, and the check moves to the NEW deployment's
policy (a signature-required scope for the repository it now follows).

The disk comes from bootc-image-builder with disk_config/disk-upgrade.toml:
user "probe" in wheel, password from UPGRADE_PASSWORD, console=ttyS0 on the
kernel command line (so a serial getty exists; the login screen, GDM or
greetd, stays on VT1 and does not get in the way). Prints MARGINE-UPGRADE: PASS
or MARGINE-UPGRADE: FAIL <reasons> and exits 0 or 1.
"""
import argparse
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

PROMPT = "MPROMPT> "
# What the guest shell sends besides text: CSI sequences (colours, bracketed
# paste) and OSC sequences (Fedora's bash shell integration, OSC 3008, wraps
# every prompt and command). Both are stripped before matching.
ESCAPES = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-9;?]*[ -/]*[@-~]|\r")
GAMING_LIST = "/usr/share/margine/gaming-native-packages.txt"
PHONE_LIST = "/usr/share/margine/phone-packages.txt"
# What --layer accepts: one RPM package name (see main()).
LAYER_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+-]*")


def keep_status(cmd, lines):
    """Guest shell that runs cmd, prints the last `lines` lines of its output
    and leaves cmd's own exit status in $?. A plain `cmd | tail` reports
    tail's status (always 0), and the guest shell has no pipefail: that would
    break `... | grep ... || echo none` and can fail `echo pw | sudo -S` when
    sudo does not read its password (review R6, 2026-10-20).
    tests/upgrade-smoke-status.test.sh runs it."""
    return (f'__o="$({cmd} 2>&1)"; __r=$?; '
            f'printf "%s\\n" "$__o" | tail -n {lines}; (exit $__r)')


def failed_unit_names(listing):
    """Unit names from `systemctl --failed --no-legend --plain`: the first
    field of each row, only names a unit can have (a stray prompt or echo
    in the captured text must not end up in a journalctl command line)."""
    names = []
    for line in listing.splitlines():
        field = line.strip().split(" ", 1)[0] if line.strip() else ""
        if re.fullmatch(r"[A-Za-z0-9@:._\\-]+\.(service|socket|mount|timer|path|target|swap|scope)", field):
            names.append(field)
    return names


def signature_policy_command(repo):
    """The VM must use an explicit signature policy for the target repository."""
    script = """import json, os, sys
with open('/etc/containers/policy.json') as source:
    rules = json.load(source)['transports']['docker'].get(sys.argv[1], [])
if any(rule.get('type') == 'sigstoreSigned' and os.path.isfile(rule.get('keyPath', ''))
       for rule in rules):
    print('SCOPE=sigstoreSigned')
else:
    raise SystemExit('target repository has no sigstoreSigned rule with a readable key')
"""
    # The serial capture protocol sends one shell command per line.
    return "python3 -c " + shlex.quote(f"exec({script!r})") + " " + shlex.quote(repo)


def partial_gaming_only(report):
    """Whether every FAIL in the validator's report (its FAIL lines and the
    summary, as the smoke captures them) is the gaming layer being partial,
    and the report shows all of them: the counted failures must match the
    FAIL lines, so a report cut short never passes."""
    fails = [line for line in report.splitlines() if "FAIL: " in line]
    total = re.search(r"(\d+) CHECK\(S\) FAILED", report)
    return (bool(fails) and total is not None and int(total.group(1)) == len(fails)
            and all("gaming-layer install was partial" in line for line in fails))


def gaming_dry_run(sudo, lst=GAMING_LIST):
    """Guest shell for the gaming-native dry run on the new deployment: the
    list is required (the image ships it, and `ujust lucciola-gaming-native`
    reads it), and the verdict is rpm-ostree's exit status. --idempotent as
    the recipe installs (lucciola/feature): on a machine that already has
    part of the list layered (the steam cell) a plain dry run stops at
    "Package/capability 'steam' is already requested", which the recipe
    never meets."""
    pkgs = f"$(grep -vE '^[[:space:]]*(#|$)' {lst})"
    return (f"if [ -n \"{pkgs}\" ]; then "
            + keep_status(sudo + f"timeout 600 rpm-ostree install --dry-run --idempotent {pkgs}", 4)
            + f"; else echo 'no gaming package list at {lst}'; false; fi")


class Serial:
    def __init__(self, path, log):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        for _ in range(100):
            try:
                self.sock.connect(path)
                break
            except OSError:
                time.sleep(0.2)
        else:
            raise SystemExit("serial socket never appeared")
        self.sock.settimeout(1.0)
        self.buf = ""
        self.log = open(log, "a", encoding="utf-8", errors="replace")

    def expect(self, pattern, timeout):
        """Wait until the regex matches the buffer; return the match. The
        buffer is cut after the match so the next expect starts fresh. A
        closed socket means QEMU is gone: say so, with its stderr."""
        rx = re.compile(pattern, re.S)
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            m = rx.search(self.buf)
            if m:
                self.buf = self.buf[m.end():]
                return m
            try:
                data = self.sock.recv(65536)
            except socket.timeout:
                continue
            except OSError as e:
                err = open("qemu.err").read() if os.path.exists("qemu.err") else ""
                raise SystemExit(f"MARGINE-UPGRADE: FAIL serial connection lost ({e}); qemu said: {err.strip()[-400:]}")
            if not data:
                time.sleep(0.5)
                continue
            text = data.decode("utf-8", errors="replace")
            self.log.write(text)
            self.log.flush()
            self.buf = ESCAPES.sub("", self.buf + text)
            if "Kernel panic - not syncing:" in self.buf:
                raise SystemExit("MARGINE-UPGRADE: FAIL kernel panic, see the serial log")
            if len(self.buf) > 400000:
                self.buf = self.buf[-200000:]
        return None

    def send(self, text):
        self.sock.sendall(text.encode())

    def tail(self, n=40):
        return "\n".join(self.buf.splitlines()[-n:])


def start_vm(disk, sb_vars, mem, serial_path):
    """QEMU with the same shape as the smoke-boot gate: OVMF with Secure Boot
    enforcing, software TPM 2.0, user networking; reboots allowed."""
    code = None
    for c in ("/usr/share/OVMF/OVMF_CODE_4M.secboot.fd", "/usr/share/OVMF/OVMF_CODE.secboot.fd",
              "/usr/share/edk2/ovmf/OVMF_CODE.secboot.fd"):
        if os.path.exists(c):
            code = c
            break
    if not code:
        raise SystemExit("no Secure Boot OVMF code file found")
    shutil.copyfile(sb_vars, "ovmf_vars.fd")
    os.chmod("ovmf_vars.fd", 0o644)
    tpmdir = tempfile.mkdtemp(prefix="swtpm-")
    subprocess.run(["swtpm", "socket", "--tpm2", "--terminate", "--tpmstate", f"dir={tpmdir}",
                    "--ctrl", f"type=unixio,path={tpmdir}/sock", "--daemon"], check=True)
    cmd = [str(Path(__file__).resolve().with_name("qemu-kvm.sh")), "-m", str(mem),
           "-machine", "q35,smm=on,kernel-irqchip=split",
           "-global", "driver=cfi.pflash01,property=secure,value=on",
           "-chardev", f"socket,id=chrtpm,path={tpmdir}/sock", "-tpmdev", "emulator,id=tpm0,chardev=chrtpm",
           "-device", "tpm-tis,tpmdev=tpm0",
           "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
           "-drive", "if=pflash,format=raw,file=ovmf_vars.fd",
           "-drive", f"file={disk},format=qcow2,if=virtio",
           "-netdev", "user,id=n0", "-device", "virtio-net-pci,netdev=n0",
           "-chardev", f"socket,id=ser0,path={serial_path},server=on,wait=off", "-serial", "chardev:ser0",
           "-display", "none"]
    return subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=open("qemu.err", "w"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--disk", required=True)
    ap.add_argument("--sb-vars", required=True)
    ap.add_argument("--to", required=True, help="image ref to rebase to (digest form preferred)")
    ap.add_argument("--transport", default="ostree-image-signed",
                    choices=["ostree-image-signed", "ostree-unverified-registry"],
                    help="transport of the rebase (see the module docstring)")
    ap.add_argument("--layer", default="cowsay", help="package to layer before the rebase (one the image lacks); empty = none")
    ap.add_argument("--expect-id-like", default="fedora")
    ap.add_argument("--user", default="probe")
    ap.add_argument("--password", default=os.environ.get("UPGRADE_PASSWORD", ""))
    ap.add_argument("--log", default="serial.log")
    ap.add_argument("--mem", type=int, default=4096)
    a = ap.parse_args()
    if not a.password:
        raise SystemExit("UPGRADE_PASSWORD not set")
    # The layer comes from a dispatch input and reaches a shell on the
    # guest. A package name, nothing else: no option, no second word. Not
    # with `--` before it either: rpm-ostree takes `--` as the end of its
    # own options and then reports no PACKAGE at all, which broke both
    # layered cells from 2026-11-26 to 2026-12-06.
    if a.layer and not LAYER_NAME.fullmatch(a.layer):
        raise SystemExit(f"--layer must be one package name, got {a.layer!r}")

    serial_path = os.path.abspath("serial.sock")
    if os.path.exists(serial_path):
        os.unlink(serial_path)
    vm = start_vm(a.disk, a.sb_vars, a.mem, serial_path)
    s = Serial(serial_path, a.log)
    failures = []
    t0 = time.monotonic()

    def say(msg):
        print(f"[{int(time.monotonic() - t0):4d}s] {msg}", flush=True)

    def fail(msg):
        failures.append(msg)
        say("FAIL: " + msg)

    def login(timeout):
        if not s.expect(r"login: ?$", timeout):
            say(s.tail())
            raise SystemExit("MARGINE-UPGRADE: FAIL no login prompt within %ds" % timeout)
        s.send(a.user + "\n")
        if not s.expect(r"Password: ?", 60):
            raise SystemExit("MARGINE-UPGRADE: FAIL no password prompt")
        s.send(a.password + "\n")
        # A bare bash: no profile, so no shell integration and no colour
        # prompt; our own prompt marks the end of each command. The profile
        # can take its time, and what is typed meanwhile can be lost (Bluefin's
        # took 23 s on 2026-11-01, printing its banner, and the cell failed
        # before anything of Lucciola was involved): ask again until it answers.
        for _attempt in range(6):
            time.sleep(3)
            s.send("exec bash --noprofile --norc\n")
            time.sleep(1)
            s.send(f"stty -echo; PS1='{PROMPT}'; unset HISTFILE PROMPT_COMMAND\n")
            if s.expect(re.escape(PROMPT) + r"\s*$", 20):
                break
        else:
            say(s.tail())
            raise SystemExit("MARGINE-UPGRADE: FAIL shell prompt not reached after login")

    def run(cmd, timeout=120):
        """Run a command, return (rc, output)."""
        s.send(cmd + '; echo "RC=$?"\n')
        m = s.expect(r"RC=(\d+)\s*\n.*?" + re.escape(PROMPT) + r"\s*$", timeout)
        if not m:
            return None, s.tail(60)
        return int(m.group(1)), None

    def capture(cmd, timeout=120):
        """Run a command whose output we want: wrap in markers."""
        s.send(f'echo __B__; {cmd}; echo "__E__ RC=$?"\n')
        m = s.expect(r"__B__\s*\n(.*?)__E__ RC=(\d+).*?" + re.escape(PROMPT) + r"\s*$", timeout)
        if not m:
            return None, s.tail(60)
        return int(m.group(2)), m.group(1)

    sudo = f"echo '{a.password}' | sudo -S -p '' "

    # ---- first boot: the OLD image ----------------------------------------
    say("waiting for the first login prompt (old image)")
    login(900)
    rc, out = capture("rpm-ostree status -b | head -6; source /etc/os-release; echo ID_LIKE=$ID_LIKE; mokutil --sb-state; ls /dev/tpm0", 120)
    say("old deployment:\n" + (out or ""))
    if out and "SecureBoot enabled" not in out:
        fail("old image not booted with Secure Boot enabled")
    repo = a.to.split("@")[0]
    if ":" in repo.rsplit("/", 1)[-1]:
        repo = repo.rsplit(":", 1)[0]
    if a.transport == "ostree-image-signed":
        rc, out = capture(signature_policy_command(repo), 60)
        say(f"old deployment policy for {repo}: " + (out or "").strip())
        if rc != 0 or not out or "SCOPE=sigstoreSigned" not in out:
            print("MARGINE-UPGRADE: FAIL the old deployment cannot verify the target repository")
            s.send(sudo + "systemctl poweroff\n")
            vm.wait(timeout=120)
            return 1
    if a.layer:
        say(f"layering {a.layer} on the old image")
        # rpm-ostree fetches the metadata of every enabled repository first,
        # and fails the whole transaction on one whose mirror is down, which
        # Cisco's openh264 one was for hours on 2026-10-20. That mirror is
        # not what this test is about: older images keep the repo file under
        # /etc/yum.repos.d (writable), so it is turned off there; the image
        # under test ships it disabled (99-cleanup.sh), and the rebase, which
        # resolves the layer again against the new image's repositories, no
        # longer depends on it. Three attempts for everything else.
        capture(sudo + "sed -i 's/^enabled=1$/enabled=0/' /etc/yum.repos.d/fedora-cisco-openh264.repo 2>/dev/null; true", 60)
        rc, out = None, None
        for attempt in range(1, 4):
            rc, out = capture(keep_status(sudo + f"rpm-ostree install -y --idempotent {shlex.quote(a.layer)}", 5), 1200)
            if rc == 0:
                break
            say(f"layering attempt {attempt} failed (rc {rc}): {(out or '').strip()[-400:]}")
            if attempt < 3:
                capture("sleep 45", 90)
        if rc != 0:
            fail(f"layering {a.layer} failed after 3 attempts: {out}")
        else:
            rc, out = capture("rpm-ostree status | grep -A1 -i LayeredPackages | head -3", 60)
            say("layered: " + (out or "").strip())
    if a.transport == "ostree-image-signed":
        target = f"ostree-image-signed:docker://{a.to}"
    else:
        target = f"ostree-unverified-registry:{a.to}"
    say(f"rebasing to {target}")
    t_rebase = time.monotonic()
    rc, out = capture(keep_status(sudo + f"rpm-ostree rebase {shlex.quote(target)}", 8), 2400)
    say(f"rebase took {int(time.monotonic() - t_rebase)}s, rc={rc}")
    if rc != 0:
        say(out or "")
        print("MARGINE-UPGRADE: FAIL rebase failed")
        s.send(sudo + "systemctl poweroff\n")
        vm.wait(timeout=120)
        return 1
    say("rebase done:\n" + (out or ""))
    rc, out = capture("rpm-ostree status | head -12", 60)
    say((out or "").strip())
    s.send(sudo + "systemctl reboot\n")

    # ---- second boot: the NEW image ----------------------------------------
    say("waiting for the login prompt after the reboot (new image)")
    login(900)
    rc, out = capture("rpm-ostree status -b | head -8", 120)
    say("booted deployment:\n" + (out or ""))
    digest = a.to.split("@")[-1] if "@" in a.to else ""
    if digest and (not out or digest[:20] not in out):
        fail("the booted deployment is not the target image")
    # Whatever transport brought it here, the next update must be verified:
    # the new deployment's policy (its /etc merged with the old one's) needs
    # a signature-required scope for the repository it follows now.
    rc, out = capture(signature_policy_command(repo), 60)
    say(f"policy scope for {repo}: " + (out or "").strip())
    if rc != 0 or not out or "SCOPE=sigstoreSigned" not in out:
        fail(f"the new deployment's policy has no sigstoreSigned scope for {repo}: its updates would not be verified")
    rc, out = capture("source /etc/os-release; echo ID_LIKE=$ID_LIKE; echo PRETTY=$PRETTY_NAME", 60)
    say((out or "").strip())
    if a.expect_id_like and (not out or f"ID_LIKE={a.expect_id_like}" not in out):
        fail(f"ID_LIKE is not {a.expect_id_like}")
    rc, out = capture("mokutil --sb-state", 60)
    if not out or "SecureBoot enabled" not in out:
        fail("Secure Boot not enabled after the upgrade")
    rc, out = capture("systemctl --failed --no-legend --plain", 60)
    if out and out.strip():
        fail("failed units after the upgrade: " + out.strip().replace("\n", " | "))
        # The journal keeps only err and above in the dump at the end, and a
        # unit's own messages are often below that: bootloader-update.service
        # failed after the move from bluefin:stable (2026-10-25) with nothing
        # to say why. Each failed unit's last lines, whatever their priority.
        for unit in failed_unit_names(out)[:4]:
            rc, log = capture(sudo + f"journalctl -b -u {unit} -o cat --no-pager | tail -25", 60)
            say(f"journal of {unit} (this boot, last 25 lines):\n" + (log or ""))
            if unit == "bootloader-update.service":
                rc, log = capture(sudo + "bootupctl status 2>&1 | head -20", 60)
                say("bootupctl status:\n" + (log or ""))
    else:
        say("no failed units")
    # The login screen: margine:lucciola ran GDM; this image runs greetd with
    # Noctalia Greeter. The /etc merge (or lucciola-login-migrate.service)
    # must have made greetd the display manager, and what an updated system
    # never gets from the image's /var must exist: the greetd account
    # (sysusers.d at boot) and the greeter's directories (tmpfiles.d).
    rc, out = capture("readlink /etc/systemd/system/display-manager.service; "
                      "for u in greetd gdm lucciola-login-migrate; do printf '%s=%s\\n' $u $(systemctl is-active $u.service); done; "
                      "getent passwd greetd | cut -d: -f1,3,6; "
                      + sudo + "stat -c '%n %U %a' /var/lib/greetd /var/lib/noctalia-greeter /var/lib/noctalia-greeter/sync.toml; "
                      "ls /var/lib/lucciola/login-migrated; "
                      + sudo + "journalctl -b -u lucciola-login-migrate.service -o cat --no-pager | tail -4", 60)
    say("login screen:\n" + (out or ""))
    # Where the greetd account comes from on the updated system: a passwd line
    # without a shadow line breaks PAM for it (user@<uid> fails), so print the
    # files, NSS and what sysusers and the passwd seed did at this boot.
    rc, acct = capture(sudo + "grep -H '^greetd:' /etc/passwd /etc/shadow /etc/group /etc/gshadow /usr/lib/passwd /usr/lib/group 2>&1 | cut -c1-90; "
                       + sudo + "wc -l /etc/passwd /etc/shadow /usr/lib/passwd 2>&1; "
                       "grep -E '^(passwd|shadow|group):' /etc/nsswitch.conf; "
                       + sudo + "journalctl -b -o cat --no-pager -u margine-seed-etc-passwd.service -u systemd-sysusers.service | tail -12", 60)
    say("greetd account:\n" + (acct or ""))
    if not out or not re.search(r"greetd\.service\s*$", out.splitlines()[0] if out.splitlines() else ""):
        fail("display-manager.service does not point to greetd after the upgrade")
    if not out or "greetd=active" not in out:
        fail("greetd.service is not active after the upgrade")
    if out and "gdm=active" in out:
        fail("GDM is running after the upgrade (greetd's fallback took over, or GDM stayed the display manager)")
    for path in ("/var/lib/greetd greetd", "/var/lib/noctalia-greeter greetd", "/var/lib/noctalia-greeter/sync.toml greetd"):
        if not out or path not in out:
            fail(f"{path.split()[0]} missing or not owned by greetd (tmpfiles.d on an updated system)")
    if not out or "/var/lib/lucciola/login-migrated" not in out:
        fail("lucciola-login-migrate.service did not finish (no marker)")
    # The greeter itself: greetd starts it on VT1 at boot. A process check:
    # Noctalia Greeter running as the greetd account (greeter and compositor).
    procs = ""
    for _ in range(12):
        rc, procs = capture("pgrep -a -u greetd | cut -c1-160", 30)
        if procs and "noctalia-greeter" in procs:
            break
        time.sleep(5)
    say("greeter processes: " + (procs or "").strip().replace("\n", " | "))
    if not procs or "noctalia-greeter" not in procs:
        rc, log = capture(sudo + "journalctl -b -u greetd.service -o cat --no-pager | tail -8", 60)
        fail("Noctalia Greeter is not running as greetd after the upgrade; greetd log: " + (log or "").strip().replace("\n", " | ")[-400:])
    if a.layer:
        rc, out = capture(f"rpm -q {shlex.quote(a.layer)}", 60)
        if rc != 0:
            fail(f"layered package {a.layer} did not survive the rebase")
        else:
            say(f"layered package kept: {(out or '').strip()}")
    rc, out = capture("for u in rpm-ostreed-automatic.timer flatpak-system-update.timer flatpak-add-fedora-repos.service; do printf '%s=%s\\n' $u $(systemctl is-enabled $u 2>&1 | tail -1); done", 60)
    say("base units: " + (out or "").strip().replace("\n", " "))
    for u in ("rpm-ostreed-automatic.timer", "flatpak-system-update.timer", "flatpak-add-fedora-repos.service"):
        if out and f"{u}=masked" not in out:
            fail(f"{u} is not masked on the new deployment")
    rc, out = capture("flatpak remotes --system --columns=name", 60)
    names = (out or "").split()
    say("flatpak remotes: " + " ".join(names))
    if "flathub" not in names:
        fail("flathub remote missing")
    if "fedora" in names:
        fail("fedora flatpak remote present (Flathub only expected)")
    rc, out = capture("command -v uupd >/dev/null && systemctl is-enabled uupd.timer", 60)
    if rc != 0:
        fail("uupd or uupd.timer missing on the new deployment")
    rc, out = capture("ls /etc/systemd/system/default.target.wants/ /etc/systemd/system/multi-user.target.wants/ 2>/dev/null | grep -E 'bluefin|brew-setup|input-remapper|tailscaled|docker' || echo none", 60)
    say("old-base links in /etc: " + (out or "").strip())
    if out and "none" not in out:
        fail("enablement links of the old base survived the /etc merge: " + out.strip().replace("\n", " "))
    rc, out = capture("ostree admin config-diff 2>/dev/null | head -30", 60)
    say("/etc differences from the image (first 30):\n" + (out or ""))
    rc, out = capture(gaming_dry_run(sudo), 900)
    say("gaming-native dry run: " + (out or "").strip().replace("\n", " | ")[-400:])
    if rc != 0:
        fail("the gaming-native layer does not resolve on the new deployment")
    # The phone layer (KDE Connect), the same way: a machine with it must
    # still update.
    rc, out = capture(gaming_dry_run(sudo, PHONE_LIST), 900)
    say("phone dry run: " + (out or "").strip().replace("\n", " | ")[-400:])
    if rc != 0:
        fail("the phone layer does not resolve on the new deployment")
    rc, out = capture(sudo + "MARGINE_VALIDATE_CONTEXT=live lucciola-validate-margine-system 2>&1 | grep -E 'FAIL|PASSED|FAILED|WARN' | tail -25", 900)
    say("validator:\n" + (out or ""))
    if out and "PASSED" not in out and a.layer and partial_gaming_only(out):
        # The steam cell layers steam alone, and the validator rightly calls
        # that a partial gaming layer (steam as an RPM only comes from the
        # native recipe, which brings the rest). That is the cell's design,
        # not a fault of the upgrade; any other FAIL still counts.
        rc, _ = capture(f"grep -qx {shlex.quote(a.layer)} {GAMING_LIST}", 60)
        if rc == 0:
            say(f"validator: only the gaming layer is reported partial, as expected with {a.layer} layered alone")
            out = "PASSED"
    if not out or "PASSED" not in out:
        fail("lucciola-validate-margine-system did not pass")
    rc, out = capture("journalctl -b -p err --no-pager 2>/dev/null | tail -15", 60)
    say("journal errors (this boot, last 15):\n" + (out or ""))
    rc, out = capture("df -h / | tail -1; rpm-ostree status | grep -c '^ *ostree-image' ", 60)
    say("disk and deployments: " + (out or "").strip().replace("\n", " | "))

    s.send(sudo + "systemctl poweroff\n")
    try:
        vm.wait(timeout=180)
    except subprocess.TimeoutExpired:
        vm.kill()
    if failures:
        print("MARGINE-UPGRADE: FAIL " + "; ".join(failures))
        return 1
    print("MARGINE-UPGRADE: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
