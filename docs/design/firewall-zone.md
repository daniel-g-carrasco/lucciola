# A stricter default firewall zone

Design for decision D2 and item E8 of [`SECURITY-CLAIMS.md`](../SECURITY-CLAIMS.md).
Proposed 2026-11-11, **decided by the maintainer on 2026-12-07** and
implemented the same day. Option C, the words "trusted" and "public", mDNS
closed on public networks, and installed machines asked network by network:
the four questions of the proposal, answered as recommended. The rest of
this note says what that means in the code, and the choices the
implementation had to make on top (the cable, open Wi-Fi, containers, the
file that carries the default).

## What happened until 2026-12

Lucciola used Fedora's default, the `FedoraWorkstation` zone, on every
network the machine joined:

- every TCP and UDP port from 1025 to 65535 accepted connections;
- below 1025, only what is named: DHCPv6, the Samba client, and SSH (which
  Remote Login takes away and gives back only to its own tunnels and devices).

A fresh install listens on very little: mDNS (5353), the one line of
`.github/smoke/listeners-allow.txt` (LLMNR has been off since 2026-12-06,
decision D3). So the open range did not expose what the image runs. It
exposed **what the owner runs later**, on whatever network they are on
that day: a development server, a container published with `-p`, a
database, a notebook, a debug port, a model server set to listen
everywhere. None of these was meant to be public, and nothing told the
owner that it was. That is a laptop's risk: a desktop that never leaves
home is behind its router either way.

## What the open range is for

Fedora opens it so that a desktop works without firewall questions. On
Lucciola these are the things that need to be reached from the network:

| What | Why it needs an open port |
|---|---|
| Lanterna, screen mirroring to the TV | the TV connects back to an HTTP server on the laptop |
| Phone (KDE Connect) | the phone opens the connection |
| Sunshine | the client opens the connection |
| Steam: Remote Play, game transfer between PCs, LAN games | incoming by design |
| LocalSend, Syncthing, a file sent with `nc` | incoming by design |
| A site under development opened from the phone | incoming by design |
| Finding devices: printers, TVs, network shares | the answer to a multicast question arrives from another address, so the firewall does not see it as a reply |

Nothing in this list makes sense on a network the owner does not control.

## The options that were on the table

| | What it is | Safe on a public network | What breaks |
|---|---|---|---|
| **A** | Keep `FedoraWorkstation` | no | nothing |
| **B** | A strict zone everywhere | yes | everything in the table above, at home too, until each thing is opened by hand |
| **C** | Trust per network: strict unless the owner says "I trust this network" | yes | the table above on a network not yet marked as trusted; nothing at home once it is |
| **D** | Close TCP, keep UDP open | mostly | Lanterna, Steam, LocalSend, a site opened from the phone, at home too |

B is the safest and the one people turn off: the first evening the TV does
not show up, the firewall goes. D looks like a compromise and breaks the
same things at home that B does, because what people use is TCP. **C was
chosen**: it is what Windows and macOS do, for the same reason. The
question is not "which ports" but "which network".

## What Lucciola does now

**Two zones** (`lucciola/system_files/usr/lib/firewalld/zones/`).

- `lucciola-public`, the default. Accepts DHCPv6 and nothing else (ICMP
  stays, as in every firewalld zone: IPv6 does not work without it).
  Outgoing connections and their replies work as always: browsing, mail,
  VPN, video calls, updates. No mDNS in either direction (below).
- `lucciola-trusted`. `FedoraWorkstation` without SSH: DHCPv6, the Samba
  client, ports 1025-65535. Narrowing it is a second decision, to take
  with data; nothing here depends on it.

**One rule.** A network is public until the owner says otherwise. The
choice is stored where NetworkManager already keeps it, in the network's
own profile (`connection.zone`), so it follows the network, not the day.
NetworkManager applies a change to a network in use at once (nmcli's own
description of the property: "When updating this property on a currently
activated connection, the change takes effect immediately").

**One helper**, `/usr/libexec/lucciola/network`, holds the zone names and
every rule below; the notification, Lucciola System, `ujust
lucciola-network`, Remote Login and the features all go through it.

**Where the owner says it.**

1. The first time a network that can be trusted is joined, and at the
   first login after the update for the one in use, a notification:
   *"HomeNet is a public network"*, *"Nothing on this network can reach
   this PC. If it is your home or office, trust it: the TV, the phone and
   other computers on it can then reach this PC."*, with the action
   *"I trust this network"* (and a click opens Lucciola System). One
   question per network and user: the answer, or no answer, is remembered
   in `~/.local/state/lucciola/network-asked`
   (`lucciola-network-notify.service`, a user service of the graphical
   session; `margine-notify` learned action buttons for it).
2. Lucciola System, Startup & Security, group **Network**: a switch per
   network in use, *"Trust HomeNet (Wi-Fi)"*, whose subtitle says the
   effect (*"Trusted: devices on this network can reach this PC"*,
   *"Public: nothing on this network can reach this PC"*). Under it, the
   answer a silent firewall never gives, **why does it not work**: what
   listens on this PC (with the program's name when it is the user's), and
   which network in use can reach it.
3. `ujust lucciola-network status|trust|public [UUID]`.

**No password.** Marking a network trusted is a change to a
NetworkManager profile, which Fedora's polkit rules let a local
administrator (the `wheel` group, the owner of a Lucciola laptop) make
without a password; another user is asked for one by NetworkManager. This
is consistent with what the design does not protect from (below): a
program already running as the owner could trust the network, but it
could also simply connect out.

**What the features do.** Phone (the `kdeconnect` service) and Sunshine
(its nine ports) open in the trusted zone only, through `network allow`;
their pages say that they work on trusted networks. Closing them never
splits the trusted range: firewalld cuts `1025-65535` in two when asked to
remove a port inside it (seen in the lab, firewalld 2.5.2), so `network
deny` removes a port only where it is an entry of its own. Lanterna and
Steam need nothing: the trusted zone opens 1025-65535.

**Remote Login.** Its tunnels keep their own zone (`lucciola-tunnel`). Its
chosen devices are allowed in both new zones, and in the default zone too
when the owner chose another one, so SSH from the home server or the
office PC keeps working whatever the network is marked.

**VPNs.** A tunnel of one's own stays in `lucciola-tunnel` while Remote
Login is on, and is public otherwise. A commercial VPN is public, which is
the default. Neither is offered to be trusted: they are not local networks.

### mDNS on public networks: a firewalld policy

Closing port 5353 in the public zone stops the questions coming in, but
avahi still announces the host name and asks for printers by multicast. Two
ways to stop that:

- **a firewalld policy from `HOST` to `lucciola-public`** that drops UDP
  5353 to 224.0.0.251 and ff02::fb (`lucciola-public-no-mdns`);
- avahi's `deny-interfaces`, rewritten and avahi restarted by a
  NetworkManager hook at every change of network.

**The policy was chosen.** It follows the zone by itself: trusting a
network turns mDNS back on there at once, with no restart and no hook that
can miss an event; it covers every sender (avahi, a Flatpak app, resolved
if mDNS is ever turned on there), not only avahi; and it is one more file
of the same kind as the zones. Tried in a container of the image with the
real firewalld and avahi: on a public network a peer heard 0 mDNS packets
from the PC in 12 seconds, on a trusted one 6, and avahi logged no error
either way (a send the firewall drops fails with "Operation not
permitted", which avahi did not report in that time). The policy applies
to an interface that sits in the default zone without being named too.

Not covered by this decision: NetworkManager still sends the host name to
the network's DHCP server (`ipv4.dhcp-send-hostname`). That is a question
for another day.

### The cable: never trusted, in this version

NetworkManager's automatic profile for a wired port ("Wired connection 1")
belongs to the port, not to the network behind it: trust given to the
cable at home would hold in a hotel. Binding the trust to the gateway's
MAC address would work, but needs a NetworkManager dispatcher script, a
place to keep the binding that a user without root can write, and its own
failure modes. **The simplest rule that is safe: a cable cannot be marked
trusted** (the helper refuses, the switch is off and says why: *"A cable
cannot be trusted: this PC cannot tell the cable at home from the one in a
hotel"*). A cable can be made public explicitly, which changes nothing but
records the decision. What does not work on a cable (the phone, Lanterna
on a docked laptop whose TV answers on the cable) is the known cost; the
gateway binding is the way forward if it matters.

### Wi-Fi without a password: never trusted

An open Wi-Fi, a WEP one, and an OWE one (encrypted, but anyone may join)
are refused for the same reason: anyone nearby can join them or pose as
them with the same name, so "this network" means nothing. Only a Wi-Fi
whose key management needs a password or a certificate (`wpa-psk`, `sae`,
`wpa-eap`, `wpa-eap-suite-b-192`) can be trusted. A saved one can be
trusted ahead of time, before it is in use (`network trust UUID`).

### Containers: `StrictForwardPorts` stays `no`

Ports published by Docker and by rootful Podman are forwarded by DNAT, and
with `StrictForwardPorts=no` firewalld lets that through on any zone: a
container published with `-p 8080:80` by a rootful engine is reachable on
a public network. Setting it to `yes` is global, not per zone, and would
stop those ports on trusted networks too, Docker's included. **Kept as
`no`, as a known limitation**: rootless Podman, Lucciola's default, binds
the host's own sockets and is covered by the zones; for Docker and rootful
Podman, publish to `127.0.0.1` (`-p 127.0.0.1:8080:80`) unless the
container is meant to be reached. Docker's userland proxy, on by default,
listens on the host, so `network status` lists those ports (without the
program's name, which belongs to root).

### The file that carries the default

`/etc/firewalld/firewalld.conf` is a link to Fedora's
`firewalld-workstation.conf`. The build (`lucciola/build.sh`, "Network
trust") changes the `DefaultZone=` line of **that** file, in place, and
checks that the link still points to it and that firewalld reads the new
default (`firewall-offline-cmd`). The rest of Fedora's file keeps following
Fedora. On an installed machine `/etc` is merged by ostree in three ways:
an install that never changed its firewall gets the new default at the
update; one that changed it (`firewall-cmd --set-default-zone` writes a
file of its own in place of the link) keeps its choice, and then nothing
below moves.

## What someone who updates sees

1. At the restart, `lucciola-public` is the default zone. Every saved
   network starts as public; none is marked trusted on the owner's behalf,
   since the list holds hotels as well as homes.
2. At boot, `lucciola-network-migrate.service` moves what the machine had
   opened in `FedoraWorkstation`: services and ports (Phone's, Sunshine's,
   the owner's own) to the trusted zone; rules from one address (Remote
   Login's devices, a port opened to the home server) to both zones; any
   other rule to the trusted zone. Only when the default is
   `lucciola-public`, and nothing is left to move after the first time.
   SSH from a Remote Login device keeps working without a click.
3. At the first login, the notification asks about the Wi-Fi in use. Until
   it is trusted, the TV, the phone and other computers cannot reach the
   PC there; the notification, the Network group in Lucciola System and
   `ujust lucciola-network status` say so.

## What this does not protect from

- A network that pretends to be the trusted one (same name, same
  password). The same is true of every per-network firewall.
- Anything outgoing. This is about being reached, not about reaching.
- Programs on the same machine (one of them may also trust the network:
  no password, above).
- Ports published by Docker or rootful Podman (above).

## Side effects worth knowing

- **Claim C9** ("the firewall blocks unsolicited inbound traffic") goes
  from *limitation* to *verified*: the smoke boot fails unless the default
  zone is `lucciola-public`, lets in DHCPv6 alone, the mDNS policy is
  active, and no listener of the VM is reachable through it.
- A Flatpak app cannot know why nothing reaches it. Lanterna on a public
  network will look for the TV and find nothing. The notification and the
  page in Lucciola System are the only places that explain it, so their
  words matter more than the zone files.

## How it was tried

- `tests/network.test.sh` (the helper on fakes of firewall-cmd, nmcli and
  ss), `tests/remote-login.test.sh`, `tests/security-probe.test.sh`,
  `tests/system-logic.test.py`, and one mutant per guard in
  `tests/mutants/`.
- In a rootless container of `ghcr.io/daniel-g-carrasco/lucciola:stable`
  with firewalld 2.5.2 and a veth pair to a second network namespace
  (2026-12-07): the build step on the image's own files; a November
  firewall migrated twice; Remote Login's device let in by SSH on a public
  and a trusted network, a stranger refused on both; a TCP listener
  refused on the public zone and reached on the trusted one; Phone's and
  Sunshine's openings; avahi as above. The Network group of Lucciola
  System built in a window under GTK's broadway backend, in the same
  image: its rows, subtitles and switches, and a click that runs `network
  trust` once (it first ran `trust` and `public` in a loop: fixed, with a
  test and a mutant). `network watch` on a private session bus: one
  question, the button's signal leading to `network trust`.
- Not tried: NetworkManager itself moving an interface between zones
  (simulated with `firewall-cmd --change-interface`, which is what it
  asks firewalld to do), the notification's button in Noctalia, the
  window on a real screen, a real update of an installed laptop.

## The work

Done in one change (the proposal split it in three): the zones, the
default, the helper, Phone, Sunshine and Remote Login adapted, the
migration, the notification, the row in Lucciola System, the smoke check.
The cost of the default changing without a word was too high to ship the
zone before the notification. Left: the guide's page on networks.
