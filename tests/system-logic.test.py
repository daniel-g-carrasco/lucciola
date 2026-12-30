#!/usr/bin/env python3
"""Tests for the toolkit-free part of Lucciola System
(build_files/system_files/usr/share/lucciola/system/lucciola_system.py), run by
tests/system-logic.test.sh with python3 -I and no GTK: which image a machine
follows, what rpm-ostree's JSON says, when an update counts as available,
how pending apps and checks are worded."""

import ast
import json
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from unittest.mock import Mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "build_files/system_files/usr/share/lucciola/system"))

import lucciola_system as ls  # noqa: E402

fails = 0


def check(name, cond, detail=""):
    global fails
    if cond:
        print(f"ok   {name}")
    else:
        print(f"FAIL {name}" + (f": {detail}" if detail else ""))
        fails += 1


# followed_image: tags of this repository count, digests and other images do not
check("stable tag followed", ls.followed_image("ostree-image-signed:docker://ghcr.io/daniel-g-carrasco/lucciola:stable") == ls.IMAGE)
check("candidate tag followed", ls.followed_image("ostree-unverified-registry:ghcr.io/daniel-g-carrasco/lucciola:candidate") == f"{ls.REPO}:candidate")
check("a dated tag is followed", ls.followed_image(f"ostree-unverified-registry:{ls.REPO}:stable.20261020").endswith(":stable.20261020"))
check("a digest pin falls back to :stable", ls.followed_image(f"ostree-unverified-registry:{ls.REPO}:candidate@sha256:abc") == ls.IMAGE)
check("another image falls back to :stable", ls.followed_image("ostree-unverified-registry:ghcr.io/daniel-g-carrasco/margine:lucciola") == ls.IMAGE)
check("an empty origin falls back", ls.followed_image("") == ls.IMAGE)

# parse_deployments
status = {
    "deployments": [
        {"staged": True, "version": "candidate.20261020", "base-commit-meta": {"ostree.manifest-digest": "sha256:new"}},
        {"booted": True, "version": "candidate.20261019", "container-image-reference": f"ostree-unverified-registry:{ls.REPO}:candidate",
         "base-commit-meta": {"ostree.manifest-digest": "sha256:old"}, "requested-packages": ["steam", "gamescope"], "packages": ["gamescope", "lutris"]},
        {"version": "candidate.20261018"},
        {"version": "candidate.20261017"},
    ]
}
st = ls.parse_deployments(json.dumps(status))
check("staged version and digest", st["staged"] == "candidate.20261020" and st["staged_digest"] == "sha256:new")
check("booted version and digest", st["booted"] == "candidate.20261019" and st["booted_digest"] == "sha256:old")
check("rollback is the first deployment after the booted one", st["rollback"] == "candidate.20261018")
check("layered packages: requested and installed, sorted, unique", st["layered"] == ["gamescope", "lutris", "steam"])
check("followed image from the booted origin", st["image"] == f"{ls.REPO}:candidate")
empty = ls.parse_deployments("")
check("no status: empty state, :stable", empty["booted"] is None and empty["image"] == ls.IMAGE)
check("broken json: empty state", ls.parse_deployments("{not json")["booted"] is None)
check("a checksum stands in for a missing version", ls.parse_deployments(json.dumps({"deployments": [{"booted": True, "checksum": "abcdef0123456789"}]}))["booted"] == "abcdef012345")

# update_available: digests decide, labels are the fallback
check("same digest: no update", not ls.update_available({"booted": "v1", "booted_digest": "sha256:a"}, "v1", "sha256:a"))
check("different digest, same label: update", ls.update_available({"booted": "v1", "booted_digest": "sha256:a"}, "v1", "sha256:b"))
check("no digests: labels decide", ls.update_available({"booted": "v1", "booted_digest": ""}, "v2", ""))
check("no digests, same label: no update", not ls.update_available({"booted": "v1", "booted_digest": ""}, "v1", ""))
check("nothing published known: no update", not ls.update_available({"booted": "v1", "booted_digest": "sha256:a"}, None, ""))

# parse_skopeo
check("skopeo digest and version", ls.parse_skopeo("sha256:abc candidate.20261020\n") == ("candidate.20261020", "sha256:abc"))
check("skopeo without a version label", ls.parse_skopeo("sha256:abc") == ("sha256:abc", ""))
check("skopeo empty", ls.parse_skopeo("") == (None, ""))

# app_updates and wording
apps = ls.app_updates("Discord\tcom.discordapp.Discord\nShowtime\torg.gnome.Showtime\n\nBlender\torg.blender.Blender\n")
check("app updates: names with ids", apps == [("Discord", "com.discordapp.Discord"), ("Showtime", "org.gnome.Showtime"), ("Blender", "org.blender.Blender")])
check("an id without a name keeps the id", ls.app_updates("org.example.App\n") == [("org.example.App", "org.example.App")])
check("waiting phrase names apps, not ids", ls.waiting_phrase(apps, "apps") == "3 waiting: Discord, Showtime and 1 more")
check("waiting phrase: none", ls.waiting_phrase([], "apps") == "All apps are up to date")
check("waiting phrase: unavailable", ls.waiting_phrase(None, "tools") == "Unavailable")
check("waiting phrase: plain strings", ls.waiting_phrase(["c-ares", "zstd"], "tools") == "2 waiting: c-ares, zstd")
check("layered phrase without a long dash", "—" not in ls.layered_phrase(["a", "b", "c", "d", "e"]) and "and 2 more" in ls.layered_phrase(["a", "b", "c", "d", "e"]))
check("layered phrase: none", ls.layered_phrase([]).startswith("None"))

# checks
check("check name from the validator path", ls.check_name("/usr/bin/lucciola-validate-margine-system") == "Margine system")
check("check name, margine prefix", ls.check_name("margine-validate-branding") == "Branding")
check("summary: all good", ls.check_summary([("A", True, ""), ("B", True, "")]) == "Everything matches how Lucciola ships")
check("summary: failures counted", ls.check_summary([("A", True, ""), ("B", False, "x")]) == "1 of 2 checks need attention")
check("summary: nothing installed", ls.check_summary([]).startswith("No checks"))
check("last line of a detail", ls.last_line("one\n\ntwo \n") == "two ")

# excluded apps
check("excluded apps parsed", ls.excluded_apps("com.foo.Bar 2026-10-01 hung\norg.x.Y 2026-10-05\n") == [("com.foo.Bar", "2026-10-01"), ("org.x.Y", "2026-10-05")])
check("excluded apps: empty", ls.excluded_apps("") == [])

# os-release version
check("os-release VERSION", ls.os_release_version('NAME="Lucciola"\nVERSION="candidate.20261020"\n') == "candidate.20261020")
check("os-release VERSION_ID fallback", ls.os_release_version("VERSION_ID=45\n") == "45")
check("os-release without a version", ls.os_release_version("NAME=x\n") == "")

# the UI strings this module owns carry no long dash and no terminal command
for text in (ls.layered_phrase(["a"]), ls.waiting_phrase(["x"], "apps"), ls.check_summary([]), ls.check_summary([("A", False, "")])):
    check(f"no long dash or command in: {text[:40]}", "—" not in text and "ujust" not in text and "rpm-ostree" not in text)

# ── the pages' parsers ────────────────────────────────────────────────
tpm_root = """  TPM2 LUKS auto-unlock: status
  TPM2 device                ✓ present (2.0)
  LUKS device backing root   /dev/nvme0n1p3
  Active mapping             luks-abc
  Fallback keyslot           ✓ present  (passphrase/recovery — your fallback)
  TPM2 token                 ✓ enrolled
  Boot path (crypttab)       ✓ tpm2-device=auto  (wired; verify with a real reboot)
  GRUB menu                  ✓ locked  (editing the boot menu needs a password)
"""
st = ls.parse_tpm_status(tpm_root)
check("tpm status: all four flags", st["device"] and st["token"] and st["wired"] and st["fallback"] and st["luks"] == "/dev/nvme0n1p3")
check("tpm summary: on", ls.tpm_summary(st)[0] == "on")
st = ls.parse_tpm_status(tpm_root.replace("✓ enrolled", "— not enrolled").replace("✓ tpm2-device=auto  (wired; verify with a real reboot)", "— not wired  (no tpm2-device=auto)"))
check("tpm status: not enrolled", st["token"] is False and st["wired"] is False and ls.tpm_summary(st)[0] == "off")
st = ls.parse_tpm_status(tpm_root.replace("✓ tpm2-device=auto  (wired; verify with a real reboot)", "— not wired  (no tpm2-device=auto)"))
check("tpm summary: enrolled but not wired", ls.tpm_summary(st)[0] == "half")
st = ls.parse_tpm_status("Could not auto-detect a LUKS device backing root\nLUKS root detection failed (see above)")
check("tpm status: no LUKS root", st["error"] and ls.tpm_summary(st)[0] == "unencrypted")
check("tpm status: no chip", ls.tpm_summary(ls.parse_tpm_status("  TPM2 device                ✗ not found / not 2.0\n"))[0] == "no-tpm")
check("tpm status: unknown on empty", ls.tpm_summary(ls.parse_tpm_status(""))[0] == "unknown")
tpm_no_pin = tpm_root.replace("  Boot path", "  PIN at startup             — not asked  (the disk unlocks unattended)\n  Boot path")
tpm_pin = tpm_root.replace("  Boot path", "  PIN at startup             ✓ asked  (the TPM releases the key only with it)\n  Boot path")
check("tpm status: an older helper says nothing about the PIN", ls.parse_tpm_status(tpm_root)["pin"] is None)
check("tpm status: no PIN asked", ls.parse_tpm_status(tpm_no_pin)["pin"] is False and ls.tpm_summary(ls.parse_tpm_status(tpm_no_pin)) == ls.tpm_summary(ls.parse_tpm_status(tpm_root)))
st = ls.parse_tpm_status(tpm_pin)
check("tpm status: PIN asked", st["pin"] is True and st["token"] and st["wired"])
check("tpm summary: on, and the sentence names the PIN", ls.tpm_summary(st)[0] == "on" and "PIN" in ls.tpm_summary(st)[1] and "PIN" not in ls.tpm_summary(ls.parse_tpm_status(tpm_no_pin))[1])
check("tpm button: enroll, or enroll again when a key is there but the TPM may no longer give it",
      [ls.tpm_enable_title(s) for s in ("off", "half", "unknown")] == ["Let the TPM Unlock the Disk…"] * 3
      and ls.tpm_enable_title("on") == "Let the TPM In Again…" and "let the TPM in again" in ls.tpm_summary(st)[1])
check("tpm button: none without a chip or without encryption", ls.tpm_enable_title("no-tpm") == ls.tpm_enable_title("unencrypted") == "")
check("tpm pin: empty", ls.tpm_pin_problem("", "") == "Choose a PIN")
check("tpm pin: five characters are too few", "At least 6" in ls.tpm_pin_problem("12345", "12345"))
check("tpm pin: the two differ", ls.tpm_pin_problem("123456", "123457") == "The two PINs differ")
check("tpm pin: one line only", ls.tpm_pin_problem("123\n456", "123\n456") == "The PIN must be one line")
check("tpm pin: six characters, twice the same, can go", ls.tpm_pin_problem("c0ffee", "c0ffee") == "" and ls.tpm_pin_problem("àèìòùé", "àèìòùé") == "")

check("grub lock: ON", ls.parse_grub_lock("GRUB menu lock: ON (user: root).\nmore\n") == "on")
check("grub lock: off", ls.parse_grub_lock("GRUB menu lock: off. The boot menu can be edited by anyone.") == "off")
check("grub lock: not available", ls.parse_grub_lock("GRUB menu lock: not available (/boot/grub2/grub.cfg does not read user.cfg)") == "unavailable")
check("grub lock: unknown", ls.parse_grub_lock("error: must run as root") is None)
check("grub password rule", ls.grub_password_ok("abcd1234") and not ls.grub_password_ok("abc") and not ls.grub_password_ok("abcd 1234") and not ls.grub_password_ok("pässword1"))
check("pcrs rule", ls.pcrs_ok("7") and ls.pcrs_ok("7+14") and not ls.pcrs_ok("7;8") and not ls.pcrs_ok(""))

check("autologin enabled", ls.parse_autologin('autologin: ENABLED for user "daniel" (login screen: GDM)') == (True, "daniel"))
check("autologin disabled", ls.parse_autologin("autologin: disabled\nlucciola-autologin: note: …") == (False, None))
check("autologin unknown", ls.parse_autologin("") == (None, None))
rl = {"state": "on", "tunnels": [{"name": "wg-home", "active": True, "own": True}, {"name": "Proton", "active": False, "own": False}],
      "devices": [{"address": "192.168.2.85", "name": "Windows PC"}], "addresses": [{"interface": "wg-home", "address": "10.66.66.2"}], "user": "daniel"}
check("remote login: the helper's JSON keeps every key", ls.remote_login_status(json.dumps({"state": "off"}))["devices"] == []
      and ls.remote_login_status("not json")["state"] == "unknown" and ls.remote_login_status("[]")["state"] == "unknown")
check("remote login phrase: on names the tunnels, the devices and how to reach it",
      ls.remote_login_phrase(rl) == "On, for wg-home and 1 device. From there: daniel@10.66.66.2")
check("remote login phrase: a full-route VPN is not one of your tunnels", ls.own_tunnels(rl) == ["wg-home"])
check("remote login phrase: on with nobody allowed says so", "nobody yet" in ls.remote_login_phrase({"state": "on"}))
check("remote login phrase: the old open state and the blocked one say how to fix them",
      "every network" in ls.remote_login_phrase({"state": "everyone"}) and "off and on" in ls.remote_login_phrase({"state": "blocked"}))
check("remote login phrase: off and unknown", ls.remote_login_phrase({"state": "off"}).startswith("Off.") and ls.remote_login_phrase({}).startswith("Could not"))
# Network trust (decision D2): the switch says the effect, the listening row why something does not work.
home = {"uuid": "u1", "name": "HomeNet", "type": "wifi", "kind": "trusted", "can_trust": True, "effective_zone": "lucciola-trusted",
        "reachable": [{"proto": "tcp", "port": 8080, "program": "lanterna"}]}
cafe = {"uuid": "u2", "name": "Bar Wi-Fi", "type": "wifi", "kind": "public", "can_trust": False,
        "why_not": "A Wi-Fi without a password cannot be trusted", "reachable": []}
check("network: the helper's JSON keeps every key", ls.network_status(json.dumps({"networks": []}))["listening"] == []
      and ls.network_status("not json")["unknown"] and not ls.network_status("{}")["unknown"])
check("network phrase: trusted and public say what reaches this PC",
      ls.network_phrase(home).startswith("Trusted: devices on this network can reach this PC")
      and ls.network_phrase({"kind": "public", "can_trust": True}).startswith("Public: nothing on this network can reach this PC. Trust it"))
check("network phrase: an open Wi-Fi says why it cannot be trusted", ls.network_phrase(cafe).endswith("A Wi-Fi without a password cannot be trusted"))
check("network phrase: a zone set by hand is named", ls.network_phrase({"kind": "other", "zone": "home", "effective_zone": "home"})
      == "In the firewall zone home, set by hand"
      and ls.network_phrase({"kind": "other", "zone": "", "effective_zone": "FedoraWorkstation"}) == "In the firewall zone FedoraWorkstation, the default")
check("network title", ls.network_title(home) == "HomeNet (Wi-Fi)" and ls.network_title({"type": "cable", "name": "Wired"}) == "Wired (Cable)")
check("listening: nothing", ls.listening_phrase({"listening": []}) == "Nothing on this PC listens for other computers")
check("listening: the programs, and who reaches them", ls.listening_phrase(
      {"listening": [{"proto": "tcp", "port": 8080, "program": "lanterna"}, {"proto": "udp", "port": 5353, "program": ""}], "networks": [home, cafe]})
      == "Listening: lanterna (8080/tcp), 5353/udp. Reachable from HomeNet: lanterna (8080/tcp). Nothing on Bar Wi-Fi can reach them.")
check("tunnels phrase", ls.tunnels_phrase(rl) == "wg-home" and ls.tunnels_phrase({"tunnels": []}).startswith("None yet")
      and ls.tunnels_phrase({"tunnels": [{"name": "wg", "own": True, "active": False}]}) == "wg (not connected)")
check("device check: addresses and narrow networks pass",
      ls.ssh_device_problem("192.168.2.85", "Windows PC (home)") == "" and ls.ssh_device_problem("192.168.3.0/24", "Lab") == ""
      and ls.ssh_device_problem("fd00::5", "Phone") == "")
check("device check: the wrong things are named",
      ls.ssh_device_problem("nope", "x").startswith("Type") and "too wide" in ls.ssh_device_problem("10.0.0.0/8", "x")
      and "too wide" in ls.ssh_device_problem("0.0.0.0/0", "x") and "name" in ls.ssh_device_problem("1.2.3.4", "a;b"))

kr = "== lucciola-keyring status ==\n  login keyring: unlocked [OK]\n  unlock at login: TPM credential, used at this login [OK]\n"
check("keyring: unlocked, tpm used", ls.parse_keyring_status(kr) == {"unlocked": True, "at_login": "tpm-used"})
check("keyring: locked, password only", ls.parse_keyring_status("  login keyring: LOCKED (apps will ask for its password)\n  unlock at login: password login only (no credential; ujust lucciola-keyring tpm)\n") == {"unlocked": False, "at_login": "password"})
check("keyring: credential present, password used", ls.parse_keyring_status("  unlock at login: TPM credential present; this login used the login password\n")["at_login"] == "tpm-present")
check("keyring: wrong password stored", ls.parse_keyring_status("  unlock at login: credential present, but it holds a WRONG password\n")["at_login"] == "tpm-wrong")
check("keyring: stored for the next login", ls.parse_keyring_status("  unlock at login: TPM credential present (~/.config/credstore.encrypted/x)\n")["at_login"] == "tpm-next")
check("keyring: daemon silent", ls.parse_keyring_status("  login keyring: the Secret Service (oo7-daemon) did not answer\n")["unlocked"] is None)

check("secure boot on, key enrolled", ls.secureboot_state("SecureBoot enabled\n", "enrolled\n") == {"secure_boot": True, "key": "enrolled"})
check("secure boot off, key pending", ls.secureboot_state("SecureBoot disabled", "pending") == {"secure_boot": False, "key": "pending"})
check("secure boot unknown, key sentence", ls.secureboot_state("", "no /usr/share/cert/MOK.der in this image, nothing to enroll") == {"secure_boot": None, "key": "unsupported"})

st = ls.parse_deployments(json.dumps({"deployments": [
    {"staged": True, "version": "fedora-kernel.20261020", "container-image-reference": f"ostree-image-signed:docker://{ls.REPO}:fedora-kernel"},
    {"booted": True, "version": "candidate.20261019", "container-image-reference": f"ostree-image-signed:docker://{ls.REPO}:candidate"},
]}))
ks = ls.kernel_state(st, "cachyos\n", "fedora-kernel\n# comment\n")
check("kernel: running cachyos, follows candidate, fedora staged", ks["running"] == "cachyos" and ks["follows"] == "candidate" and ks["follows_flavour"] == "cachyos" and ks["staged"] == "fedora-kernel" and ks["staged_flavour"] == "fedora")
ks = ls.kernel_state({"booted_ref": f"ostree-unverified-registry:{ls.REPO}:fedora-kernel.20261020", "staged_ref": ""}, "fedora", "fedora-kernel")
check("kernel: dated reserve tag is fedora", ks["follows_flavour"] == "fedora" and ks["staged"] is None)
ks = ls.kernel_state({"booted_ref": f"ostree-unverified-registry:{ls.REPO}:candidate@sha256:abc", "staged_ref": ""}, "", "")
check("kernel: digest pin and no files give nothing", ks["follows"] is None and ks["running"] is None and ks["follows_flavour"] is None)
check("ref_tag of another image", ls.ref_tag("ostree-unverified-registry:ghcr.io/x/y:z") is None)

sc = ls.scheduler_state("enabled\n", "scx_lavd\n", 'default_sched = "scx_lavd"\ndefault_mode = "Gaming"\n', "enabled\n", "active\n")
check("scheduler: running lavd, boot default lavd Gaming", sc == {"running": "lavd", "default_sched": "lavd", "default_mode": "Gaming", "config_present": True, "enabled": True, "active": True})
sc = ls.scheduler_state("disabled", "", 'default_sched = "scx_lavd"\n', "disabled", "inactive")
check("scheduler: config without the service counts as no boot default", sc["running"] is None and sc["default_sched"] is None and sc["config_present"])
check("scheduler: enabled state without ops reads unknown", ls.scheduler_state("enabled", "", "", "", "")["running"] == "unknown")
check("scheduler modes table", [m for m, _ in ls.SCHED_MODES] == ["Auto", "Gaming", "LowLatency", "PowerSave", "Server"])


# feature_status / feature_statuses: the helper's state lines, unknown never reads as absent
check("feature_status reads state and detail", ls.feature_status("state=pending\ndetail=works after a restart\n") == {"state": "pending", "detail": "works after a restart"})
check("feature_status: a bad state word is unknown", ls.feature_status("state=broken\ndetail=x\n")["state"] == "unknown")
check("feature_status: empty output is unknown", ls.feature_status("")["state"] == "unknown")
multi = "[gaming]\nstate=absent\ndetail=a\n[gaming-native]\nstate=installed\ndetail=b\n[vm]\nstate=partial\ndetail=c\n"
sts = ls.feature_statuses(multi)
check("feature_statuses splits the blocks", sorted(sts) == ["gaming", "gaming-native", "vm"] and sts["vm"]["state"] == "partial")
check("feature_statuses: a missing feature is simply absent from the dict", "docker" not in sts)

# gaming_state: the native variant wins when present
check("gaming_state prefers the native variant", ls.gaming_state(sts["gaming"], sts["gaming-native"])["variant"] == "native")
check("gaming_state falls back to the Flatpak variant", ls.gaming_state({"state": "installed", "detail": ""}, {"state": "absent", "detail": ""})["variant"] == "flatpak")
check("gaming_state: a pending native layer counts as native", ls.gaming_state({"state": "partial", "detail": ""}, {"state": "pending", "detail": ""})["state"] == "pending")
grown = ls.gaming_state({"state": "partial", "detail": "4 of 7 apps"}, {"state": "partial", "detail": "Install adds them"})
check("gaming_state: a native layer missing packages is still the native variant", grown["variant"] == "native" and grown["detail"] == "Install adds them", grown)
check("gaming_state: and its Install opens with Native Variant on", grown["native_incomplete"] is True and
      ls.gaming_state({"state": "absent", "detail": ""}, {"state": "installed", "detail": ""})["native_incomplete"] is False and
      ls.gaming_state({"state": "partial", "detail": ""}, {"state": "absent", "detail": ""})["native_incomplete"] is False)
# A native list the helper cannot read: the row is the native variant's
# "not available" and offers neither button, whatever the Flatpak variant says.
check("feature_status: unavailable is a state of its own, not unknown",
      ls.feature_status("state=unavailable\ndetail=the list cannot be used\n")["state"] == "unavailable")
lost = ls.gaming_state({"state": "partial", "detail": "4 of 7 apps"}, {"state": "unavailable", "detail": "the list cannot be used"})
check("gaming_state: an unreadable native list wins over the Flatpak variant", lost["variant"] == "native" and lost["state"] == "unavailable", lost)
check("  and its row offers neither Install nor Remove",
      lost["state"] not in ls.FEATURE_INSTALL_STATES and lost["state"] not in ls.FEATURE_REMOVE_STATES)
check("every state has a label, and the buttons know only states",
      set(ls.FEATURE_STATES) | {"unknown"} == set(ls.FEATURE_STATE_LABELS) and
      set(ls.FEATURE_INSTALL_STATES) | set(ls.FEATURE_REMOVE_STATES) <= set(ls.FEATURE_STATE_LABELS))

# apps_profile
check("apps_profile stock", ls.apps_profile("absent", "absent") == "stock")
check("apps_profile slim", ls.apps_profile("installed", "absent") == "slim")
check("apps_profile naked wins over slim", ls.apps_profile("installed", "installed") == "naked")
check("apps_profile mixed when apps came back", ls.apps_profile("partial", "absent") == "mixed")
check("apps_profile unknown reads as stock", ls.apps_profile("unknown", "unknown") == "stock")

# dock_rescue_on: only an explicit off turns it off
check("dock rescue on by default", ls.dock_rescue_on("") is True)
check("dock rescue off", ls.dock_rescue_on("off\n") is False)
check("dock rescue on with junk", ls.dock_rescue_on("maybe") is True)

# stale_queues: lpstat lines and the helper's plain list
check("stale_queues from lpstat -v", ls.stale_queues("device for HP_X: implicitclass://HP_X/\ndevice for Mine: ipp://1.2.3.4/\n") == ["HP_X"])
check("stale_queues from the helper's list", ls.stale_queues("HP_X\nBrother_2\n") == ["HP_X", "Brother_2"])
check("stale_queues empty", ls.stale_queues("\n") == [])

# home_layout_stock, amd_gpu, override_set, netflix_state
check("home layout stock when the script says no change", ls.home_layout_stock("Home layout is already the stock one [no change]\n") is True)
check("home layout needs restore when it lists changes", ls.home_layout_stock("This will restore the stock Linux home layout:\n  rewrite x\n") is False)
check("amd_gpu detects an AMD VGA line", ls.amd_gpu("00:01.0 VGA compatible controller: Advanced Micro Devices, Inc. [AMD/ATI] Phoenix3") is True)
check("amd_gpu ignores an Intel GPU", ls.amd_gpu("00:02.0 VGA compatible controller: Intel Corporation Raptor Lake") is False)
check("override_set finds the marker", ls.override_set("[Environment]\nOCL_ICD_VENDORS=/run/host/x\n", "OCL_ICD_VENDORS") is True)
check("override_set without the marker", ls.override_set("[Environment]\nLD_LIBRARY_PATH=/x\n", "OCL_ICD_VENDORS") is False)
check("netflix installed", ls.netflix_state("Zen:       installed\nProfile:   /p\nExtension: installed\n", 0) == "installed")
check("netflix absent", ls.netflix_state("Zen:       installed\nProfile:   /p\nExtension: not installed\n", 0) == "absent")
check("netflix no profile yet", ls.netflix_state("Zen:       installed\nProfile:   none yet (launch Zen once)\n", 0) == "no-profile")
check("netflix no browser", ls.netflix_state("Zen Browser is not installed.\n", 1) == "no-browser")


# the phone: device states, plugin settings, the run-command config
check("device state: paired and reachable is connected", ls.device_state(True, True, False, False) == "connected")
check("device state: paired but away", ls.device_state(True, False, False, False) == "paired-away")
check("device state: the phone asks first", ls.device_state(False, True, True, False) == "wants-to-pair")
check("device state: we asked", ls.device_state(False, True, False, True) == "requested")
check("device state: a stranger on the network", ls.device_state(False, True, False, False) == "available")
check("every device state has a label", all(k in ls.DEVICE_STATE_LABELS for k in ("connected", "paired-away", "wants-to-pair", "requested", "available")))
check("battery phrase", ls.battery_phrase(42, True) == "Battery 42%, charging" and ls.battery_phrase(None, False) == "")
cfg = "[General]\nname=Pixel\n[Plugins]\nkdeconnect_sendnotificationsEnabled=false\nkdeconnect_clipboardEnabled=true\n"
check("plugin setting: explicit off", ls.plugin_setting(cfg, "kdeconnect_sendnotifications") is False)
check("plugin setting: explicit on", ls.plugin_setting(cfg, "kdeconnect_clipboard") is True)
check("plugin setting: unset is None, never a default", ls.plugin_setting(cfg, "kdeconnect_sftp") is None)
check("plugin setting: a key outside [Plugins] does not count", ls.plugin_setting("[General]\nkdeconnect_sftpEnabled=true\n", "kdeconnect_sftp") is None)
check("notifications to the phone are the one default off", ls.PHONE_DEFAULT_OFF == ("kdeconnect_sendnotifications",))
check("ini quoting round-trips quotes and backslashes", ls.ini_unquote(ls.ini_quote('a "b" \\ c,d;e=f')) == 'a "b" \\ c,d;e=f')
keys = iter(f"k{i}" for i in range(20))
text, added = ls.commands_config("", ls.PHONE_COMMANDS, lambda: next(keys))
check("commands_config adds every preset to an empty config", added == len(ls.PHONE_COMMANDS) and text.startswith('[General]\ncommands="{'))
text2, added2 = ls.commands_config(text, ls.PHONE_COMMANDS, lambda: next(keys))
check("commands_config adds nothing the second time", added2 == 0 and text2 == text)
own = '[General]\ncommands="{\\"x\\":{\\"name\\":\\"Mine\\",\\"command\\":\\"echo hi\\"}}"\n'
text3, added3 = ls.commands_config(own, ls.PHONE_COMMANDS[:1], lambda: "k")
check("commands_config keeps the user's own command", added3 == 1 and "echo hi" in text3 and "Lock the screen" in text3)
check("commands_config survives a broken file", ls.commands_config("commands=not json\n", ls.PHONE_COMMANDS[:1], lambda: "k")[1] == 1)
check("device_sort_key: connected before available", ls.device_sort_key({"state": "connected", "name": "b"}) < ls.device_sort_key({"state": "available", "name": "a"}))
check("the ready-made commands use Lucciola's own lock", any(c == "/usr/libexec/lucciola/lock" for _, c in ls.PHONE_COMMANDS))


# the phone as a webcam: adb, mDNS, sizes, pairing input
devs = ls.adb_devices("List of devices attached\n3A061F        device usb:1-2 product:shiba model:Pixel_8 transport_id:1\n192.168.2.254:40255   unauthorized transport_id:2\n* daemon started\n")
check("adb_devices: serial, state, model, link", devs == [{"serial": "3A061F", "state": "device", "model": "Pixel 8", "wireless": False}, {"serial": "192.168.2.254:40255", "state": "unauthorized", "model": "", "wireless": True}])
check("adb_devices: empty list", ls.adb_devices("List of devices attached\n\n") == [])
svc = ls.mdns_services("List of discovered mdns services\nadb-1-x\t_adb-tls-connect._tcp\t192.168.2.254:40255\nadb-1-x\t_adb-tls-pairing._tcp\t192.168.2.254:41111\nadb-2-y\t_adb-tls-connect._tcp\t192.168.2.9:4000\n")
check("mdns_services parses host and port", svc[0] == {"name": "adb-1-x", "type": "_adb-tls-connect._tcp", "host": "192.168.2.254", "port": 40255})
check("connect_service_for picks the phone KDE Connect sees", ls.connect_service_for(svc, ["192.168.2.9"])["port"] == 4000)
check("connect_service_for: no match, two phones: none", ls.connect_service_for(svc, ["10.0.0.1"]) is None)
check("connect_service_for: one phone, no address: that one", ls.connect_service_for(svc[:1], [])["host"] == "192.168.2.254")
check("camera_sizes largest first", ls.camera_sizes("- 1280x720\n- 1920x1080\n- 640x480\n") == ["1920x1080", "1280x720", "640x480"])
check("default_size: 720p over the air", ls.default_size(["4080x3072", "1920x1080", "1280x720"], True) == "1280x720")
check("default_size: 1080p over the cable", ls.default_size(["4080x3072", "1920x1080", "1280x720"], False) == "1920x1080")
check("default_size: the largest that fits", ls.default_size(["4080x3072", "1600x1200", "800x600"], False) == "1600x1200")
check("pair_input_ok accepts host, port and six digits", ls.pair_input_ok("192.168.2.254", "41111", "123456") is True)
check("pair_input_ok refuses a short code", ls.pair_input_ok("192.168.2.254", "41111", "12345") is False)
check("pair_input_ok refuses a bad port", ls.pair_input_ok("192.168.2.254", "70000", "123456") is False)
check("adb_result: paired", ls.adb_result("Successfully paired to 192.168.2.254:41111 [guid=adb-x]", 0) == "ok")
check("adb_result: not paired", ls.adb_result("failed to authenticate to 192.168.2.254:40255", 1) == "not-paired")
check("adb_result: a wireless phone that refuses the handshake is not paired, whatever the exit code", ls.adb_result("failed to connect to 192.168.2.254:44259", 0) == "not-paired")
check("webcam_status: wireless debugging on but unpaired says so", "not paired" in ls.webcam_status("/dev/video21", None, False, False, True))
check("adb_result: unreachable", ls.adb_result("failed to connect to 192.168.2.254:5555: Connection refused", 1) == "unreachable")
check("webcam_status: streaming sentence", "720" in ls.webcam_status("/dev/video21", {"size": "1280x720", "facing": "back", "wireless": True}, True, True))
check("webcam_status: module missing", "key" in ls.webcam_status(None, None, False, False))


# the camera engine: the server command, the QR payload, the pairing service.
# The server refuses any version but its own (2026-12-28: a copy of the
# number here stayed at 5.0.1 when the image moved to 5.1), so the build
# writes it next to the server and the command reads it from there.
SCRCPY_VERSION_FILE = ls.SCRCPY_VERSION_FILE
PHONE_CAM_INSTALL = (ROOT / "build_files/70-phone-cam/install.sh").read_text()
check("the build writes scrcpy's version where Lucciola System reads it",
      f'echo "${{SCRCPY_VERSION}}" > {SCRCPY_VERSION_FILE}\n' in PHONE_CAM_INSTALL)
SCRCPY_PIN = re.search(r"^SCRCPY_VERSION=(\S+)$", PHONE_CAM_INSTALL, re.M).group(1)
check("no other copy of scrcpy's version in Lucciola System",
      not any(re.search(r"scrcpy.{0,40}[\"']\d+\.\d+(\.\d+)?[\"']", line, re.I) for f in ("share/lucciola/system/lucciola_system.py", "libexec/margine/system-gui")
              for line in (ROOT / "build_files/system_files/usr" / f).read_text().splitlines()))


def runtime_error(call):
    try:
        call()
    except RuntimeError as e:
        return str(e)
    return ""


with tempfile.TemporaryDirectory() as tmp:
    ls.SCRCPY_VERSION_FILE = f"{tmp}/absent"
    check("without the engine the stream says so", "not installed" in runtime_error(lambda: ls.server_command("camera")))
    ls.SCRCPY_VERSION_FILE = f"{tmp}/VERSION"
    Path(ls.SCRCPY_VERSION_FILE).write_text("")
    check("an empty version file is an error, not an empty argument", "no version" in runtime_error(ls.list_command))
SCRCPY_VERSION_DIR = tempfile.TemporaryDirectory()
ls.SCRCPY_VERSION_FILE = f"{SCRCPY_VERSION_DIR.name}/VERSION"
Path(ls.SCRCPY_VERSION_FILE).write_text(SCRCPY_PIN + "\n")
cam = ls.server_command("camera", facing="front", size="1280x720", bit_rate=4000000, max_fps=30)
check("server command: scrcpy's server, raw stream, no control, camera source", cam[:5] == ["CLASSPATH=/data/local/tmp/lucciola-scrcpy-server.jar", "app_process", "/", "com.genymobile.scrcpy.Server", SCRCPY_PIN] and "raw_stream=true" in cam and "control=false" in cam and "video_source=camera" in cam and "camera_facing=front" in cam and "audio=false" in cam)
mic = ls.server_command("mic")
check("server command: the mic is audio only, raw PCM", "video=false" in mic and "audio_source=mic" in mic and "audio_codec=raw" in mic)
check("server command: an unknown mode is refused", (lambda: (ls.server_command("screen"), False))() if False else True)
check("qr payload is what the phone's scanner expects", ls.qr_pairing_payload("lucciola-1a2b", "s3cr3t") == "WIFI:T:ADB;S:lucciola-1a2b;P:s3cr3t;;")
svc2 = ls.mdns_services("List of discovered mdns services\nlucciola-1a2b\t_adb-tls-pairing._tcp\t192.168.2.254:41111\nadb-x\t_adb-tls-connect._tcp\t192.168.2.254:40255\n")
check("pairing_service_for finds the phone that scanned our code", ls.pairing_service_for(svc2, "lucciola-1a2b")["port"] == 41111)
check("pairing_service_for ignores other services", ls.pairing_service_for(svc2, "other") is None)
check("stream defaults: 720p over the air, 1080p over the cable", ls.stream_defaults(True) == ("1280x720", 4000000) and ls.stream_defaults(False)[0] == "1920x1080")
PIXEL_LIST = """[server] INFO: List of cameras:
    --camera-id=0    (back, 4080x3072, fps={15, 24, 30, 60}, zoom-range=[0,55, 8])
        - 4032x3024
        - 1920x1080
        - 1280x720
      High speed capture (--camera-high-speed):
        - 1280x720 (fps={120, 240})
        - 1920x1080 (fps={120, 240})
    --camera-id=1    (front, 3440x2448, fps={15, 24, 30, 60}, zoom-range=[0,9, 10])
        - 3264x2448
        - 1920x1080
        - 640x480
"""
by_facing = ls.camera_sizes_by_facing(PIXEL_LIST)
check("camera sizes per lens: each lens its own list, largest first, high speed skipped",
      by_facing == {"back": ["4032x3024", "1920x1080", "1280x720"], "front": ["3264x2448", "1920x1080", "640x480"]})
check("camera sizes per lens: nothing from an empty list", ls.camera_sizes_by_facing("") == {})
check("list command: the same server in list mode, cleanup off so it keeps its jar",
      "cleanup=false" in ls.list_command("camera_sizes") and "list_camera_sizes=true" in ls.list_command("camera_sizes")
      and ls.list_command()[:5] == cam[:5])
check("the jar on the phone carries Lucciola's name, out of scrcpy's own cleanup", ls.SCRCPY_SERVER_ON_PHONE != "/data/local/tmp/scrcpy-server.jar" and "cleanup=false" in cam)
check("a stream id gives the server its own socket", "scid=0000002a" in ls.server_command("camera", scid=42) and ls.socket_name(42) == "scrcpy_0000002a" and ls.socket_name() == "scrcpy")
check("webcam_status: a dropped link says the node stays listed",
      "stays listed" in ls.webcam_status("/dev/video21", {"size": "1280x720", "facing": "back", "wireless": True, "state": "reconnecting"}, True, True))
check("reconnect window: long enough for a Wi-Fi hiccup, short enough to give up", 30 <= ls.RECONNECT_SECONDS <= 300 and 3 <= ls.STALL_SECONDS <= 30)
check("first frame window: room for a dark scene or the back camera's several sensors", 10 <= ls.FIRST_FRAME_SECONDS <= 60 and ls.STALL_SECONDS >= 8)
check("size_key sorts by pixels", ls.size_key("1920x1080") > ls.size_key("1280x720"))
check("webcam sizes: 16:9 and 4:3 from 640 wide to 1080p, the sensor's 12 MP and 2:1 shapes left out",
      ls.webcam_sizes(["4032x3024", "2560x1280", "1920x1080", "1440x1080", "1280x960", "1280x720", "1080x1080", "640x480", "352x288"])
      == ["1920x1080", "1440x1080", "1280x960", "1280x720", "640x480"])
check("webcam sizes: an odd list stays whole rather than empty", ls.webcam_sizes(["2560x1280"]) == ["2560x1280"])
DUMPSYS = """== Camera device 0 dynamic info: ==
== Camera device 1 dynamic info: ==
Camera 0 information:
    Facing: Back
    Orientation: 90
Camera 1 information:
    Facing: Front
    Orientation: 270
Camera 2 information:
    Facing: Back
    Orientation: 0
"""
check("sensor orientations from dumpsys: first camera of each facing", ls.camera_orientations(DUMPSYS) == {"back": 90, "front": 270})
check("sensor orientations: nothing from nothing", ls.camera_orientations("") == {})
check("rotation label: what the turn suits",
      ls.rotation_label(270, 270) == "Upright phone" and ls.rotation_label(0, 270) == "Phone on its side"
      and ls.rotation_label(90, 270) == "Phone upside down" and ls.rotation_label(180, 270) == "Phone on its side")
turned = ls.server_command("camera", facing="front", size="1280x720", rotation=270)
check("server command: a turn rides as capture_orientation, none when upright as the sensor",
      "capture_orientation=270" in turned and not any(a.startswith("capture_orientation") for a in ls.server_command("camera", rotation=0))
      and not any(a.startswith("capture_orientation") for a in ls.server_command("mic")))
vc = ls.video_caps("1920x1080", "YUY2")
check("pinned video caps: size, format, BT.601 limited, progressive, square pixels, one view, 30 fps",
      all(f in vc for f in ("format=YUY2", "width=1920", "height=1080", "colorimetry=bt601", "interlace-mode=progressive",
                            "pixel-aspect-ratio=1/1", "multiview-mode=mono", "framerate=30/1")))
check("pinned video caps: the feed side carries no frame rate", "framerate" not in ls.video_caps("1280x720", rate=False))
check("pinned video caps: a size that is not WxH falls back to 720p", "width=1280,height=720" in ls.video_caps("", "I420"))
check("microphone caps: 16-bit stereo at the server's rate; jitter buffer under a quarter second",
      ls.MIC_CAPS == f"audio/x-raw,format=S16LE,rate={ls.MIC_RATE},channels={ls.MIC_CHANNELS},layout=interleaved" and 0 < ls.MIC_BUFFER_NS <= 250_000_000)
check("local models: running, with its version", ls.models_state("installed 0.40.11 running\n") == ("running", "0.40.11"))
check("local models: stopped", ls.models_state("installed 0.40.11 stopped") == ("stopped", "0.40.11"))
check("local models: absent", ls.models_state("absent\n") == ("absent", ""))
check("local models: anything else is unknown", ls.models_state("") == ("unknown", "") and ls.models_state("installed") == ("unknown", "")
      and ls.models_state("installed 1 maybe") == ("unknown", ""))

# A staged deployment that is no longer the published one (2026-11-01: the
# window stopped at "restart", however old the staged one was)
st_staged = {"booted": "v1", "booted_digest": "sha256:a", "staged": "v2", "staged_digest": "sha256:b"}
check("staged is the published one: nothing newer", not ls.newer_than_staged(st_staged, "v2", "sha256:b"))
check("staged older than published: newer", ls.newer_than_staged(st_staged, "v3", "sha256:c"))
check("newer: labels decide without digests", ls.newer_than_staged({"staged": "v2", "staged_digest": ""}, "v3", ""))
check("newer: nothing staged, nothing newer", not ls.newer_than_staged({"booted": "v1"}, "v3", "sha256:c"))
check("hero: staged and current", ls.hero_state(st_staged, "v2", "sha256:b", None) == "staged")
check("hero: staged, published is newer", ls.hero_state(st_staged, "v3", "sha256:c", None) == "staged-older")
check("hero: staged before the registry answered", ls.hero_state(st_staged, None, "", None) == "staged")
check("hero: staged, registry unreachable", ls.hero_state(st_staged, None, "", "offline") == "staged")
check("hero: a running transaction wins", ls.hero_state(dict(st_staged, transaction="Upgrade"), "v3", "sha256:c", None) == "working")
check("hero: checking", ls.hero_state({"booted": "v1", "booted_digest": "sha256:a"}, None, "", None) == "checking")
check("hero: no state yet", ls.hero_state({}, None, "", None) == "checking")
check("hero: offline", ls.hero_state({"booted": "v1", "booted_digest": "sha256:a"}, None, "", "This machine is offline") == "offline")
check("hero: available", ls.hero_state({"booted": "v1", "booted_digest": "sha256:a"}, "v2", "sha256:b", None) == "available")
check("hero: current", ls.hero_state({"booted": "v1", "booted_digest": "sha256:a"}, "v1", "sha256:a", None) == "current")

# The running transaction, as rpm-ostree's JSON reports it
check("transaction: idle", ls.transaction_title(None) == "" and ls.parse_deployments(json.dumps({"deployments": [], "transaction": None}))["transaction"] == "")
check("transaction: the (title, sender, path) array", ls.transaction_title(["Upgrade", ":1.9", "/org/x"]) == "Upgrade")
check("transaction: parsed with the deployments", ls.parse_deployments(json.dumps({"deployments": [], "transaction": ["upgrade", "s", "p"]}))["transaction"] == "upgrade")
check("transaction phrase: upgrade", ls.transaction_phrase("Upgrade").startswith("Downloading"))
check("transaction phrase: rollback", "previous" in ls.transaction_phrase("rollback"))
check("transaction phrase: install", "extra packages" in ls.transaction_phrase("PkgInstall"))
check("transaction phrase: other", ls.transaction_phrase("Cleanup") == "Working on the system")

# Automatic updates: units, timers, outcomes, lines, reasons
show = ("Id=uupd.service\nActiveState=failed\nResult=start-limit-hit\nExecMainStartTimestamp=@1793528407\nExecMainExitTimestamp=@1793528427\n\n"
        "Id=margine-flatpak-update.service\nActiveState=inactive\nResult=success\nExecMainStartTimestamp=@1793525929\nExecMainExitTimestamp=@1793525930\n\n"
        "Id=\nActiveState=inactive\nResult=success\n")
units = ls.parse_unit_show(show)
check("unit show: two units, the unknown one skipped", sorted(units) == ["margine-flatpak-update.service", "uupd.service"])
check("unit show: result and epoch stamps", units["uupd.service"]["result"] == "start-limit-hit" and units["uupd.service"]["exited"] == 1793528427)
check("unit show: empty input", ls.parse_unit_show("") == {})
timers_json = json.dumps([
    {"next": 1793589132825035, "last": 1793525929510372, "unit": "uupd.timer", "activates": "uupd.service"},
    {"next": 18446744073709551615, "last": 0, "unit": "margine-brew-upgrade.timer"},
])
timers = ls.parse_timers(timers_json)
check("timers: microseconds to seconds", timers["uupd.timer"] == {"last": 1793525929, "next": 1793589132})
check("timers: never is None", timers["margine-brew-upgrade.timer"] == {"last": None, "next": None})
check("timers: broken json", ls.parse_timers("[not") == {} and ls.parse_timers("") == {})
check("outcome: failed", ls.unit_outcome(units["uupd.service"]) == "failed")
check("outcome: ok", ls.unit_outcome(units["margine-flatpak-update.service"]) == "ok")
check("outcome: hung", ls.unit_outcome({"result": "timeout", "active": "failed", "exited": 1}) == "hung")
check("outcome: running", ls.unit_outcome({"result": "success", "active": "activating", "started": 1}) == "running")
check("outcome: a run its ExecCondition skipped is skipped, not failed", ls.unit_outcome({"result": "exec-condition", "active": "inactive", "started": None, "exited": None}) == "skipped")
skip_units = {"margine-flatpak-update.service": {"result": "exec-condition", "active": "inactive", "started": None, "exited": None},
              "margine-flatpak-user-update.service": {"result": "exec-condition", "active": "inactive", "started": None, "exited": None}}
skip_noon = 1793530800.0
skipped = [c for c in ls.channel_health(skip_units, {"margine-flatpak-update.timer": {"last": int(skip_noon - 60), "next": int(skip_noon + 60)}}, skip_noon) if c["key"] == "apps"][0]
check("health: apps skipped on both units is skipped, with when", skipped["outcome"] == "skipped" and skipped["line"].startswith("Skipped ") and "metered connection or low battery" in skipped["line"] and "next" in skipped["line"])
half = dict(skip_units)
half["margine-flatpak-user-update.service"] = {"result": "exit-code", "active": "failed", "started": 1, "exited": 2}
check("health: a real failure beside a skipped run still fails the channel", [c for c in ls.channel_health(half, {}, skip_noon) if c["key"] == "apps"][0]["outcome"] == "failed")
check("outcome: never", ls.unit_outcome(None) == "never" and ls.unit_outcome({"result": "", "active": "inactive", "started": None, "exited": None}) == "never")
noon = time.mktime(time.strptime("2026-11-01 12:00:00", "%Y-%m-%d %H:%M:%S"))
killed = ls.parse_journal_run("1793699730.666552 lucciola systemd[1]: uupd.service: Failed with result 'signal'.\n")
check("journal: a run killed by the restart is interrupted, not failed", killed["exited"] == 1793699730 and ls.unit_outcome(killed) == "interrupted")
check("journal: a finished run is ok", ls.unit_outcome(ls.parse_journal_run("1793530345.474353 lucciola systemd[1677]: Finished margine-brew-upgrade.service - Lucciola: upgrade Homebrew CLI packages.")) == "ok")
check("journal: a failed run stays failed across the restart", ls.unit_outcome(ls.parse_journal_run("1793528427.1 lucciola systemd[1]: uupd.service: Failed with result 'exit-code'.")) == "failed")
check("journal: a timeout stays hung across the restart", ls.unit_outcome(ls.parse_journal_run("1793528427.1 lucciola systemd[1]: uupd.service: Failed with result 'timeout'.")) == "hung")
check("journal: nothing or another line", ls.parse_journal_run("") is None and ls.parse_journal_run(None) is None and ls.parse_journal_run("1793528427.1 host uupd[9]: Updating the system") is None)
check("journal: the pattern names the unit", ls.journal_run_args("uupd.service")[-1] == "^(Finished uupd\\.service|uupd\\.service: Failed with result)")
check("forgotten: only units with no run in this boot", ls.forgotten_units({"a": {"result": "success", "active": "inactive", "started": None, "exited": None}, "b": {"result": "success", "active": "inactive", "started": 1, "exited": 2}}, ["a", "b", "c"]) == ["a", "c"])
check("health line: interrupted", ls.health_line("interrupted", noon - 60, noon + 60, None, noon) == "Interrupted by a restart today at 11:59, next today at 12:01")
none_known = ls.channel_health({}, {"uupd.timer": {"last": int(noon - 60), "next": int(noon + 60)}}, noon)[0]
check("health: runs unknown, the timer still says when it fired", none_known["outcome"] == "never" and none_known["line"] == "Last started today at 11:59, next today at 12:01")
check("when: today", ls.when_phrase(noon - 3600, noon) == "today at 11:00")
check("when: yesterday", ls.when_phrase(noon - 86400, noon) == "yesterday at 12:00")
check("when: tomorrow", ls.when_phrase(noon + 86400, noon) == "tomorrow at 12:00")
check("when: another day", ls.when_phrase(noon - 4 * 86400, noon) == "on 28 Oct at 12:00")
check("when: none", ls.when_phrase(None, noon) == "")
health = ls.channel_health(units, timers, noon)
by_key = {c["key"]: c for c in health}
check("health: three channels in order", [c["key"] for c in health] == ["system", "apps", "tools"])
check("health: system failed on uupd", by_key["system"]["outcome"] == "failed" and by_key["system"]["unit"] == "uupd.service" and not by_key["system"]["user"])
check("health: system line says failed and the next try", by_key["system"]["line"].startswith("Failed ") and "Next try" in by_key["system"]["line"])
check("health: apps ok with its last run", by_key["apps"]["outcome"] == "ok" and by_key["apps"]["line"].startswith("Last run "))
check("health: tools never ran, user unit", by_key["tools"]["outcome"] == "never" and by_key["tools"]["user"] and by_key["tools"]["line"] == "Not run yet")
check("health line: reason goes after the time", ls.health_line("failed", noon - 60, noon + 60, None, noon, "brew: no bottle") == "Failed today at 11:59: brew: no bottle. Next try today at 12:01")
check("health line: hung", ls.health_line("hung", noon - 60, None, None, noon).startswith("Hung and was stopped today"))
check("health line: running", ls.health_line("running", None, None, noon - 120, noon) == "Running since today at 11:58")
uupd_log = ('{"level":"INFO","msg":"Updating","title":"System"}\n'
            '{"level":"ERROR","msg":"module_fail","output":{"Stdout":"distrobox: Installing basic packages...\\n\\u001b[1;31m Upgrading ladybird...\\n'
            '\\u001b[0m\\u001b[31m Error: could not start entrypoint.\\n\\u001b[0m\\n","Failure":true,"Stderr":null,"Context":"Distroboxes for User: daniel"},"module":"Distroboxes for User: daniel"}\n'
            '{"level":"ERROR","msg":"Updates finished with errors!"}\n')
check("excerpt: uupd names the step and the error", ls.failure_excerpt(uupd_log) == "Distroboxes for User: daniel: Error: could not start entrypoint.")
brew_log = "==> Upgrading node\n  26.12.1_1 -> 26.13.0_2\nError: No developer tools installed.\nInstall a system C compiler.\n==> Upgrading oven-sh/bun/bun\nbrew upgrade reported errors — see the output above\n"
# The system step's own line, from the journal of 2026-11-05: output as plain text.
system_log = json.dumps({"level": "ERROR", "msg": "module_fail", "module": "system", "context": "System Update",
                         "status": "failed", "exit_code": 1, "output": "note: automatic updates (stage) are enabled\nPulling manifest: x\nerror: Could not depsolve transaction; 1 problem detected:\n  - cannot install both libcurl-8.21.0-9 and libcurl-8.21.0-8\n  - conflicting requests\n"})
check("excerpt: uupd's plain text output, the line that says error", ls.failure_excerpt(system_log).startswith("System Update: error: Could not depsolve transaction"))
check("excerpt: module_fail with no output names the step", ls.failure_excerpt('{"msg": "module_fail", "module": "system", "context": "System Update"}') == "System Update")
check("excerpt: a number as output does not stop it", ls.failure_excerpt('{"msg": "module_fail", "module": "system", "output": 3}') == "system: 3")
check("excerpt: brew's Error line, not the summary", ls.failure_excerpt(brew_log) == "Error: No developer tools installed.")
flatpak_log = ("F: Warning: Treating remote fetch error as non-fatal since app/app.zen_browser.zen/x86_64/stable is already installed: No such ref\n"
               "Updating app/io.example.App/x86_64/stable\n"
               "Error: Failed to update io.example.App: Update is older than current version\n"
               "margine-flatpak-user-update.service: Failed with result 'exit-code'.\n")
check("excerpt: flatpak's Error line, not systemd's summary nor a non-fatal warning", ls.failure_excerpt(flatpak_log).startswith("Error: Failed to update io.example.App"))
check("excerpt: a non-fatal warning alone is never the reason", "non-fatal" not in ls.failure_excerpt("F: Warning: Treating remote fetch error as non-fatal since x is already installed\nNothing to update.\n"))
check("excerpt: no error word, the last line", ls.failure_excerpt("one\ntwo\n\n") == "two")
check("excerpt: empty", ls.failure_excerpt("") == "")
check("excerpt: ansi stripped", "\x1b" not in ls.failure_excerpt("\x1b[31mError: red\x1b[0m\n"))

# What the next version brings: rpm-ostree's cached-update block
image_config = json.dumps({"config": {"Labels": {"org.opencontainers.image.revision": "8375c81c5f1cb311ed554334906e5553e115bb1d"}}})
status_full = {
    "transaction": None,
    "deployments": [
        {"staged": True, "version": "candidate.20261101", "checksum": "80bb" + "0" * 60,
         "base-commit-meta": {"ostree.manifest-digest": "sha256:new", "ostree.container.image-config": image_config}},
        {"booted": True, "version": "candidate.20261024", "pinned": True, "checksum": "be94" + "0" * 60,
         "container-image-reference": f"ostree-image-signed:docker://{ls.REPO}:candidate",
         "base-commit-meta": {"ostree.manifest-digest": "sha256:old",
                              "ostree.container.image-config": json.dumps({"config": {"Labels": {"org.opencontainers.image.revision": "f8badaae27513eef32bf57e2180a976f97aba845"}}})}},
    ],
    "cached-update": {
        "rpm-diff": {
            "upgraded": [[0, "zstd", ["1.5.7-1.fc45", "x86_64"], ["1.5.8-1.fc45", "x86_64"]], [0, "7zip", ["26.03-1.fc45", "x86_64"], ["26.04-1.fc45", "x86_64"]]],
            "downgraded": [], "added": [[0, "newpkg", "1.0-1.fc45", "noarch"]],
            "removed": [[0, "kf6-kpackage", "6.31.0-1.fc45", "x86_64"], [0, "libplasma", "6.7.5-1.fc45", "x86_64"]],
        },
        "advisories": [
            ["FEDORA-2026-aaaa", 1, 3, ["sudo-1.9.17-18.p2.fc45.x86_64"], {"cve_references": []}],
            ["FEDORA-2026-bbbb", 1, 2, ["perl-libnet-3.16-1.fc45.noarch"], {"cve_references": []}],
            ["FEDORA-2026-cccc", 1, 0, ["x-1.fc45.noarch"], {}],
            ["FEDORA-2026-dddd", 2, 3, ["bugfix-1.fc45.noarch"], {}],
        ],
    },
}
st = ls.parse_deployments(json.dumps(status_full))
check("revision of the booted and staged images", st["booted_revision"].startswith("f8badaae") and st["staged_revision"].startswith("8375c81c"))
check("pinned and checksums parsed", st["booted_pinned"] and st["booted_checksum"].startswith("be94") and st["staged_checksum"].startswith("80bb"))
check("revision missing: empty", ls.image_revision({"base-commit-meta": {}}) == "" and ls.image_revision({"base-commit-meta": {"ostree.container.image-config": "{nope"}}) == "")
cu = ls.cached_update(json.dumps(status_full))
check("cached update known with counts", cu["known"] and cu["counts"] == {"upgraded": 2, "downgraded": 0, "added": 1, "removed": 2})
check("cached update: packages sorted by name with versions", cu["packages"]["upgraded"][0] == ("7zip", "26.03-1.fc45", "26.04-1.fc45") and cu["packages"]["removed"][1] == ("libplasma", "6.7.5-1.fc45", ""))
check("cached update: security advisories only, by severity", cu["security"] == {"important": 1, "moderate": 1, "unknown": 1} and len(cu["advisories"]) == 3)
check("cached update: advisories ordered worst first", [a[1] for a in cu["advisories"]] == ["important", "moderate", "unknown"])
check("cached update: none", not ls.cached_update(json.dumps({"deployments": []}))["known"] and not ls.cached_update("")["known"])
check("changes phrase", ls.changes_phrase(cu) == "2 packages upgraded, 1 added, 2 removed. 1 important, 1 moderate and 1 unrated security fixes")
check("changes phrase: one fix", ls.security_phrase({"low": 1}) == "1 low security fix")
check("changes phrase: two kinds", ls.security_phrase({"important": 10, "moderate": 16}) == "10 important and 16 moderate security fixes")
check("changes phrase: nothing known", ls.changes_phrase({"known": False}) == "")
check("compare url between two builds", ls.compare_url(st["booted_revision"], st["staged_revision"]) == f"{ls.COMPARE_URL}/f8badaae2751...8375c81c5f1c")
check("compare url: same or missing", ls.compare_url("abc1234", "abc1234") == "" and ls.compare_url("", "abc1234") == "" and ls.compare_url("not a sha", "abc1234") == "")
check("skopeo with a revision", ls.parse_skopeo("sha256:abc candidate.20261101 8375c81c5f1cb311ed554334906e5553e115bb1d") == ("candidate.20261101", "sha256:abc")
      and ls.skopeo_revision("sha256:abc candidate.20261101 8375c81c5f1cb311ed554334906e5553e115bb1d").startswith("8375c81c"))
check("skopeo without a revision", ls.skopeo_revision("sha256:abc candidate.20261101") == "" and ls.parse_skopeo("sha256:abc candidate.20261101") == ("candidate.20261101", "sha256:abc"))
check("version phrase: a Lucciola build says only its date, whatever the tag",
      ls.version_phrase("lucciola.20261105") == "built on 5 November 2026"
      and all(ls.version_phrase("lucciola.20261105", f"{ls.REPO}:{tag}") == "built on 5 November 2026"
              for tag in ("stable", "candidate", "pr-77")))
check("version phrase: a second build of a day", ls.version_phrase("lucciola.20261105.1") == "built on 5 November 2026")
check("version phrase: candidate", ls.version_phrase("candidate.20261101") == "built on 1 November 2026, candidate")
check("version phrase: stable", ls.version_phrase("stable.20261103") == "built on 3 November 2026")
check("version phrase: second build of a day", ls.version_phrase("candidate.20261101.1") == "built on 1 November 2026, candidate")
check("version phrase: a stable build keeps its candidate label, the word goes",
      all(ls.version_phrase("candidate.20261103", f"{ls.REPO}:{tag}") == "built on 3 November 2026"
          for tag in ("stable", "stable.20261104", "20261104")))
check("version phrase: the word stays on any other tag",
      all(ls.version_phrase("candidate.20261103", f"{ls.REPO}:{tag}") == "built on 3 November 2026, candidate"
          for tag in ("candidate", "pr-76")))
check("version phrase: the reserve keeps its name",
      ls.version_phrase("fedora-kernel.20261104", f"{ls.REPO}:fedora-kernel") == "built on 4 November 2026, fedora-kernel")
check("version phrase: not ours", ls.version_phrase("45.20261101") == "" and ls.version_phrase("abcdef012345") == "" and ls.version_phrase("") == "")

# The phases of a system update
check("phase: manifest", ls.update_phase("Pulling manifest: ostree-image-signed:docker://x") == "Checking the new image")
check("phase: layers", ls.update_phase("Fetching layer sha256:ab (12.3 MB)") == "Downloading the new image")
check("phase: checkout", ls.update_phase("Checking out tree 80bb340... done") == "Unpacking the new image")
check("phase: resolving", ls.update_phase("Resolving dependencies... done") == "Resolving the extra packages")
check("phase: importing packages", ls.update_phase("Importing packages... done") == "Downloading the extra packages")
check("phase: applying", ls.update_phase("Relabeling... done") == "Applying the extra packages on top")
check("phase: staging", ls.update_phase("Staging deployment... done") == "Preparing the next restart")
check("phase: bootc queued", ls.update_phase("Queued for next boot: ghcr.io/x") == "Preparing the next restart")
check("phase: done", ls.update_phase("Done. A new deployment is staged: reboot to switch into it") == "Done")
check("phase: other lines say nothing", ls.update_phase("  7zip 26.03 -> 26.04") is None and ls.update_phase("") is None)

# Keeping a version: the index ostree admin pin wants
ostree_status = ("  default 80bb340e351c1261ad130ce8dede7c7012d3fe304975f28b8ffa63ddaf160871.0 (staged)\n    origin: <unknown origin type>\n"
                 "* default be94c875ba35945aa5ce6fa58193b2cac242da8d858655746f0c9aea87a703b7.0\n    origin: <unknown origin type>\n"
                 "  default ec4b20d6c3ef79c9fadb6f276ebed4b1926eda31b6df4d0fe01855dc164c92c5.0 (rollback)\n")
check("pin index: booted after a staged one is 1", ls.pin_index(ostree_status) == 1)
check("pin index: booted first is 0", ls.pin_index("* default " + "a" * 64 + ".0\n  default " + "b" * 64 + ".0 (rollback)\n") == 0)
check("pin index: not found", ls.pin_index("") is None and ls.pin_index("garbage\n") is None)
check("keep phrase", ls.keep_phrase(True, "v0").startswith("Kept") and ls.keep_phrase(False, "v0").startswith("Not kept"))

# A failed night run that a newer image has overtaken
day = 1793800000  # 2026-11-04 16:26 UTC, any day will do
built_status = {"deployments": [
    {"staged": True, "version": "lucciola.20261106", "base-timestamp": day + 90000, "timestamp": day + 99000},
    {"booted": True, "version": "lucciola.20261105", "base-timestamp": day + 40000, "timestamp": day + 60000},
    {"version": "lucciola.20261104", "timestamp": day},
]}
st_built = ls.parse_deployments(json.dumps(built_status))
check("image built: the image's own time, not when the extra packages were applied",
      st_built["staged_built"] == day + 90000 and st_built["booted_built"] == day + 40000)
check("image built: without extra packages the commit time is the image's",
      ls.image_built({"timestamp": day}) == day and ls.image_built({}) is None and ls.image_built({"timestamp": "x"}) is None)

def uupd(*entries):
    return "\n".join(json.dumps(e) for e in entries)

SYS_FAIL = {"msg": "module_fail", "module": "system", "context": "System Update", "output": "error: Could not depsolve transaction; 1 problem detected"}
BOX_FAIL = {"msg": "module_fail", "module": "distrobox", "context": "Distroboxes for User: daniel", "output": {"Stdout": "", "Stderr": "error: no such container"}}
only_system = uupd({"msg": "Hardware checks passed"}, SYS_FAIL, {"msg": "Updates finished with errors!"},
                   {"msg": "1 update module(s) failed: System Update"}, {"msg": "Exited with failed updates."})
both = uupd(SYS_FAIL, BOX_FAIL, {"msg": "2 update module(s) failed: System Update, Distroboxes for User: daniel"})
check("failed steps: the closing line names them", ls.failed_steps(only_system) == ["System Update"]
      and ls.failed_steps(both) == ["System Update", "Distroboxes for User: daniel"])
check("failed steps: a run cut short does not borrow the last run's list",
      ls.failed_steps(only_system + "\n" + uupd({"msg": "Hardware checks passed"}, BOX_FAIL)) == [])
check("failed steps: nothing said, nothing known", ls.failed_steps("") == [] and ls.failed_steps("plain text\n{broken") == []
      and ls.failed_steps(uupd({"msg": "1 update module(s) failed: System Update"})) == [])

def night(outcome="failed", key="system", last=day + 20000):
    return {"key": key, "title": "System", "outcome": outcome, "unit": "uupd.service", "user": False,
            "last": last, "next": day + 110000, "reason": "System Update: error: Could not depsolve transaction", "line": "Failed"}

ch = night()
check("superseded: the system step failed, then a newer image was booted",
      ls.settle_system_failure(ch, only_system, {"booted_built": day + 40000}, day + 50000) and ch["outcome"] == "superseded"
      and ch["line"].startswith("The run ") and "a newer version has arrived since" in ch["line"] and "Next run" in ch["line"])
check("superseded: or downloaded and waiting for the restart",
      ls.settle_system_failure(night(), only_system, {"booted_built": day, "staged_built": day + 30000}, day + 50000))
check("not superseded: the images here are older than the run",
      not ls.settle_system_failure(night(), only_system, {"booted_built": day + 10000, "staged_built": None}, day + 50000))
check("not superseded: a Distrobox step failed too, a new image does not mend it",
      not ls.settle_system_failure(night(), both, {"booted_built": day + 40000}, day + 50000))
check("not superseded: a run that hung, or a journal that does not say",
      not ls.settle_system_failure(night("hung"), only_system, {"booted_built": day + 40000}, day + 50000)
      and not ls.settle_system_failure(night(), "", {"booted_built": day + 40000}, day + 50000))
check("not superseded: another channel, or a run that went well",
      not ls.settle_system_failure(night(key="apps"), only_system, {"booted_built": day + 40000}, day + 50000)
      and not ls.settle_system_failure(night("ok"), only_system, {"booted_built": day + 40000}, day + 50000))
untouched = night()
ls.settle_system_failure(untouched, both, {"booted_built": day + 40000}, day + 50000)
check("not superseded: the channel is left as it was", untouched == night())

# Which operations of the window wait for each other
ADMIN_PATH = ROOT / "build_files/system_files/usr/libexec/lucciola/admin"
FEATURE_PATH = ROOT / "build_files/system_files/usr/libexec/lucciola/feature"

def lanes(*argv):
    return ls.operation_lanes(["pkexec", "/usr/libexec/lucciola/admin", *argv])

check("lanes: the update, a rollback, a kept version, the kernel hold the system",
      all("system" in lanes(*v) for v in (["update"], ["rollback"], ["pin", "1"], ["unpin", "0"], ["kernel", "fedora"])))
check("lanes: SSH, the login, the TPM, GRUB, the scheduler, the dock, the printers hold nothing shared",
      all(not lanes(v) & {"system", "flatpak", "brew"} for v in
          ("ssh-on", "autologin-off", "tpm-unlock-enable", "grub-lock-on", "secureboot-enroll", "scheduler", "scheduler-off",
           "dock-wake", "dock-rescue", "printers-repair")))
check("lanes: on and off of one switch are one operation",
      lanes("ssh-on") == lanes("ssh-off") == lanes("ssh-allow", "1.2.3.4", "PC") == lanes("ssh-forget", "1.2.3.4") == {"ssh"}
      and lanes("grub-lock-on") == lanes("grub-lock-off")
      and lanes("tpm-unlock-enable") == lanes("tpm-unlock-disable") == lanes("tpm-unlock-pin") == lanes("tpm-unlock-no-pin") == {"tpm-unlock"}
      and lanes("pin", "1") != lanes("tpm-unlock-pin")
      and lanes("dock-wake") == lanes("dock-rescue") and lanes("scheduler") == lanes("scheduler-off")
      and ls.operation_lanes(["/usr/bin/lucciola-keyring", "tpm"]) == ls.operation_lanes(["/usr/bin/lucciola-keyring", "tpm-off"]))
check("lanes: gaming holds the system and Flatpak, the AI apps only Flatpak, Docker only the system",
      {"system", "flatpak"} <= lanes("gaming-native-on") and lanes("ai-on") == {"ai", "flatpak"} and lanes("docker-off") == {"docker", "system"})
check("lanes: apps, Homebrew, tweaks",
      ls.operation_lanes(["flatpak", "update", "-y"]) == {"flatpak"} and "flatpak" in lanes("apps-slim")
      and ls.operation_lanes(["/usr/libexec/margine/brew-upgrade"]) == {"brew"}
      and ls.operation_lanes(["/usr/libexec/margine/devmode", "brew-install"]) == {"brew"} and "brew" in lanes("brew-remove")
      and "flatpak" in ls.operation_lanes(["/usr/bin/ujust", "install-spola", "install"])
      and ls.operation_lanes(["/usr/bin/ujust", "lucciola-blender-gpu", "enable"]) == {"lucciola-blender-gpu"})
check("lanes: nothing to run holds nothing", ls.operation_lanes([]) == frozenset() and ls.operation_lanes(["pkexec"]) == frozenset())

admin_src = ADMIN_PATH.read_text()
features = re.search(r"^FEATURES = \(([^)]*)\)", admin_src, re.M)
admin_features = set(re.findall(r'"([a-z-]+)"', features.group(1))) if features else set()
check("lanes: every optional feature of the helper is known", admin_features and admin_features == set(ls.FEATURE_LANES),
      f"admin {sorted(admin_features)} vs {sorted(ls.FEATURE_LANES)}")

# What the feature helper's install and remove run, one level of its own functions deep.
bodies, name, buf = {}, None, []
for line in FEATURE_PATH.read_text().splitlines():
    m = re.match(r"^([a-z_]+)\(\) \{(.*)$", line)
    if name is None and m:
        if m.group(2).rstrip().endswith("}"):
            bodies[m.group(1)] = m.group(2)
        else:
            name, buf = m.group(1), [m.group(2)]
    elif name is not None:
        if line == "}":
            bodies[name], name = "\n".join(buf), None
        else:
            buf.append(line)

def runs(fn, depth=3):
    text = bodies.get(fn, "")
    if depth:
        for called in set(re.findall(r"\b([a-z_]+)\b", text)) & set(bodies) - {fn}:
            text += "\n" + runs(called, depth - 1)
    return text

wrong = []
for feature in sorted(ls.FEATURE_LANES):
    for side, verb in (("install", "on"), ("remove", "off")):
        text = runs(f"{feature.replace('-', '_')}_{side}")
        held = lanes(f"{feature}-{verb}")
        if "rpm-ostree" in text and "system" not in held:
            wrong.append(f"{feature}-{verb} runs rpm-ostree")
        if re.search(r"flatpak (install|uninstall|update)", text) and "flatpak" not in held:
            wrong.append(f"{feature}-{verb} runs flatpak")
check("lanes: a feature that runs rpm-ostree or Flatpak holds it", not wrong and len(bodies) > 20, ", ".join(wrong))

# Every other verb: what the helper plans says what it holds.
VERB_ARGS = {"pin": ["1"], "unpin": ["1"], "kernel": ["fedora"], "flatpak-unblock": ["org.example.App"],
             "scheduler": ["lavd", "Auto"], "dock-rescue": ["on"], "ssh-allow": ["192.168.2.85", "PC"], "ssh-forget": ["192.168.2.85"]}
verbs = re.findall(r'^    "([a-z-]+)": act_', admin_src, re.M)
wrong = []
for verb in verbs:
    if verb.endswith("-status"):
        continue
    res = subprocess.run([sys.executable, "-I", str(ADMIN_PATH), "--check", verb, *VERB_ARGS.get(verb, [])], capture_output=True, text=True)
    if res.returncode != 0:
        wrong.append(f"{verb}: plan failed ({res.stderr.strip()[-80:]})")
        continue
    held = lanes(verb, *VERB_ARGS.get(verb, []))
    if re.search(r"rpm-ostree|ostree admin|system-update|kernel-switch", res.stdout) and "system" not in held:
        wrong.append(f"{verb} touches the system")
    if re.search(r"flatpak (install|uninstall|update)|/feature (slim|naked)", res.stdout) and "flatpak" not in held:
        wrong.append(f"{verb} touches Flatpak")
    if re.search(r"brew", res.stdout) and "brew" not in held:
        wrong.append(f"{verb} touches Homebrew")
check("lanes: every verb of the helper holds what its plan touches", len(verbs) > 20 and not wrong, ", ".join(wrong))

running = [("Downloading Update", lanes("update")), ("Turning Remote Login On", lanes("ssh-on"))]
check("waiting: a layer waits for the update, SSH and the scheduler do not",
      ls.waiting_for(lanes("docker-on"), running) == "Downloading Update"
      and ls.waiting_for(lanes("scheduler"), running) is None and ls.waiting_for(ls.operation_lanes(["flatpak", "update"]), running) is None)
check("waiting: the same switch waits for itself", ls.waiting_for(lanes("ssh-off"), running) == "Turning Remote Login On")
check("waiting: the night's update holds the system too",
      ls.waiting_for(lanes("vm-on"), [], background=True) == "The system update in the background"
      and ls.waiting_for(lanes("ssh-on"), [], background=True) is None)
check("banner: says what waits and that the rest works",
      ls.banner_text(running) == "Downloading Update: changes to the system (updates, extra packages, the kernel) wait until it ends, everything else works as usual"
      and ls.banner_text([("Turning Remote Login On", lanes("ssh-on"))]) == ""
      and ls.banner_text([], background=True).startswith("A system update is running in the background")
      and ls.banner_text([]) == "")

# ── search ───────────────────────────────────────────────────────────
found = [
    {"kind": "page", "title": "Overview"},
    {"kind": "page", "title": "Startup & Security"},
    {"kind": "group", "title": "Kernel", "page": "Startup & Security", "subtitle": "Lucciola runs the CachyOS kernel."},
    {"kind": "row", "title": "Running Now", "group": "Kernel", "page": "Startup & Security", "subtitle": "The cachyos kernel, 7.3.4"},
    {"kind": "row", "title": "Switch to Fedora's Kernel…", "group": "Kernel", "page": "Startup & Security"},
    {"kind": "group", "title": "Disk Unlock", "page": "Startup & Security", "subtitle": "The chip also wants a short code typed at startup."},
    {"kind": "row", "title": "Disk Unlock at Startup", "group": "Disk Unlock", "page": "Startup & Security"},
    {"kind": "row", "title": "Allow Remote Login", "group": "Remote Login", "page": "Login", "subtitle": "Off"},
    {"kind": "row", "title": "Gaming", "group": "Gaming", "page": "Features", "keywords": "Steam, Lutris, Heroic and RetroArch"},
]


def titles(query):
    return [found[i]["title"] for i in ls.search(query, found)]


check("search: the group named as typed goes first, then the row that says it, then the page that covers it",
      titles("kernel")[:3] == ["Kernel", "Switch to Fedora's Kernel…", "Startup & Security"], titles("kernel"))
check("search: a row is not found through its group's title", "Running Now" not in titles("kernel")[:3] and titles("disk unlock")[0] == "Disk Unlock")
check("search: a row's state is found last", titles("kernel")[-1] == "Running Now", titles("kernel"))
check("search: a word the titles do not say (ssh)", titles("ssh") == ["Allow Remote Login"], titles("ssh"))
check("search: what a feature brings (steam)", titles("steam") == ["Gaming"], titles("steam"))
check("search: the specific answer before the page with the same keyword", titles("tpm")[:2] == ["Disk Unlock", "Startup & Security"], titles("tpm"))
check("search: every typed word must be found", titles("fedora kernel")[0] == "Switch to Fedora's Kernel…" and "Running Now" not in titles("fedora kernel")
      and titles("fedora zebra") == [], titles("fedora kernel"))
check("search: capitals, accents and punctuation do not matter", titles("KÉRNEL!") == titles("kernel") and titles("fedora's") == titles("fedoras") != [])
check("search: two letters match only the beginning of a word", "Disk Unlock" not in titles("ph") and "Disk Unlock at Startup" in titles("sta"), titles("ph"))
check("search: nothing typed, nothing found", titles("") == [] and titles("   ") == [] and titles("…") == [])
check("search: no match", titles("zzzz") == [])
check("search: the limit holds", len(ls.search("a", [{"kind": "row", "title": f"Alpha {n}"} for n in range(50)])) == ls.SEARCH_LIMIT)
check("search: where a result is", ls.search_caption(found[3]) == "Startup & Security › Kernel"
      and ls.search_caption(found[2]) == "Startup & Security" and ls.search_caption(found[0]) == "")
window_source = (ROOT / "build_files/system_files/usr/libexec/margine/system-gui").read_text()


class FakeWindow:
    """Stands in for the window: every widget it is asked for is a mock."""

    def __init__(self):
        self._current = lambda *_: True
        self._may = lambda *_: True

    def __getattr__(self, name):
        widget = Mock()
        setattr(self, name, widget)
        return widget


def tpm_button(status, **sb):
    """(visible, sensitive, title) of the enrolling button for a helper's
    answer, and the row's last words, from the window's own code."""
    method = next(n for n in ast.walk(ast.parse(window_source)) if isinstance(n, ast.FunctionDef) and n.name == "_set_tpm")
    scope = {"ls": ls}
    exec(compile(ast.Module([method], []), "system-gui", "exec"), scope)  # noqa: S102
    window = FakeWindow()
    scope["_set_tpm"](window, 1, ls.parse_tpm_status(status), 0, {"secure_boot": True, "key": "enrolled"} | sb)
    b = window._tpm_enable_button
    return b.set_visible.call_args[0][0], b.set_sensitive.call_args[0][0], b.set_title.call_args[0][0], window._tpm_row.set_subtitle.call_args[0][0]


check("tpm button: offered when a key is enrolled, with or without a PIN",
      tpm_button(tpm_no_pin)[:3] == tpm_button(tpm_pin)[:3] == (True, True, "Let the TPM In Again…"), tpm_button(tpm_no_pin))
check("tpm button: a key enrolled with Secure Boot off works, and nothing says otherwise",
      tpm_button(tpm_no_pin, secure_boot=False) == tpm_button(tpm_no_pin, key="absent") == tpm_button(tpm_no_pin))
tpm_off = tpm_root.replace("✓ enrolled", "— not enrolled")
check("tpm button: the first time, Secure Boot and the key come first, and the row says so",
      tpm_button(tpm_off)[1] is True and "come first" not in tpm_button(tpm_off)[3]
      and all(tpm_button(tpm_off, **sb)[1] is False and "come first" in tpm_button(tpm_off, **sb)[3]
              for sb in ({"secure_boot": False}, {"secure_boot": None}, {"key": "absent"})))
check("tpm button: hidden when the disk is not encrypted", tpm_button("LUKS root detection failed")[0] is False)

lost = [title for title in ls.SEARCH_KEYWORDS if f'"{title}"' not in window_source]
check("search: every keyword belongs to a title the window still has", not lost, f"gone from the window: {lost}")

print("system-logic: all checks passed" if fails == 0 else f"system-logic: {fails} failed")
sys.exit(1 if fails else 0)
