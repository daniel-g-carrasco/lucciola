# shellcheck shell=bash
# Native gaming alignment, sourced by custom-kernel/install.sh (the why is
# there, above the call) and tested by tests/gaming-align.test.sh with a
# fake dnf. Needs GAMING_LAYER (the layer's packages) and log, err and
# retry from 00-common.sh.

# The transaction dnf would run to layer GAMING_LAYER on the image, printed;
# 1 when the layer does not resolve or dnf gives no verdict.
gaming_plan() {  # gaming_plan [--refresh]
  local out attempt refresh="${1:-}"
  for attempt in 1 2 3 4 5; do
    # shellcheck disable=SC2086  # $refresh is --refresh or nothing
    out="$(dnf install --assumeno $refresh --setopt=install_weak_deps=False --enablerepo=fedora-multimedia "${GAMING_LAYER[@]}" 2>&1 || true)"
    if grep -q '^Transaction Summary' <<<"$out"; then printf '%s\n' "$out"; return 0; fi
    if grep -qE '^Failed to resolve the transaction|^Problem' <<<"$out"; then
      printf '%s\n' "$out" | tail -n 40 >&2
      err "the gaming-native layer does not resolve against the image even with upgrades allowed"
      return 1
    fi
    log "gaming plan attempt $attempt: no verdict from dnf, retrying in ${GAMING_PLAN_PAUSE:-30} s" >&2
    sleep "${GAMING_PLAN_PAUSE:-30}"
  done
  err "dnf gave no gaming plan in five attempts (repositories down?)"
  return 1
}

# The x86_64 and noarch builds of a plan (on stdin) that take the place of
# an installed package. Rows are " <name> <arch> <epoch:version-release>
# <repo> <size>", and a row that replaces an installed package is followed
# by "   replacing <old>" rows. The i686 chain itself is never picked.
gaming_align_list() {
  awk '
    /^ [^ ]/          { cand = ($2 == "i686") ? "" : $1 "-" $3 "." $2; next }
    /^   replacing /  { if (cand != "") print cand; cand = ""; next }
                      { cand = "" }' | sort -u
}

# The x86_64 packages of the image whose i686 build the plan (on stdin)
# installs: the twins rpm-ostree needs at exactly the same version. Rows
# after "Skipping packages" are builds dnf passed over, not the chain.
gaming_twins() {
  comm -12 \
    <(sed '/^Skipping packages/,$d' | awk '/^ [^ ]/ && $2 == "i686" {print $1}' | sort -u) \
    <(rpm -qa --qf '%{NAME} %{ARCH}\n' | awk '$2 == "x86_64" {print $1}' | sort -u)
}

# What dnf would do to bring the named image packages to the newest build
# the repositories hold, printed; 1 when dnf gives no verdict.
gaming_twin_plan() {  # gaming_twin_plan NAME...
  local out attempt
  for attempt in 1 2 3 4 5; do
    out="$(dnf upgrade --assumeno --setopt=install_weak_deps=False --enablerepo=fedora-multimedia "$@" 2>&1 || true)"
    if grep -qE '^Nothing to do|^Transaction Summary|^Failed to resolve the transaction|^Problem' <<<"$out"; then
      printf '%s\n' "$out"; return 0
    fi
    log "twin upgrade plan attempt $attempt: no verdict from dnf, retrying in ${GAMING_PLAN_PAUSE:-30} s" >&2
    sleep "${GAMING_PLAN_PAUSE:-30}"
  done
  err "dnf gave no upgrade plan for the twins in five attempts (repositories down?)"
  return 1
}

# The builds an upgrade plan (on stdin) installs, as name-epoch:version-
# release.arch, when it only upgrades image packages in place: every
# section is "Upgrading:" and every "replacing" row is the same name. Any
# other plan (a new package, a removal, an obsolete, a skip, a failure)
# prints one line saying why and returns 1: the image gets no package it
# did not have and loses none.
gaming_twin_list() {
  awk '
    /^Failed to resolve the transaction|^Problem/ { bad = bad " (does not resolve)"; exit }
    /^Package +Arch/        { table = 1; next }
    !table                  { next }
    /^Transaction Summary/  { exit }
    /^[A-Z][A-Za-z ,]*:$/   { sec = $0; if (sec != "Upgrading:") bad = bad " " sec; next }
    /^   replacing /        { if ($2 != cur) bad = bad " " cur " replaces " $2; next }
    /^ [^ ]/                { cur = $1; if (sec == "Upgrading:") out[++n] = $1 "-" $3 "." $2 }
    END {
      if (bad != "" || !table) { print "not an in-place upgrade:" (bad != "" ? bad : " no table"); exit 1 }
      for (i = 1; i <= n; i++) print out[i]
    }'
}

# The twins at the newest build of the repositories (2026-12-11). The plan
# above only upgrades what the chain needs on the day of the build: an
# image whose libcurl-8.21.0-12 had its i686 twin then was left behind when
# Fedora pushed -13, since a stable release keeps only the newest build in
# updates (updates-archive keeps no i686), and every machine with the layer
# stopped updating. Taking the newest twin at each build makes a rebuild
# the cure: base-watch.yml starts one when a layer stops resolving against
# :stable. Same view of the repositories as the plan; an upgrade that
# would add or remove a package is not done (a warning says so) and the
# layer still resolves against the image as built. 0 done or nothing to
# do, 1 the downloads failed, 2 dnf gave no verdict.
gaming_twins_upgrade() {  # gaming_twins_upgrade PLAN
  local up list
  local -a twins
  mapfile -t twins < <(gaming_twins <<<"$1")
  if (( ${#twins[@]} == 0 )); then
    log "No x86_64 twin of the layer's i686 chain in the image"
    return 0
  fi
  up="$(gaming_twin_plan "${twins[@]}")" || return 2
  if grep -q '^Nothing to do' <<<"$up"; then
    log "The ${#twins[@]} x86_64 twins of the layer's i686 chain are at the newest build"
    return 0
  fi
  if ! list="$(gaming_twin_list <<<"$up")"; then
    printf '%s\n' "$up" | tail -n 30 >&2
    log "WARNING: the ${#twins[@]} x86_64 twins stay at their builds, $list; a Fedora push of one of them can break the layer until the next image"
    return 0
  fi
  mapfile -t GAMING_TWINS_UP <<<"$list"
  log "Bringing ${#GAMING_TWINS_UP[@]} image packages to the newest build for the i686 chain (${#twins[@]} twins): ${GAMING_TWINS_UP[*]}"
  retry 2 "${GAMING_RETRY_PAUSE:-30}" dnf -y install --setopt=install_weak_deps=False --enablerepo=fedora-multimedia "${GAMING_TWINS_UP[@]}" && return 0
  return 1
}

# One view of the repositories: plan on fresh metadata, then install the
# builds the plan picked and the newest twins on that same metadata (no
# clean, no refresh: the steps of 2026-10-21 must not straddle mirrors).
# 0 aligned, 1 the downloads failed, 2 the layer does not resolve or dnf
# gives no verdict.
gaming_align_round() {
  local plan
  plan="$(gaming_plan --refresh)" || return 2
  mapfile -t GAMING_ALIGN < <(gaming_align_list <<<"$plan")
  if (( ${#GAMING_ALIGN[@]} == 0 )); then
    log "No image package needs upgrading for the gaming-native layer"
  else
    log "Aligning ${#GAMING_ALIGN[@]} image packages with the gaming-native layer: ${GAMING_ALIGN[*]}"
    retry 2 "${GAMING_RETRY_PAUSE:-30}" dnf -y install --setopt=install_weak_deps=False --enablerepo=fedora-multimedia "${GAMING_ALIGN[@]}" || return 1
  fi
  gaming_twins_upgrade "$plan"
}

# Up to ROUNDS views. A view whose builds cannot be downloaded is thrown
# away whole: while Fedora 45 was a pre-release, metadata could still list
# a build every mirror had already dropped (expat-2.8.5 after 2.9.0, on
# 2026-10-21: "All mirrors were tried", 404 on each), and retrying on that
# view only repeated the 404s. Fresh metadata on the next round names the
# build the mirrors hold.
gaming_align() {  # gaming_align [ROUNDS] [PAUSE]
  local rounds=${1:-4} pause=${2:-60} round rc
  for (( round = 1; round <= rounds; round++ )); do
    rc=0
    gaming_align_round || rc=$?
    case $rc in
      0) return 0 ;;
      2) return 1 ;;
    esac
    if (( round < rounds )); then
      log "the alignment could not download the builds the plan picked: a new view of the repositories in ${pause} s (round $(( round + 1 )) of $rounds)"
      dnf -y clean metadata >/dev/null 2>&1 || true
      sleep "$pause"
    fi
  done
  err "aligning the image packages failed in $rounds views of the repositories; aborting"
  return 1
}
