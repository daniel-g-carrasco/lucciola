#!/usr/bin/env bash
# Lucciola's security smoke probe (written for Margine): runs INSIDE the smoke-boot VM as a root
# oneshot (margine-security-smoke.service), injected into the qcow2 by
# .github/scripts/inject-gui-probe.sh. GATING: qemu-boot-wait.sh refuses
# to pass the boot without "MARGINE-SEC-SMOKE: PASS" (2026-10-07).
#
# Why: every security hole found in the first week of October 2026 was
# "present but never exercised": a kernel signing chain nobody booted
# with Secure Boot on, an enrollment service that never enrolled, image
# signatures no device could read, an SELinux home mapping inherited
# reversed. Each check below exercises the promise on the booted system,
# the way a user's machine does.
#
# The VM boots with Secure Boot enforcing (OVMF + Microsoft keys + the
# Margine key in MokList) and a software TPM. SELinux is enforcing, as on
# every install, since 2026-12-07 (register item E3): inject-gui-probe.sh
# labels the files it adds with the image's own policy. Before, the VM ran
# permissive because those files carried no labels.
set -u
out() {
  # PROBE_STDOUT=1: print instead (running it by hand on a real machine)
  if [ "${PROBE_STDOUT:-0}" = 1 ]; then echo "$@"; return 0; fi
  echo "$@" > /dev/console 2>/dev/null || true
  echo "<sec> $*" > /dev/kmsg 2>/dev/null || true
}
FAILS=0
res() {  # name PASS|FAIL|WARN detail
  out "MARGINE-SEC: $1 $2 ${3:-}"
  [ "$2" = FAIL ] && FAILS=$((FAILS + 1))
  return 0
}
# A failed unit of ours fails the gate; anyone else's is reported.
unit_is_ours() {
  case "$1" in
    margine-*|lucciola-*|mok-enroll*) return 0 ;;
    *) return 1 ;;
  esac
}
# The in-image validator's verdict, from its exit code, its log and how long
# it took. GATING since 2026-11-10 (register item E1; six clean smoke boots
# in a row before the switch): anything but exit 0 is a FAIL, named by the
# validator's own first FAIL lines, or by the exit code when it has none (a
# timeout, a validator that is missing or crashed). The time is on the PASS
# line so a validator creeping towards its limit shows before it gets there.
VALIDATOR_TIMEOUT=180
validator_res() {  # RC LOG SECONDS
  local rc="$1" log="$2" secs="${3:-?}" why
  if [ "$rc" = 0 ]; then
    res validator PASS "lucciola-validate-margine-system (${secs} s of ${VALIDATOR_TIMEOUT})"
  elif [ "$rc" = 124 ]; then
    res validator FAIL "lucciola-validate-margine-system did not finish in ${VALIDATOR_TIMEOUT} s"
  else
    why="$(sed 's/\x1b\[[0-9;]*m//g' "$log" 2>/dev/null | grep -m3 'FAIL' | tr '\n' ' ' | cut -c1-220)"
    res validator FAIL "${why:-exit code $rc and no FAIL line in its log}"
  fi
}
# SELinux in the smoke VM, GATING since 2026-12-07 (register items E2 and
# E3, after every smoke boot from 2026-11-22 to 2026-12-06 logged no denial
# outside the test scaffolding). The VM must run enforcing, as installs do,
# and every denial is a FAIL unless a line of the reviewed allow list
# (extended regular expressions, # comments) matches it.
selinux_res() {  # MODE AVC_FILE ALLOW_FILE
  local mode="$1" avcs="$2" allow="$3" left patterns
  case "$mode" in
    Enforcing) res selinux-enforcing PASS "the VM boots enforcing" ;;
    *) res selinux-enforcing FAIL "the VM runs ${mode:-with SELinux unknown}, not enforcing" ;;
  esac
  patterns="$(grep -vE '^[[:space:]]*(#|$)' "$allow" 2>/dev/null || true)"
  if [ -n "$patterns" ]; then
    left="$(grep -vE -f <(printf '%s\n' "$patterns") "$avcs" 2>/dev/null || true)"
  else
    left="$(cat "$avcs" 2>/dev/null || true)"
  fi
  if [ -z "$left" ]; then
    res selinux-denials PASS "none outside the test scaffolding and the allow list"
  else
    res selinux-denials FAIL "$(printf '%s\n' "$left" | wc -l) distinct; top: $(printf '%s\n' "$left" | head -3 | tr '\n' '|' | cut -c1-260)"
  fi
}
# The firewall (claim C9, decision D2, item E8, GATING since it was written,
# 2026-12-07): the default zone is lucciola-public, which lets in nothing but
# DHCPv6; the policy that keeps mDNS from leaving to a public network is
# active; and no listener on a non-loopback address is reachable through the
# default zone. The expected names are written here on purpose, not read
# from /usr/libexec/lucciola/network: this checks the image, not itself.
firewall_res() {  # DEFAULT_ZONE ZONE_INFO POLICY_INFO OPEN_LISTENERS
  local def="$1" info="$2" policy="$3" open="$4" extra
  if [ "$def" != lucciola-public ]; then
    res firewall-zone FAIL "the default zone is ${def:-unknown}, not lucciola-public"
  else
    extra="$(sed -n -e 's/^[[:space:]]*services:[[:space:]]*//p' "$info" 2>/dev/null | tr ' ' '\n' | grep -vx -e dhcpv6-client -e '' | tr '\n' ' ')"
    extra+="$(sed -n -e 's/^[[:space:]]*ports:[[:space:]]*//p' "$info" 2>/dev/null)"
    if [ ! -s "$info" ]; then
      res firewall-zone FAIL "firewalld did not describe $def"
    elif [ -n "${extra// /}" ]; then
      res firewall-zone FAIL "$def lets in more than DHCPv6: ${extra}"
    else
      res firewall-zone PASS "default zone $def, only DHCPv6 comes in"
    fi
  fi
  if grep -q '(active)' "$policy" 2>/dev/null && grep -qE 'egress-zones:[[:space:]]*lucciola-public' "$policy" \
     && grep -q 'destination address="224.0.0.251" port port="5353" protocol="udp" drop' "$policy"; then
    res firewall-mdns PASS "no mDNS leaves to a public network"
  else
    res firewall-mdns FAIL "the policy lucciola-public-no-mdns is missing or inactive"
  fi
  if [ -s "$open" ]; then
    res firewall-reach FAIL "reachable from a public network: $(tr '\n' ' ' < "$open")"
  else
    res firewall-reach PASS "no listener is reachable from a public network"
  fi
}
# PROBE_FUNCTIONS_ONLY=1: stop here when sourced (tests/security-probe.test.sh).
if [ "${PROBE_FUNCTIONS_ONLY:-0}" = 1 ]; then return 0 2>/dev/null || exit 0; fi

SMOKE="${PROBE_DIR:-/etc/margine-smoke}"
REF="$(cat "$SMOKE/image-ref" 2>/dev/null || true)"

# 1. Secure Boot enforcing, and still booted: shim accepted the kernel.
sb="$(mokutil --sb-state 2>&1 | head -n1)"
case "$sb" in
  *"SecureBoot enabled"*) res secure-boot PASS "booted with Secure Boot enforcing" ;;
  *) res secure-boot FAIL "$sb" ;;
esac

# 2. The Margine key is the one shim trusts here, and Margine's own helper
#    agrees (the helper is what users rely on: ujust lucciola-secureboot).
k="$(mokutil --test-key /usr/share/cert/MOK.der 2>/dev/null)"
case "$k" in
  *"is already enrolled"*) res mok-key PASS "Margine key in MokList" ;;
  *) res mok-key FAIL "${k:-mokutil gave no answer}" ;;
esac
h="$(/usr/libexec/margine/mok-enroll status 2>/dev/null || true)"
[ "$h" = enrolled ] && res mok-helper PASS "mok-enroll status: enrolled" || res mok-helper FAIL "mok-enroll status: ${h:-no answer}"

# 3. Measured boot reaches the TPM: PCR 7 (Secure Boot policy) extended.
pcr=/sys/class/tpm/tpm0/pcr-sha256/7
if [ -r "$pcr" ]; then
  v="$(cat "$pcr")"
  case "$v" in
    ""|*[!0]*) [ -n "$v" ] && res tpm-pcr7 PASS "PCR 7 measured" || res tpm-pcr7 FAIL "PCR 7 unreadable" ;;
    *) res tpm-pcr7 FAIL "PCR 7 all zeros: nothing measured" ;;
  esac
else
  res tpm-pcr7 WARN "no TPM in this VM"
fi

# 4. SELinux maps the real home path, not the /home alias (2026-10 bug:
#    the base's policy package reversed it and every home became default_t).
a="$(matchpathcon /var/home/probe/.ssh 2>/dev/null)"
b="$(matchpathcon /var/home/probe 2>/dev/null)"
case "$a" in *:ssh_home_t:*) res selinux-ssh-home PASS "${a##* }" ;; *) res selinux-ssh-home FAIL "${a:-no answer}" ;; esac
case "$b" in *:user_home_dir_t:*) res selinux-home-dir PASS "${b##* }" ;; *) res selinux-home-dir FAIL "${b:-no answer}" ;; esac

# 5. The device verifies Lucciola images: a sigstoreSigned scope, with its
#    key present, for the lucciola repository it updates from and for the
#    margine one it shares the key with. Without it every "signed"
#    transport falls through to insecureAcceptAnything and checks nothing.
if python3 - <<'PY' 2>/dev/null
import json, os, sys
p = json.load(open("/etc/containers/policy.json"))
ok = True
for repo in ("ghcr.io/daniel-g-carrasco/lucciola", "ghcr.io/daniel-g-carrasco/margine"):
    r = p["transports"]["docker"][repo][0]
    ok = ok and r["type"] == "sigstoreSigned" and os.path.isfile(r["keyPath"])
sys.exit(0 if ok else 1)
PY
then
  res trust-policy PASS "policy.json requires the signature for lucciola and margine"

  # 6. ...and that check passes for the very image under test, through the
  #    device's own stack (containers/image as rpm-ostree uses it): the
  #    policy is evaluated before any blob is copied, so "Copying blob"
  #    means the signature was accepted.
  if [ -n "$REF" ]; then
    rm -rf /var/tmp/sigcheck
    timeout 120 skopeo copy --retry-times 2 "docker://$REF" dir:/var/tmp/sigcheck > /tmp/sigcheck.log 2>&1
    if grep -q "Copying blob" /tmp/sigcheck.log; then
      res image-signature PASS "device policy accepts $REF"
    elif grep -qiE "signature|rejected|policy" /tmp/sigcheck.log; then
      res image-signature FAIL "$(grep -m1 -oE 'msg=.*|rejected.*' /tmp/sigcheck.log | cut -c1-200)"
    else
      res image-signature WARN "no verdict (network?): $(tail -n1 /tmp/sigcheck.log | cut -c1-160)"
    fi
    rm -rf /var/tmp/sigcheck
  else
    res image-signature WARN "image reference not injected"
  fi
else
  res trust-policy FAIL "no sigstoreSigned scope for ghcr.io/daniel-g-carrasco/lucciola or .../margine (or its key is missing)"
fi

# 7. No unexpected network listeners on non-loopback addresses.
allow="$SMOKE/listeners-allow.txt"
lfail=0
while read -r proto addr; do
  case "$addr" in 127.*|"[::1]"*|*%lo:*) continue ;; esac
  port="${addr##*:}"
  if grep -qxE "${proto}[[:space:]]+${port}" "$allow" 2>/dev/null; then
    continue
  fi
  res listener FAIL "unexpected $proto listener on $addr"
  lfail=1
done < <(ss -H -tlnu 2>/dev/null | awk '{print $1, $5}' | sort -u)
[ "$lfail" = 0 ] && res listeners PASS "only allowed ports on non-loopback addresses"

# 7b. The firewall: firewall_res above, on what firewalld says in the VM.
fw_def="$(firewall-cmd --get-default-zone 2>/dev/null || true)"
firewall-cmd --info-zone="${fw_def:-none}" > /tmp/fw-zone.txt 2>/dev/null || : > /tmp/fw-zone.txt
firewall-cmd --info-policy=lucciola-public-no-mdns > /tmp/fw-policy.txt 2>/dev/null || : > /tmp/fw-policy.txt
: > /tmp/fw-open.txt
while read -r proto addr; do
  case "$addr" in 127.*|"[::1]"*|*%lo:*) continue ;; esac
  port="${addr##*:}"
  [ "$(firewall-cmd --zone="${fw_def:-none}" --query-port="$port/$proto" 2>/dev/null)" = yes ] && echo "$proto $port" >> /tmp/fw-open.txt
done < <(ss -H -tlnu 2>/dev/null | awk '{print $1, $5}' | sort -u)
firewall_res "$fw_def" /tmp/fw-zone.txt /tmp/fw-policy.txt /tmp/fw-open.txt

# 8. Failed units: a failed unit of ours (margine-*, lucciola-*, mok-enroll*)
#    fails the gate, others are reported. Both lines carry the end of the
#    unit's journal: on 2026-12-15 a base unit failed with nothing but its
#    name in the log, and the cause took a rebuild to find.
#    An empty list says so explicitly: no line at all would look the same as
#    a check that never ran.
if failed_list="$(systemctl list-units --failed --plain --no-legend 2>/dev/null)"; then
  mapfile -t failed < <(printf '%s\n' "$failed_list" | awk 'NF {print $1}')
  for u in "${failed[@]}"; do
    why="$(journalctl -b -u "$u" --no-pager -o cat 2>/dev/null | tail -n 4 | tr '\n' ' ' | cut -c1-240)"
    if unit_is_ours "$u"; then
      res failed-unit FAIL "$u: $why"
    else
      res failed-unit WARN "$u: $why"
    fi
  done
  [ "${#failed[@]}" -eq 0 ] && res failed-units PASS "no failed units"
else
  res failed-units FAIL "could not list failed units"
fi

# 8b. /boot is read-only again once the boot-time writers are done. Fresh
#     bootc installs (this VM) mount it read-only; Margine's helpers make it
#     writable only for their own writes (#456). Read-write here means one
#     of them left it open, or bootc changed its default: look either way.
#     Reported, not gating: root can remount it, so read-only is protection
#     against accidents, not a security boundary.
boot_opts="$(findmnt -no OPTIONS /boot 2>/dev/null || true)"
case ",$boot_opts," in
  ,,)     res boot-ro WARN "/boot is not a separate mount" ;;
  *,ro,*) res boot-ro PASS "/boot is read-only" ;;
  *)      res boot-ro WARN "/boot is mounted read-write after boot: ${boot_opts}" ;;
esac

# 9. The in-image acceptance test (audit 2026-06-05 §8 rec #19): the same
#    validator users run, in its smoke-boot context. Gating, see
#    validator_res above.
vstart=$SECONDS; vrc=0
MARGINE_VALIDATE_CONTEXT=smoke-boot timeout "$VALIDATOR_TIMEOUT" /usr/bin/lucciola-validate-margine-system > /tmp/validate.log 2>&1 || vrc=$?
validator_res "$vrc" /tmp/validate.log "$((SECONDS - vstart))"

# 10. SELinux: enforcing, and no denial outside the test scaffolding and
#     the reviewed allow list (selinux_res above).
journalctl -b -k --no-pager -o cat 2>/dev/null | grep 'avc:  denied' \
  | grep -vE 'margine-smoke|smoke|unlabeled_t|/var/home/smoke' | sed -E 's/.*avc:  denied  //' \
  | sort | uniq -c | sort -rn > /tmp/avc.txt || true
if [ "$(id -u)" != 0 ]; then
  res selinux-denials WARN "not root: kernel log not readable"
else
  selinux_res "$(getenforce 2>/dev/null)" /tmp/avc.txt "$SMOKE/selinux-allow.txt"
fi

if [ "$FAILS" -eq 0 ]; then
  out "MARGINE-SEC-SMOKE: PASS"
else
  out "MARGINE-SEC-SMOKE: FAIL ($FAILS check(s))"
fi
exit 0
