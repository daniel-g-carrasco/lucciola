#!/usr/bin/env bash
# /usr/libexec/lucciola/network on fakes that keep state: firewall-cmd
# (zones with services, ports and rich rules, permanent and running, the
# default zone, --info-zone and --info-service), nmcli (saved profiles, the
# ones in use, connection.zone) and ss. Covered (decision D2, item E8):
# a network nobody decided about is public; trusting a Wi-Fi with a password
# writes lucciola-trusted in its profile and lets in what listens above 1024;
# a cable and a Wi-Fi without a password cannot be trusted; public writes
# lucciola-public; the session asks once per network; Phone's and
# Sunshine's openings go to the trusted zone alone, and close everywhere;
# the boot migration moves what was opened in FedoraWorkstation, once, and
# only when lucciola-public is the default; the build makes the public zone
# the default, and that zone lets nothing in but DHCPv6. Needs python3.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NET="$ROOT/lucciola/system_files/usr/libexec/lucciola/network"
ZONES="$ROOT/lucciola/system_files/usr/lib/firewalld/zones"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() { local n="$1"; shift; if "$@"; then echo "ok   $n"; else echo "FAIL $n"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 12; fails=$((fails+1)); fi; }
mkdir -p "$T/bin" "$T/state" "$T/home"
export FAKE="$T/state"

cat > "$T/bin/firewall-cmd" <<'PY'
#!/usr/bin/python3
import json, os, re, sys
path = os.path.join(os.environ["FAKE"], "fw.json")
st = json.load(open(path))
SERVICES = {"dhcpv6-client": "546/udp", "samba-client": "138/udp", "ssh": "22/tcp",
            "kdeconnect": "1714-1764/tcp 1714-1764/udp"}
args = sys.argv[1:]
layer = "permanent" if "--permanent" in args else "runtime"
args = [a for a in args if a != "--permanent"]
zone = st["default"]
for a in args:
    if a.startswith("--zone="):
        zone = a.split("=", 1)[1]
z = st[layer].setdefault(zone, {"services": [], "ports": [], "rules": []})
out, rc = "", 0
def inport(port, proto):
    for p in z["ports"]:
        m = re.match(r"(\d+)(?:-(\d+))?/(\w+)$", p)
        if m and m.group(3) == proto and int(m.group(1)) <= port <= int(m.group(2) or m.group(1)):
            return True
    return False
for a in args:
    key, _, val = a.partition("=")
    kind = {"service": "services", "port": "ports", "rich-rule": "rules"}.get(key.split("-", 3)[-1] if key.startswith("--") else "", None)
    if key == "--add-port" and inport(int(val.split("/")[0].split("-")[0]), val.split("/")[1]):
        print(f"Warning: ALREADY_ENABLED: {val}", file=sys.stderr)
    elif key in ("--add-service", "--add-port", "--add-rich-rule"):
        lst = z[{"--add-service": "services", "--add-port": "ports", "--add-rich-rule": "rules"}[key]]
        lst += [val] if val not in lst else []
    elif key == "--remove-port" and val not in z["ports"] and "-" not in val:
        # firewalld 2.5.2 splits a range that holds the port (lab, 2026-12-07)
        port, proto = int(val.split("/")[0]), val.split("/")[1]
        kept = []
        for p in z["ports"]:
            m = re.match(r"(\d+)(?:-(\d+))?/(\w+)$", p)
            lo, hi = int(m.group(1)), int(m.group(2) or m.group(1))
            if m.group(3) == proto and lo <= port <= hi:
                kept += [f"{lo}-{port - 1}/{proto}" if port - 1 > lo else f"{lo}/{proto}"] if port > lo else []
                kept += [f"{port + 1}-{hi}/{proto}" if hi > port + 1 else f"{hi}/{proto}"] if port < hi else []
            else:
                kept.append(p)
        z["ports"] = kept
    elif key in ("--remove-service", "--remove-port", "--remove-rich-rule"):
        k = {"--remove-service": "services", "--remove-port": "ports", "--remove-rich-rule": "rules"}[key]
        z[k] = [x for x in z[k] if x != val]
    elif key == "--query-service":
        out = "yes" if val in z["services"] else "no"
    elif key == "--query-port":
        port, proto = val.split("/")
        out = "yes" if inport(int(port), proto) else "no"
    elif key == "--list-services":
        out = " ".join(z["services"])
    elif key == "--list-ports":
        out = " ".join(z["ports"])
    elif key == "--list-rich-rules":
        out = "\n".join(z["rules"])
    elif key == "--get-default-zone":
        out = st["default"]
    elif key == "--info-zone":
        q = st["runtime"].get(val, {"services": [], "ports": [], "rules": []})
        out = f"{val}\n  target: default\n  services: {' '.join(q['services'])}\n  ports: {' '.join(q['ports'])}\n  forward-ports: \n  source-ports: \n  rich rules: \n" + "".join(f"\t{r}\n" for r in q["rules"])
    elif key == "--info-service":
        out = f"{val}\n  ports: {SERVICES.get(val, '')}\n  source-ports: \n"
if out == "no":
    rc = 1
json.dump(st, open(path, "w"))
open(os.path.join(os.environ["FAKE"], "fw.log"), "a").write(" ".join(sys.argv[1:]) + "\n")
if out:
    print(out)
sys.exit(rc)
PY

cat > "$T/bin/nmcli" <<'PY'
#!/usr/bin/python3
import json, os, sys
path = os.path.join(os.environ["FAKE"], "nm.json")
st = json.load(open(path))
a = sys.argv[1:]
open(os.path.join(os.environ["FAKE"], "nm.log"), "a").write(" ".join(a) + "\n")
if a == ["-t", "-f", "UUID,TYPE,NAME,DEVICE", "connection", "show", "--active"]:
    for c in st:
        if c["device"]:
            print(":".join([c["uuid"], c["type"], c["name"].replace(":", "\\:"), c["device"]]))
elif a[:1] == ["-g"] and a[2:4] == ["connection", "show"]:
    c = next((c for c in st if c["uuid"] == a[4]), None)
    if c is None:
        sys.exit(10)
    print({"connection.zone": c["zone"], "802-11-wireless-security.key-mgmt": c.get("key", ""),
           "connection.type": c["type"], "connection.id": c["name"]}[a[1]])
elif a[:2] == ["connection", "modify"] and a[3] == "connection.zone":
    if os.environ.get("NM_REFUSE"):
        print("Error: not authorized", file=sys.stderr); sys.exit(1)
    c = next(c for c in st if c["uuid"] == a[2]); c["zone"] = a[4]
    json.dump(st, open(path, "w"))
PY

cat > "$T/bin/ss" <<'SH'
#!/bin/sh
cat <<'EOF'
udp UNCONN 0 0 0.0.0.0:5353 0.0.0.0:*
udp UNCONN 0 0 0.0.0.0:41546 0.0.0.0:*
udp UNCONN 0 0 127.0.0.54:53 0.0.0.0:*
udp UNCONN 0 0 [fe80::1%wlp1s0]:546 [::]:*
tcp LISTEN 0 4096 127.0.0.1:631 0.0.0.0:*
tcp LISTEN 0 128 0.0.0.0:22 0.0.0.0:*
tcp LISTEN 0 511 0.0.0.0:8080 0.0.0.0:* users:(("lanterna",pid=4242,fd=9))
tcp LISTEN 0 511 [::]:8080 [::]:* users:(("lanterna",pid=4242,fd=10))
EOF
SH
chmod +x "$T/bin/"*
echo "32768 60999" > "$T/port_range"

# Fedora's FedoraWorkstation as shipped, for the migration.
cat > "$T/FedoraWorkstation.xml" <<'X'
<?xml version="1.0" encoding="utf-8"?>
<zone>
  <short>Fedora Workstation</short>
  <service name="dhcpv6-client"/>
  <service name="ssh"/>
  <service name="samba-client"/>
  <port protocol="udp" port="1025-65535"/>
  <port protocol="tcp" port="1025-65535"/>
  <forward/>
</zone>
X

# The firewall after the update: Lucciola's zones as shipped, and what an
# install of November left in FedoraWorkstation (Phone's service, one
# Sunshine port, Remote Login's device, a rule of the owner's own).
python3 - "$FAKE/fw.json" "$ZONES" <<'PY'
import json, sys, xml.etree.ElementTree as ET
def zone(name):
    root = ET.parse(f"{sys.argv[2]}/{name}.xml").getroot()
    return {"services": [e.get("name") for e in root.findall("service")],
            "ports": [f"{e.get('port')}/{e.get('protocol')}" for e in root.findall("port")], "rules": []}
fw = {"services": ["dhcpv6-client", "samba-client", "kdeconnect"],
      "ports": ["1025-65535/udp", "1025-65535/tcp", "47984/tcp"],
      "rules": ['rule family="ipv4" source address="192.168.2.30" service name="ssh" accept',
                'rule family="ipv4" port port="873" protocol="tcp" accept']}
layer = {"lucciola-public": zone("lucciola-public"), "lucciola-trusted": zone("lucciola-trusted"), "FedoraWorkstation": fw}
json.dump({"default": "lucciola-public", "permanent": layer, "runtime": json.loads(json.dumps(layer))}, open(sys.argv[1], "w"))
PY

cat > "$FAKE/nm.json" <<'J'
[{"uuid": "u-home", "type": "802-11-wireless", "name": "HomeNet", "device": "wlp1s0", "zone": "", "key": "wpa-psk"},
 {"uuid": "u-cable", "type": "802-3-ethernet", "name": "Wired connection 1", "device": "enp0s1", "zone": ""},
 {"uuid": "u-bar", "type": "802-11-wireless", "name": "Bar: free", "device": "", "zone": "", "key": ""},
 {"uuid": "u-owe", "type": "802-11-wireless", "name": "Station", "device": "", "zone": "", "key": "owe"},
 {"uuid": "u-office", "type": "802-11-wireless", "name": "Office", "device": "", "zone": "", "key": "wpa-eap"},
 {"uuid": "u-wg", "type": "wireguard", "name": "wg-home", "device": "wg-home", "zone": "lucciola-tunnel"}]
J

export NETWORK_TEST=1 NETWORK_LEGACY_XML="$T/FedoraWorkstation.xml" NETWORK_PORT_RANGE="$T/port_range" XDG_STATE_HOME="$T/home/state"
run() { RC=0; PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" python3 -I "$NET" "$@" > "$T/out" 2>&1 || RC=$?; }
js() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); n={x["uuid"]: x for x in d["networks"]}; print(eval(sys.argv[2], {"d": d, "n": n}))' "$T/out" "$1"; }
fw() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2], {"d": d}))' "$FAKE/fw.json" "$1"; }
nm() { python3 -I -c 'import json,sys; d={c["uuid"]: c for c in json.load(open(sys.argv[1]))}; print(eval(sys.argv[2], {"d": d}))' "$FAKE/nm.json" "$1"; }
use() {  # use UUID...: these profiles are the ones in use
  python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); dev={"802-11-wireless": "wlp1s0", "802-3-ethernet": "enp0s1", "wireguard": "wg-home"}
for c in d: c["device"] = dev[c["type"]] if c["uuid"] in sys.argv[2:] else ""
json.dump(d, open(p, "w"))' "$FAKE/nm.json" "$@"; }

run zones
check "zones names Lucciola's two" [ "$(cat "$T/out")" = $'public lucciola-public\ntrusted lucciola-trusted' ]

run status --json
check "status (rc $RC)" [ "$RC" = 0 ]
check "the Wi-Fi and the cable in use, not the tunnel" [ "$(js 'sorted(n)')" = "['u-cable', 'u-home']" ]
check "a network nobody decided about is public" [ "$(js 'n["u-home"]["kind"], n["u-home"]["decided"], n["u-home"]["effective_zone"]')" = "('public', False, 'lucciola-public')" ]
check "...and nothing on it reaches this PC" [ "$(js 'n["u-home"]["reachable"]')" = "[]" ]
check "what listens: not loopback, not DHCP's or the ephemeral UDP sockets, each port once, with its program" \
  [ "$(js '[(x["proto"], x["port"], x["program"]) for x in d["listening"]]')" = "[('tcp', 22, ''), ('udp', 5353, ''), ('tcp', 8080, 'lanterna')]" ]
check "a Wi-Fi with a password may be trusted" [ "$(js 'n["u-home"]["can_trust"]')" = True ]
check "a cable may not, and says why" [ "$(js 'n["u-cable"]["can_trust"], n["u-cable"]["why_not"]')" = "(False, 'A cable cannot be trusted: this PC cannot tell the cable at home from the one in a hotel')" ]
run status
check "plain status says it in words" grep -q '^Wi-Fi HomeNet (wlp1s0): public: nothing on this network can reach this PC$' "$T/out"
check "...and lists what listens" grep -q '^Listening on this PC: 22/tcp, 5353/udp, 8080/tcp (lanterna)$' "$T/out"

run undecided
check "the session would ask about the Wi-Fi in use, not the cable" [ "$(cat "$T/out")" = $'u-home\tHomeNet' ]
mkdir -p "$T/home/state/lucciola"; echo u-home > "$T/home/state/lucciola/network-asked"
run undecided
check "...and only once" [ -z "$(cat "$T/out")" ]
rm "$T/home/state/lucciola/network-asked"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["default"]="home"; json.dump(d, open(p,"w"))' "$FAKE/fw.json"
run undecided
check "...and not at all when the owner's default zone is not the public one" [ -z "$(cat "$T/out")" ]
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["default"]="lucciola-public"; json.dump(d, open(p,"w"))' "$FAKE/fw.json"

NM_REFUSE=1 run trust
check "NetworkManager refusing is an error, said as such (rc $RC)" bash -c "[ '$RC' != 0 ] && grep -q 'NetworkManager refused: Error: not authorized' '$T/out'"
run trust
check "trust: the Wi-Fi in use (rc $RC)" [ "$RC" = 0 ]
check "...lucciola-trusted in its profile" [ "$(nm 'd["u-home"]["zone"]')" = lucciola-trusted ]
check "...said in its effect" grep -q '^HomeNet is trusted: devices on this network can reach this PC$' "$T/out"
run status --json
check "trusted: decided, and what listens above 1024 is reachable, SSH is not" \
  [ "$(js 'n["u-home"]["kind"], n["u-home"]["decided"], [x["port"] for x in n["u-home"]["reachable"]]')" = "('trusted', True, [5353, 8080])" ]
run undecided
check "a decided network is not asked about" [ -z "$(cat "$T/out")" ]

run trust u-cable
check "a cable is refused (rc $RC)" bash -c "[ '$RC' != 0 ] && grep -q 'cannot tell the cable at home from the one in a hotel' '$T/out'"
check "...and its profile untouched" [ "$(nm 'd["u-cable"]["zone"]')" = "" ]
run trust u-bar
check "a saved Wi-Fi without a password is refused (rc $RC)" bash -c "[ '$RC' != 0 ] && grep -q 'without a password cannot be trusted' '$T/out'"
run trust u-owe
check "...an OWE one too, anyone may join it (rc $RC)" [ "$RC" != 0 ]
check "...profiles untouched" [ "$(nm 'd["u-bar"]["zone"] + d["u-owe"]["zone"]')" = "" ]
run trust u-office
check "a saved enterprise Wi-Fi may be trusted ahead of time (rc $RC)" [ "$RC$(nm 'd["u-office"]["zone"]')" = 0lucciola-trusted ]
run trust u-wg
check "a tunnel is no local network (rc $RC)" bash -c "[ '$RC' != 0 ] && grep -q 'not a saved Wi-Fi or cable' '$T/out'"
use u-home u-office
run trust
check "two Wi-Fi in use: say which (rc $RC)" bash -c "[ '$RC' != 0 ] && grep -q 'say which network' '$T/out'"
use u-home u-cable

run public u-home
check "public: lucciola-public in the profile (rc $RC)" [ "$RC$(nm 'd["u-home"]["zone"]')" = 0lucciola-public ]
run public u-cable
check "...a cable can be made public explicitly" [ "$(nm 'd["u-cable"]["zone"]')" = lucciola-public ]
run status --json
check "explicitly public is decided, and nothing reaches" [ "$(js 'n["u-home"]["kind"], n["u-home"]["decided"], n["u-home"]["reachable"]')" = "('public', True, [])" ]

# A zone the owner set by hand is named, not judged.
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d[0]["zone"]="home"; json.dump(d, open(p,"w"))' "$FAKE/nm.json"
run status
check "a zone set by hand is named" grep -q '^Wi-Fi HomeNet (wlp1s0): in the firewall zone home, set by hand$' "$T/out"

# ── the features' openings ───────────────────────────────────────────────
run allow kdeconnect 47984/tcp 48010/udp
check "allow (rc $RC)" [ "$RC" = 0 ]
check "...in the trusted zone, both layers" [ "$(fw '["kdeconnect" in d[l]["lucciola-trusted"]["services"] for l in ("permanent", "runtime")]')" = "[True, True]" ]
check "...and nowhere in the public zone" [ "$(fw 'd["permanent"]["lucciola-public"]["services"] + d["runtime"]["lucciola-public"]["ports"]')" = "['dhcpv6-client']" ]
run allowed kdeconnect
check "allowed: yes for an open service (rc $RC)" [ "$RC" = 0 ]
run allowed 47984/tcp
check "...and for a port the trusted range holds (rc $RC)" [ "$RC" = 0 ]
run allowed sunshine
check "allowed: no for one that is not (rc $RC)" [ "$RC" = 1 ]
run allow "ssh; rm -rf /"
check "a malformed item is refused (rc $RC)" bash -c "[ '$RC' != 0 ] && grep -q 'neither a firewalld service nor PORT' '$T/out'"
run allow 70000-/tcp
check "...a malformed port too (rc $RC)" [ "$RC" != 0 ]
run deny kdeconnect 47984/tcp
check "deny closes it in the trusted zone (rc $RC)" [ "$RC$(fw '"kdeconnect" in d["runtime"]["lucciola-trusted"]["services"] or "47984/tcp" in d["permanent"]["lucciola-trusted"]["ports"]')" = 0False ]
check "...and in FedoraWorkstation, where older installs opened it" [ "$(fw '"kdeconnect" in d["permanent"]["FedoraWorkstation"]["services"]')" = False ]
run allow 48010/udp
check "a port inside the trusted range is open already: no entry of its own" [ "$(fw 'd["permanent"]["lucciola-trusted"]["ports"]')" = "['1025-65535/udp', '1025-65535/tcp']" ]
run deny 48010/udp
check "...and closing it does not split the range, in either zone" [ "$(fw '[d[l][z]["ports"][:2] for l in ("permanent", "runtime") for z in ("lucciola-trusted", "FedoraWorkstation")]')" = "$(printf '%s' "[['1025-65535/udp', '1025-65535/tcp'], ['1025-65535/udp', '1025-65535/tcp'], ['1025-65535/udp', '1025-65535/tcp'], ['1025-65535/udp', '1025-65535/tcp']]")" ]

# The features go through the helper, so they open on trusted networks alone.
F="$ROOT/build_files/system_files/usr/libexec/lucciola/feature"
check "Phone and Sunshine open and close their ports through the helper" bash -c "
  grep -q 'say \"\$NETWORK\" allow \"\$PHONE_FIREWALL_SERVICE\"' '$F' && grep -q 'say \"\$NETWORK\" deny \"\$PHONE_FIREWALL_SERVICE\"' '$F' &&
  grep -q 'say \"\$NETWORK\" allow \"\${SUNSHINE_PORTS\[@\]}\"' '$F' && grep -q 'say \"\$NETWORK\" deny \"\${SUNSHINE_PORTS\[@\]}\"' '$F' &&
  grep -q '\"\$NETWORK\" allowed \"\$PHONE_FIREWALL_SERVICE\"' '$F'"
check "...and no feature calls firewall-cmd to open anything itself" bash -c "! grep -nE 'firewall-cmd .*--(add|remove)-' '$F'"

# The question's buttons: Noctalia sends ActionInvoked only to the bus
# connection that sent the notification (2026-12-07: through margine-notify,
# whose gdbus had exited, "I trust this network" reached nobody). The
# notifier sends it on the connection it listens on.
check "the notifier asks on the same bus connection that hears the buttons" python3 -I -c '
import re, sys
s = open(sys.argv[1]).read()
ask = s[s.index("def ask("):s.index("def watch(")]
watch = s[s.index("def watch("):s.index("# ── firewall ports")]
sys.exit(not ("bus.call_sync(" in ask and "\"Notify\"" in ask and "NOTIFY" not in ask
              and re.search(r"ident = ask\(net, session\)", watch)
              and re.search(r"session\.signal_subscribe\(None, \"org\.freedesktop\.Notifications\", \"ActionInvoked\"", watch)))
' "$NET"

# ── the boot migration ───────────────────────────────────────────────────
# Back to November's FedoraWorkstation: deny closed Phone's service and the
# Sunshine port there too.
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p))
for l in ("permanent", "runtime"):
    d[l]["FedoraWorkstation"]["services"].append("kdeconnect")
    d[l]["FedoraWorkstation"]["ports"].append("47984/tcp")
json.dump(d, open(p, "w"))' "$FAKE/fw.json"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["default"]="FedoraWorkstation"; json.dump(d, open(p,"w"))' "$FAKE/fw.json"
cp "$FAKE/fw.json" "$T/fw.before"
run migrate
check "another default zone (the owner's choice): nothing moves (rc $RC)" bash -c "[ '$RC' = 0 ] && grep -q 'not lucciola-public: nothing to move' '$T/out' && cmp -s '$FAKE/fw.json' '$T/fw.before'"
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["default"]="lucciola-public"; json.dump(d, open(p,"w"))' "$FAKE/fw.json"
run migrate
check "migrate (rc $RC)" [ "$RC" = 0 ]
for l in permanent runtime; do
  check "Phone's service moved to the trusted zone, Sunshine's port is in its range ($l)" [ "$(fw "\"kdeconnect\" in d[\"$l\"][\"lucciola-trusted\"][\"services\"] and d[\"$l\"][\"lucciola-trusted\"][\"ports\"] == [\"1025-65535/udp\", \"1025-65535/tcp\"]")" = True ]
  check "...a rule from one address to both zones ($l)" [ "$(fw "[any(\"192.168.2.30\" in r for r in d[\"$l\"][z][\"rules\"]) for z in (\"lucciola-public\", \"lucciola-trusted\")]")" = "[True, True]" ]
  check "...a rule from anyone to the trusted zone alone ($l)" [ "$(fw "[any(\"873\" in r for r in d[\"$l\"][z][\"rules\"]) for z in (\"lucciola-public\", \"lucciola-trusted\")]")" = "[False, True]" ]
  check "...and out of FedoraWorkstation, Fedora's own entries kept ($l)" [ "$(fw "d[\"$l\"][\"FedoraWorkstation\"]")" = "{'services': ['dhcpv6-client', 'samba-client'], 'ports': ['1025-65535/udp', '1025-65535/tcp'], 'rules': []}" ]
done
check "...the public zone still lets nothing in from anyone" [ "$(fw 'd["permanent"]["lucciola-public"]["services"], d["permanent"]["lucciola-public"]["ports"]')" = "(['dhcpv6-client'], [])" ]
check "...SSH given to nobody by the move" [ "$(fw 'any("ssh" in z["services"] for l in ("permanent", "runtime") for z in d[l].values())')" = False ]
cp "$FAKE/fw.json" "$T/fw.after"
run migrate
check "a second migration moves nothing" bash -c "grep -q 'moved from FedoraWorkstation: nothing' '$T/out' && cmp -s '$FAKE/fw.json' '$T/fw.after'"
run migrate extra
check "migrate takes no argument (rc $RC)" [ "$RC" = 2 ]

# ── the default zone ─────────────────────────────────────────────────────
# The build makes the public zone the default: the zone the helper names
# public, and that zone, as shipped, lets in DHCPv6 alone.
line="$(grep -E '^public_zone=' "$ROOT/lucciola/build.sh")"
built="$(PATH="$T/bin:/usr/bin:/bin" bash -c "${line//\/usr\/libexec\/lucciola\/network/python3 -I $NET}; echo \"\$public_zone\"")"
check "the build's default zone is lucciola-public" [ "$built" = lucciola-public ]
check "...and the line that writes it uses that name" grep -qF 'sed -i "s/^DefaultZone=FedoraWorkstation\$/DefaultZone=$public_zone/" "$fw_conf"' "$ROOT/lucciola/build.sh"
check "...whose zone file lets in DHCPv6 and nothing else" python3 -I -c '
import sys, xml.etree.ElementTree as ET
z = ET.parse(sys.argv[1]).getroot()
sys.exit(0 if [e.get("name") for e in z.findall("service")] == ["dhcpv6-client"] and not z.findall("port")
         and not z.findall("rule") and not z.findall("source") and z.get("target") in (None, "default") else 1)' "$ZONES/$built.xml"
check "the trusted zone is Fedora's without SSH" python3 -I -c '
import sys, xml.etree.ElementTree as ET
def parts(p):
    z = ET.parse(p).getroot()
    return sorted(e.get("name") for e in z.findall("service")), sorted((e.get("port"), e.get("protocol")) for e in z.findall("port"))
t, f = parts(sys.argv[1]), parts(sys.argv[2])
sys.exit(0 if t == ([s for s in f[0] if s != "ssh"], f[1]) else 1)' "$ZONES/lucciola-trusted.xml" "$T/FedoraWorkstation.xml"
P="$ROOT/lucciola/system_files/usr/lib/firewalld/policies/lucciola-public-no-mdns.xml"
check "the mDNS policy drops mDNS from this PC to the public zone, both families" python3 -I -c '
import sys, xml.etree.ElementTree as ET
p = ET.parse(sys.argv[1]).getroot()
rules = {(r.get("family"), r.find("destination").get("address"), r.find("port").get("port"), r.find("port").get("protocol"), r.find("drop") is not None) for r in p.findall("rule")}
ok = ([e.get("name") for e in p.findall("ingress-zone")] == ["HOST"] and [e.get("name") for e in p.findall("egress-zone")] == ["lucciola-public"]
      and rules == {("ipv4", "224.0.0.251", "5353", "udp", True), ("ipv6", "ff02::fb", "5353", "udp", True)})
sys.exit(0 if ok else 1)' "$P"

run bogus; check "an unknown verb is refused (rc $RC)" [ "$RC" = 2 ]

echo; [ "$fails" = 0 ] && echo "network: all checks passed" || { echo "network: $fails failed"; exit 1; }
