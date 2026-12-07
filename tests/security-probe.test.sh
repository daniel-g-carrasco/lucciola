#!/usr/bin/env bash
# .github/smoke/security-probe.sh, the two verdicts that can be tried without
# a booted VM (the probe is sourced with PROBE_FUNCTIONS_ONLY=1, so none of
# its checks run here):
# - the in-image validator is gating (register item E1): exit 0 passes and
#   says how long it took, any other exit is a FAIL named by the validator's
#   first FAIL lines without their colours, a timeout says so, and a
#   validator that is missing or crashed without a FAIL line still fails;
# - a failed unit of ours fails the gate: margine-*, lucciola-*, mok-enroll*
#   and nothing else;
# - SELinux is gating (register items E2 and E3): the VM must run enforcing,
#   and a denial fails the gate unless the reviewed allow list matches it;
# - the firewall is gating (claim C9, item E8): the default zone is
#   lucciola-public and lets in DHCPv6 alone, the mDNS policy is active, and
#   no listener is reachable through the default zone.
# And that the probe itself calls the function with the validator's real
# exit code, under the timeout the message names.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROBE="$ROOT/.github/smoke/security-probe.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() { local n="$1"; shift; if "$@"; then echo "ok   $n"; else echo "FAIL $n"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 8; fails=$((fails+1)); fi; }
says() { grep -qE -- "$1" "$T/out"; }
quiet() { ! grep -qE -- "$1" "$T/out"; }

# probe SNIPPET: the snippet runs after the probe's functions are defined;
# the last line printed is the number of FAILs the probe would count.
probe() {
  RC=0
  PROBE_FUNCTIONS_ONLY=1 PROBE_STDOUT=1 LOG="$T/validate.log" TMPD="$T" bash -c '
    set -u
    . "$1"
    eval "$2"
    echo "FAILS=$FAILS"
  ' _ "$PROBE" "$1" > "$T/out" 2>&1 || RC=$?
}

printf '\033[32m✓\033[0m kernel is ours\n\033[32m✓\033[0m PASSED\n' > "$T/validate.log"
probe 'validator_res 0 "$LOG" 41'
check "sourcing the probe runs none of its checks (rc $RC)" [ "$RC" = 0 ]
check "...not even the first" quiet 'secure-boot|mok-key'
check "validator exit 0: PASS" says '^MARGINE-SEC: validator PASS lucciola-validate-margine-system'
check "...with the time it took and its limit" says 'PASS .*\(41 s of 180\)'
check "...and the gate is not touched" says '^FAILS=0$'

printf '  \033[32m✓\033[0m kernel is ours\n  \033[31m✗\033[0m FAIL: greetd is not the display manager\n  \033[33m!\033[0m WARN: no TPM\n  \033[31m✗\033[0m FAIL: MOK key missing\n' > "$T/validate.log"
probe 'validator_res 1 "$LOG" 12'
check "validator exit 1: FAIL, no longer a WARN" says '^MARGINE-SEC: validator FAIL '
check "...naming the validator's own FAIL lines" says 'FAIL: greetd is not the display manager .*FAIL: MOK key missing'
check "...without the colour codes" quiet $'\033'
check "...and without its WARN lines" quiet 'no TPM'
check "...and the gate counts it" says '^FAILS=1$'

probe 'validator_res 124 "$LOG" 180'
check "a validator that hit its limit: FAIL, saying so" says '^MARGINE-SEC: validator FAIL lucciola-validate-margine-system did not finish in 180 s$'
check "...counted" says '^FAILS=1$'

: > "$T/validate.log"
probe 'validator_res 127 "$LOG" 0'
check "a validator that is not there: FAIL by its exit code" says '^MARGINE-SEC: validator FAIL exit code 127 and no FAIL line in its log$'
check "...counted" says '^FAILS=1$'
probe 'validator_res 2 "$LOG.absent" 0'
check "no log at all: still a FAIL, with the exit code" says '^MARGINE-SEC: validator FAIL exit code 2 and no FAIL line in its log$'

probe 'for u in margine-staleness.service lucciola-remote-login.service mok-enroll.service; do unit_is_ours "$u" && echo "ours $u"; done'
check "margine-* is ours" says '^ours margine-staleness.service$'
check "lucciola-* is ours" says '^ours lucciola-remote-login.service$'
check "mok-enroll is ours" says '^ours mok-enroll.service$'
probe 'for u in cups.service systemd-lucciola.service notlucciola-x.service ""; do unit_is_ours "$u" && echo "ours <$u>"; done; true'
check "anyone else's unit is not" quiet '^ours '

printf '%s\n' '# reviewed: nothing' '' > "$T/allow"
: > "$T/avc"
probe 'selinux_res Enforcing "$TMPD/avc" "$TMPD/allow"'
check "enforcing, no denial: two PASS" says '^MARGINE-SEC: selinux-enforcing PASS' && check "...denials PASS" says '^MARGINE-SEC: selinux-denials PASS'
check "...and the gate is not touched" says '^FAILS=0$'
probe 'selinux_res Permissive "$TMPD/avc" "$TMPD/allow"'
check "a permissive VM: FAIL, saying so" says '^MARGINE-SEC: selinux-enforcing FAIL the VM runs Permissive, not enforcing$'
check "...counted" says '^FAILS=1$'
probe 'selinux_res "" "$TMPD/avc" "$TMPD/allow"'
check "no answer from getenforce: FAIL" says '^MARGINE-SEC: selinux-enforcing FAIL the VM runs with SELinux unknown'
printf '%s\n' '      2 { read } for pid=1 comm="foo" name="bar" scontext=system_u:system_r:foo_t:s0 tcontext=system_u:object_r:etc_t:s0 tclass=file' \
  '      1 { write } for pid=2 comm="baz" scontext=system_u:system_r:baz_t:s0 tcontext=system_u:object_r:var_t:s0 tclass=dir' > "$T/avc"
probe 'selinux_res Enforcing "$TMPD/avc" "$TMPD/allow"'
check "a denial: FAIL, no longer a WARN" says '^MARGINE-SEC: selinux-denials FAIL 2 distinct; top: .*comm="foo"'
check "...counted" says '^FAILS=1$'
printf '%s\n' '# baz writing var_t: reviewed in a test' 'comm="baz" .*tcontext=system_u:object_r:var_t' > "$T/allow"
probe 'selinux_res Enforcing "$TMPD/avc" "$TMPD/allow"'
check "the allow list takes what it matches" says '^MARGINE-SEC: selinux-denials FAIL 1 distinct; top: .*comm="foo"'
check "...and only that" quiet 'comm="baz"'
printf '%s\n' 'comm="baz"' 'comm="foo"' > "$T/allow"
probe 'selinux_res Enforcing "$TMPD/avc" "$TMPD/allow"'
check "every denial allowed: PASS" says '^MARGINE-SEC: selinux-denials PASS' && check "...counted as nothing" says '^FAILS=0$'
probe 'selinux_res Enforcing "$TMPD/avc" "$TMPD/allow.absent"'
check "no allow list: every denial counts" says '^MARGINE-SEC: selinux-denials FAIL 2 distinct'

# The firewall, on firewall-cmd's own words (taken from firewalld 2.5.2 in a
# container of the image, 2026-12-07).
cat > "$T/zone" <<'Z'
lucciola-public (default, active)
  target: default
  ingress-priority: 0
  egress-priority: 0
  icmp-block-inversion: no
  interfaces: enp1s0
  sources: 
  services: dhcpv6-client
  ports: 
  protocols: 
  forward: no
  masquerade: no
  forward-ports: 
  source-ports: 
  icmp-blocks: 
  rich rules: 
Z
cat > "$T/policy" <<'P'
lucciola-public-no-mdns (active)
  priority: -10
  target: CONTINUE
  ingress-zones: HOST
  egress-zones: lucciola-public
  rich rules: 
	rule family="ipv4" destination address="224.0.0.251" port port="5353" protocol="udp" drop
	rule family="ipv6" destination address="ff02::fb" port port="5353" protocol="udp" drop
P
: > "$T/open"
probe 'firewall_res lucciola-public "$TMPD/zone" "$TMPD/policy" "$TMPD/open"'
check "lucciola-public, DHCPv6 only, policy active, nothing open: three PASS" says '^MARGINE-SEC: firewall-zone PASS default zone lucciola-public, only DHCPv6 comes in$'
check "...the mDNS policy" says '^MARGINE-SEC: firewall-mdns PASS' && check "...nothing reachable" says '^MARGINE-SEC: firewall-reach PASS'
check "...and the gate is not touched" says '^FAILS=0$'
sed 's/^  ports: $/  ports: 1025-65535\/udp 1025-65535\/tcp/; s/^  services: dhcpv6-client$/  services: dhcpv6-client samba-client/' "$T/zone" > "$T/zone.open"
probe 'firewall_res FedoraWorkstation "$TMPD/zone.open" "$TMPD/policy" "$TMPD/open"'
check "Fedora's zone as the default: FAIL, naming it" says '^MARGINE-SEC: firewall-zone FAIL the default zone is FedoraWorkstation, not lucciola-public$'
probe 'firewall_res lucciola-public "$TMPD/zone.open" "$TMPD/policy" "$TMPD/open"'
check "lucciola-public with ports or services added: FAIL, naming them" says '^MARGINE-SEC: firewall-zone FAIL lucciola-public lets in more than DHCPv6: samba-client 1025-65535/udp 1025-65535/tcp$'
check "...counted" says '^FAILS=1$'
probe 'firewall_res lucciola-public "$TMPD/absent" "$TMPD/policy" "$TMPD/open"'
check "no answer from firewalld about the zone: FAIL" says '^MARGINE-SEC: firewall-zone FAIL firewalld did not describe lucciola-public$'
probe 'firewall_res "" "$TMPD/absent" "$TMPD/absent" "$TMPD/open"'
check "firewalld not running: FAIL" says '^MARGINE-SEC: firewall-zone FAIL the default zone is unknown' && check "...and the policy FAIL too" says '^MARGINE-SEC: firewall-mdns FAIL'
sed 's/ (active)$/ (inactive)/' "$T/policy" > "$T/policy.off"
probe 'firewall_res lucciola-public "$TMPD/zone" "$TMPD/policy.off" "$TMPD/open"'
check "an inactive mDNS policy: FAIL" says '^MARGINE-SEC: firewall-mdns FAIL the policy lucciola-public-no-mdns is missing or inactive$'
printf 'tcp 8080\nudp 5353\n' > "$T/open"
probe 'firewall_res lucciola-public "$TMPD/zone" "$TMPD/policy" "$TMPD/open"'
check "a listener reachable through the default zone: FAIL, naming it" says '^MARGINE-SEC: firewall-reach FAIL reachable from a public network: tcp 8080 udp 5353 $'
check "...counted" says '^FAILS=1$'
check "the probe asks firewalld for the default zone and hands it all to firewall_res" grep -qE '^firewall_res "\$fw_def" /tmp/fw-zone.txt /tmp/fw-policy.txt /tmp/fw-open.txt$' "$PROBE"
check "...a listener counts as open when the default zone lets its port in" grep -qF '[ "$(firewall-cmd --zone="${fw_def:-none}" --query-port="$port/$proto" 2>/dev/null)" = yes ] && echo "$proto $port" >> /tmp/fw-open.txt' "$PROBE"
check "...and no firewall verdict is written outside firewall_res" [ "$(grep -cE 'res firewall-(zone|mdns|reach) ' "$PROBE")" = 8 ]

# The probe uses what was tried above, with the real exit code.
check "the probe runs the validator under the limit it names" grep -qE '^MARGINE_VALIDATE_CONTEXT=smoke-boot timeout "\$VALIDATOR_TIMEOUT" /usr/bin/lucciola-validate-margine-system > /tmp/validate.log 2>&1 \|\| vrc=\$\?$' "$PROBE"
check "...and hands its exit code to validator_res" grep -qE '^validator_res "\$vrc" /tmp/validate.log ' "$PROBE"
check "...a failed unit goes through unit_is_ours" grep -qE '^    if unit_is_ours "\$u"; then$' "$PROBE"
check "...and no validator verdict is written outside validator_res" [ "$(grep -c 'res validator ' "$PROBE")" = 3 ]
check "the probe hands getenforce and the allow list to selinux_res" grep -qE '^  selinux_res "\$\(getenforce 2>/dev/null\)" /tmp/avc.txt "\$SMOKE/selinux-allow.txt"$' "$PROBE"
check "...and writes no denial verdict of its own outside it, but the not-root WARN" [ "$(grep -c 'res selinux-denials ' "$PROBE")" = 3 ]
check "the injection boots the VM enforcing: no enforcing=0" bash -c '! grep -q "add_karg \"enforcing=0\"" "$1"' _ "$ROOT/.github/scripts/inject-gui-probe.sh"
check "...it labels with the image's setfiles and checks every path" grep -q 'setfiles -F -r "\$dep"' "$ROOT/.github/scripts/inject-gui-probe.sh"
check "...and the allow list reaches the VM" grep -q 'selinux-allow.txt" "\$ETC/margine-smoke/selinux-allow.txt"' "$ROOT/.github/scripts/inject-gui-probe.sh"

if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
