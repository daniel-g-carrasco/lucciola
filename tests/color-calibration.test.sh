#!/usr/bin/env bash
# lucciola/system_files/usr/libexec/lucciola/color-calibration, no display
# needed:
# - which profile a screen gets (profile_for): by the model the compositor
#   sends, and, where it sends none (wlroots compositors send "Unknown" and
#   put make, model and serial in the description), by the description,
#   without letting a maker's name alone pick another screen's profile;
# - the curves Umbriel applies itself (vcgt_staged in `umbriel color`) are not
#   loaded a second time, also when that changes while it runs (a color
#   profile set or taken away, screens plugged and unplugged); there the
#   gamma ramp is left free for the night light, and only the toggle takes it,
#   to undo Umbriel's curves with their inverse, and lets go of it again. A
#   fake Umbriel answers on its IPC socket, a fake Wayland client records the
#   ramps sent.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
XDG_DATA_HOME="$T/data" XDG_CONFIG_HOME="$T/config" TEST_DIR="$T" \
python3 -I - "$ROOT/lucciola/system_files/usr/libexec/lucciola/color-calibration" <<'PY'
import array
import contextlib
import importlib.util
import io
import json
import os
import socket
import struct
import sys
import threading
from importlib.machinery import SourceFileLoader

loader = SourceFileLoader("color_calibration", sys.argv[1])
cc = importlib.util.module_from_spec(importlib.util.spec_from_loader("color_calibration", loader))
loader.exec_module(cc)


def profile(text, created, path):
    return {"match": cc.squash(text), "created": created, "path": path}


PROFILES = [
    profile("BOE NE135A1M-NY1 2026-11-16 D65 i1d3", 3, "panel-new"),
    profile("BOE NE135A1M-NY1 (high) 2026-06-08", 1, "panel-old"),
    profile("Dell DELL P2415Q (high) 2026-06-08", 2, "dell-p2415q"),
    profile("Dell U2720Q factory", 9, "dell-u2720q"),
]


def screen(model, description, name="X-1", make="Unknown"):
    return {"name": name, "make": make, "model": model, "description": description}


def chosen(output, overrides=()):
    found, _reason = cc.profile_for(output, PROFILES, list(overrides))
    return found and found["path"]


fails = 0


def check(name, got, want):
    global fails
    ok = got == want
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else f": got {got!r}, want {want!r}"))
    fails += 0 if ok else 1


check("the model, where the compositor sends it: the newest profile for it",
      chosen(screen("NE135A1M-NY1", "BOE NE135A1M-NY1", make="BOE")), "panel-new")
check("no model, the description names the panel",
      chosen(screen("Unknown", "BOE NE135A1M-NY1 (eDP-1)")), "panel-new")
check("no model, the description has make, model and serial",
      chosen(screen("Unknown", "Dell Inc. DELL P2415Q D8VXF6731C6B (DP-3)")), "dell-p2415q")
check("another screen of the same maker gets no profile",
      chosen(screen("Unknown", "Dell Inc. DELL S2722QC ABC123 (DP-3)")), None)
check("a description without a model name gets no profile",
      chosen(screen("Unknown", "Red Hat, Inc. QEMU Monitor (Virtual-1)")), None)
check("nothing to go by gets no profile", chosen(screen("", "")), None)
check("the reason names the screen when nothing matches",
      "DELL S2722QC" in cc.profile_for(screen("Unknown", "Dell Inc. DELL S2722QC ABC123 (DP-3)"), PROFILES, [])[1], True)
check("an override of none still wins, matched on the description",
      cc.profile_for(screen("Unknown", "BOE NE135A1M-NY1 (eDP-1)", name="eDP-1"), PROFILES, [("ne135a1m", "none")])[0], None)

# ---- the curves Umbriel applies itself, followed while it runs

TMP = os.environ["TEST_DIR"]
NOTES = []
cc.notify = lambda *args: NOTES.append(args)  # no desktop notifications from a test
cc.log = lambda *_: None     # its messages are still built, and checked below


def write_icc(path, desc, curves):
    """A minimal ICC profile: a desc tag and a 16-bit vcgt table."""
    text = desc.encode("latin-1") + b"\0"
    tags = [(b"desc", b"desc\0\0\0\0" + struct.pack(">I", len(text)) + text + b"\0" * 79),
            (b"vcgt", b"vcgt\0\0\0\0" + struct.pack(">IHHH", 0, 3, len(curves[0]), 2)
             + struct.pack(f">{3 * len(curves[0])}H", *(round(v * 65535) for c in curves for v in c)))]
    header = bytearray(128)
    header[24:36] = struct.pack(">6H", 2026, 12, 12, 0, 0, 0)
    table, body, offset = struct.pack(">I", len(tags)), b"", 128 + 4 + 12 * len(tags)
    for sig, data in tags:
        data += b"\0" * (-len(data) % 4)
        table += struct.pack(">4sII", sig, offset + len(body), len(data))
        body += data
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(bytes(header) + table + body)


N = 256
OWN = [[i / (N - 1) * k for i in range(N)] for k in (1.0, 0.97, 0.95)]
UMB = [[(i / (N - 1)) ** g * k for i in range(N)] for g, k in ((1.0, 1.0), (1.05, 0.96), (1.1, 0.94))]
write_icc(os.path.join(cc.ICC_DIR, "BOE NE135A1M-NY1 own.icc"), "BOE NE135A1M-NY1 own", OWN)
UMB_PATH = os.path.join(TMP, "umbriel", "BOE NE135A1M-NY1 curva unica.icc")
write_icc(UMB_PATH, "BOE NE135A1M-NY1 curva unica", UMB)

# The fake Umbriel: answers {"cmd":"color"} from UMBRIEL, or hangs up while DOWN.
UMBRIEL = {"outputs": []}
DOWN = []
REQUESTS = []
os.environ["UMBRIEL_SOCKET"] = SOCK = os.path.join(TMP, "umbriel.sock")
server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
server.bind(SOCK)
server.listen()


def serve():
    while True:
        conn, _ = server.accept()
        with conn:
            data = b""
            while b"\n" not in data:
                chunk = conn.recv(4096)
                if not chunk:
                    break
                data += chunk
            REQUESTS.append(data)
            if not DOWN:
                conn.sendall(json.dumps({"ok": {"outputs": UMBRIEL["outputs"], "surfaces": []}}).encode() + b"\n")


threading.Thread(target=serve, daemon=True).start()


def umbriel(*staged, field=True, path=UMB_PATH):
    """What `umbriel color` reports: eDP-1 and DP-3, the named ones staged."""
    UMBRIEL["outputs"] = [
        dict({"name": name, "sdr_gamut_staged": name in staged,
              "color_profile_resolved": path if name in staged else "none"},
             **({"vcgt_staged": name in staged} if field else {}))
        for name in ("eDP-1", "DP-3")]


class FakeClient(cc.Client):
    """The Wayland side: records requests and the ramps sent through memfds."""

    def __init__(self):
        self.buf, self.last_id, self.handlers = b"", 1, {1: self.on_display}
        self.sent, self.ramps = [], {}

    def send(self, obj, opcode, payload=b"", fd=None):
        self.sent.append((obj, opcode, payload))
        if fd is not None:
            self.ramps[obj] = array.array("H", os.pread(fd, 1 << 20, 0))

    def roundtrip(self):
        pass


cc.Client = FakeClient
s = cc.pack_string


def plug(cal, name, connector, description):
    cal.on_registry(0, struct.pack("=I", name) + s("wl_output") + struct.pack("=I", 4))
    out = cal.outputs[name]
    handler = cal.client.handlers[out["id"]]
    handler(0, struct.pack("=5i", 0, 0, 300, 200, 0) + s("Unknown") + s("Unknown") + struct.pack("=i", 0))
    handler(4, s(connector))
    handler(5, s(description))
    handler(2, b"")
    return out


def sized(cal, out):
    """The compositor's answer to a new gamma control: its size."""
    if out["gamma"] and not out["size"]:
        cal.client.handlers[out["gamma"]](0, struct.pack("=I", N))


def ramp(cal, out):
    sized(cal, out)
    return cal.client.ramps.get(out["gamma"]) if out["gamma"] else None


def start(*staged, **kw):
    umbriel(*staged, **kw)
    cal = cc.Calibrator(False)
    cal.on_registry(0, struct.pack("=I", 1) + s("zwlr_gamma_control_manager_v1") + struct.pack("=I", 1))
    edp = plug(cal, 2, "eDP-1", "BOE NE135A1M-NY1 (eDP-1)")
    dell = plug(cal, 3, "DP-3", "Dell Inc. DELL S2722QC ABC123 (DP-3)")
    cal.begin()
    return cal, edp, dell


FLAT_R = cc.ramps(cc.FLAT, N)
OWN_R = cc.ramps(OWN, N)

cal, edp, dell = start()
check("Umbriel applies no curves: the screen gets this helper's own", ramp(cal, edp), OWN_R)
check("a screen without a profile is left alone", dell["gamma"], None)
check("Umbriel is asked on its socket for its colour state",
      json.loads(REQUESTS[-1]).get("cmd"), "color")
gamma = edp["gamma"]
umbriel("eDP-1")
cal.refresh()
check("a colour profile set while running: Umbriel's curves are not loaded as well, the ramp is let go",
      (edp["gamma"], (gamma, 1, b"") in cal.client.sent), (None, True))
cal.toggle()
off = ramp(cal, edp)
worst = 0.0
for c, curve in enumerate(UMB):
    for i in range(N):
        y = curve[i]  # what Umbriel's curve makes of input i
        x = y * (N - 1)
        j = min(int(x), N - 2)
        back = (off[c * N + j] + (off[c * N + j + 1] - off[c * N + j]) * (x - j)) / 65535
        worst = max(worst, abs(back - i / (N - 1)))
check("switched off: the ramp taken, the inverse of Umbriel's curves (worst error under 0.003)",
      worst < 0.003, True)
held = edp["gamma"]
cal.toggle()
check("switched on again: the ramp let go, Umbriel's curves alone and the night light free",
      (edp["gamma"], (held, 1, b"") in cal.client.sent), (None, True))
DOWN.append(1)
cal.refresh()
DOWN.clear()
check("Umbriel not answering: nothing changes", (edp["gamma"], cal.umbriel), (None, {"eDP-1": UMB_PATH}))
umbriel()
cal.refresh()
check("the colour profile taken away: this helper's own curves again", ramp(cal, edp), OWN_R)
gamma = edp["gamma"]
cal.on_registry(1, struct.pack("=I", 2))
check("unplugged: its gamma control destroyed", (gamma, 1, b"") in cal.client.sent, True)
umbriel("eDP-1", "DP-3")
cal.refresh()
check("a screen Umbriel calibrates, with no profile here: left alone", dell["gamma"], None)
cal.toggle()
check("switched off: its curves undone too, from the profile Umbriel names", ramp(cal, dell), off)
edp = plug(cal, 4, "eDP-1", "BOE NE135A1M-NY1 (eDP-1)")
check("plugged in again while switched off: Umbriel's curves undone at once", ramp(cal, edp), off)
NOTES.clear()
cal.client.handlers[edp["gamma"]](1, b"")  # failed: the night light had the ramp first
check("the night light holding the screen: the comparison gives way and says so",
      (edp["gamma"], len(NOTES), "night light" in NOTES[-1][1] if NOTES else None), (None, 1, True))
cal.toggle()
check("switched on again after that: the ramp stays free", (edp["gamma"], dell["gamma"]), (None, None))
cal, edp, _ = start("eDP-1", path=os.path.join(TMP, "umbriel", "gone.icc"))
NOTES.clear()
cal.toggle()
check("Umbriel's profile unreadable here: switched off, the ramp stays free and nothing is undone",
      (edp["gamma"], NOTES), (None, [("Colour calibration", "No screen is calibrated right now.")]))

listing = io.StringIO()
with contextlib.redirect_stdout(listing):
    umbriel("eDP-1")
    cal = cc.Calibrator(True)
    plug(cal, 2, "eDP-1", "BOE NE135A1M-NY1 (eDP-1)")
    cal.begin()
check("--list names the profile and says Umbriel applies its curves",
      listing.getvalue().strip(), f"eDP-1 (Unknown Unknown): {UMB_PATH}  [curves applied by Umbriel, not loaded here as well]")

cal, edp, _ = start("eDP-1", field=False)
check("an Umbriel that does not report vcgt_staged (before 1.0.0) applies none", ramp(cal, edp), OWN_R)
os.makedirs(os.path.dirname(cc.OVERRIDES), exist_ok=True)
with open(cc.OVERRIDES, "w") as f:
    f.write("NE135A1M-NY1 = none\n")
cal, edp, _ = start("eDP-1")
check("none in color-profiles leaves alone a screen Umbriel calibrates", edp["gamma"], None)
os.remove(cc.OVERRIDES)

sys.exit(1 if fails else 0)
PY
