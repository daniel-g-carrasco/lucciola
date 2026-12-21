#!/usr/bin/env bash
# check-upstreams.sh — print upstream-project activity since the most
# recent "Last reviewed" date recorded in docs/upstream-inspirations.md.
#
# This is the manual-review companion to docs/upstream-inspirations.md.
# Use it quarterly (or after a build failure that smells like an
# upstream behaviour change) to know whether one of the projects we
# inherit from or derive code from has moved meaningfully since we
# last checked.
#
# Requires: gh CLI authenticated, jq, curl.

set -euo pipefail

# Resolve repo root (works from anywhere)
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# CHECK_UPSTREAMS_DOC: another document, for tests/check-upstreams.test.sh.
DOC="${CHECK_UPSTREAMS_DOC:-${REPO_ROOT}/docs/upstream-inspirations.md}"

if [[ ! -f "$DOC" ]]; then
  echo "ERROR: $DOC not found" >&2
  exit 1
fi

declare -A repos=(
  # The FROM base of every image since 2026-10-11 (silverblue-main). It was
  # missing from this list until the 2026-11 review: a package dropped from
  # the base (ublue-os-udev-rules, 2026-10-26) or a unit added to it (the
  # two bootc-update-* units of baseline drift #59) shows up here first.
  [main]="ublue-os/main"
  [bluefin]="ublue-os/bluefin"
  [origami]="john-holt4/Origami-Linux"   # GitHub mirror; canonical is on GitLab
  [morros]="morrolinux/morros"
  [image-template]="ublue-os/image-template"
  # hhd-dev/rechunk left this list on 2026-11-10: archived upstream on
  # 2026-10-13, and not ours since the chunker switch of 2026-08-31.
  [bazzite]="ublue-os/bazzite"
  # OGC kernel — not used by Margine (see ADR 0006), but we watch it so we
  # know when re-review trigger #3 (OGC adopts BORE + ThinLTO + HZ=1000)
  # fires. If OGC closes the perf gap, staying on kernel-cachyos becomes
  # harder to defend.
  [ogc-kernel]="OpenGamingCollective/kernel-packages"
  # CachyOS kernel — bieszczaders/kernel-cachyos is a COPR slug, not a
  # github repo (it lives on copr.fedoraproject.org), so we monitor the
  # upstream CachyOS/linux-cachyos kernel fork instead. ADR 0006
  # re-review trigger #1 ("no new build for 30 days") still has to be
  # checked against copr.fedorainfracloud.org/coprs/bieszczaders/
  # kernel-cachyos manually — out of scope for this script.
  [kernel-cachyos]="CachyOS/linux-cachyos"
  # Sealed bootable container images — Fedora upstream test repo for
  # systemd-boot + UKI + composefs + fs-verity. ADR 0007 tracks the
  # migration timeline; when this repo drops its "test only" warning
  # and starts pushing production-signed images, Margine has to plan
  # the custom-kernel rewrite.
  [sealed-images]="travier/fedora-atomic-desktops-sealed"
  # chunkah — the chunker behind every :stable and :lts since 2026-08-31,
  # pinned by digest (v0.6.0) in build.yml / build-lts.yml. A new release
  # is a reason to re-measure layer sharing; coreos/chunkah#160 (mtime
  # clamp) is the issue our 99-cleanup.sh normalisation works around.
  [chunkah]="coreos/chunkah"
)

# Upstreams whose canonical home is GitLab (path with namespace). Counted
# through the public GitLab API; no token needed for public projects.
declare -A gitlab_repos=(
  # RakuOS — the closest cousin Margine has: Fedora base-atomic + CachyOS
  # kernel + MOK-signed modules + chunkah at build time + a persistent
  # dnf overlay ("hybrid atomic"), with GNOME/KDE/COSMIC/Niri editions
  # and x86-64-v3/v4 builds. The GitHub org RakuOS/* is a stale mirror
  # (last push 2026-07), so watch GitLab.
  [rakuos-base]="rakuos/images/rakuos-base"
  [rakuos-gnome]="rakuos/images/rakuos-gnome"
)

# The newest date in the table's last column, and only there. Any other
# date in the document is history: the 2026-11 run counted from 2026-10-11,
# the day of the base switch named in a table cell, not from the review of
# 2026-10-03.
LAST_REVIEWED=$(grep -oE '\| *202[0-9]-[0-9]{2}-[0-9]{2} *\|[[:space:]]*$' "$DOC" \
                  | grep -oE '202[0-9]-[0-9]{2}-[0-9]{2}' | sort -u | tail -1 || true)
if [[ -z "$LAST_REVIEWED" ]]; then
  echo "ERROR: no 'Last reviewed' date found in $DOC" >&2
  exit 1
fi

# --last-reviewed: print the date and stop, without the network.
if [[ "${1:-}" == "--last-reviewed" ]]; then
  echo "$LAST_REVIEWED"
  exit 0
fi

echo "Most recent 'Last reviewed' date in $DOC: $LAST_REVIEWED"
echo
echo "Counting commits per upstream since that date..."
echo

SINCE="${LAST_REVIEWED}T00:00:00Z"
# Commits by these authors are automation (digest, dependency and action
# bumps). They are counted apart, so the few that people wrote stand out:
# in 2026-11 ublue-os/main had 114 commits, 4 of them by people, one of
# which (#3157) removed two packages from the base.
BOTS='^(ubot-7274|renovate|dependabot|github-actions)([- ]?bot|\[bot\])?$'

# count JSON AUTHOR_FILTER: "TOTAL PEOPLE" for a page of commits, or
# nothing when the page cannot be read. AUTHOR_FILTER is the jq path of
# the author's name in that forge's answer.
count() {
  jq -r --arg bots "$BOTS" "[length, ([.[] | select(($2 // \"\") | test(\$bots; \"i\") | not)] | length)] | @tsv" \
    <<<"$1" 2>/dev/null || true
}

# report NAME REPO URL "TOTAL PEOPLE": one line; "new commit(s)" in it is
# what check-upstreams.yml takes for activity, so only people's commits
# say it.
report() {
  local name="$1" repo="$2" url="$3" total people more=""
  read -r total people <<<"$4" || true
  if ! [[ "$total" =~ ^[0-9]+$ && "$people" =~ ^[0-9]+$ ]]; then
    printf "  %-15s %-30s  %s\n" "$name" "$repo" "? commit(s) (could not ask)"
    return 0
  fi
  # per_page=100: the default page is 30, and "30 new commits" hid how far
  # an upstream had moved (ublue-os/main had 135 in the 2026-11 window). A
  # full page is a lower bound, for both counts.
  (( total == 100 )) && more="+"
  if (( people > 0 )); then
    any_activity=1
    printf "  %-15s %-30s  %s new commit(s), %s by bots  →  %s\n" \
      "$name" "$repo" "$people$more" "$((total - people))$more" "$url"
  elif (( total > 0 )); then
    printf "  %-15s %-30s  %s\n" "$name" "$repo" "0 commit(s) by people, $total$more by bots (no review needed)"
  else
    printf "  %-15s %-30s  %s\n" "$name" "$repo" "0 commit(s) (no review needed)"
  fi
}

any_activity=0
for name in $(echo "${!repos[@]}" | tr ' ' '\n' | sort); do
  repo="${repos[$name]}"
  json=$(gh api -X GET "/repos/${repo}/commits" -f since="$SINCE" -f per_page=100 2>/dev/null || true)
  report "$name" "$repo" "https://github.com/$repo/commits/main" "$(count "$json" '(.author.login // .commit.author.name)')"
done

for name in $(echo "${!gitlab_repos[@]}" | tr ' ' '\n' | sort); do
  repo="${gitlab_repos[$name]}"
  enc="${repo//\//%2F}"
  json=$(curl -fsS "https://gitlab.com/api/v4/projects/${enc}/repository/commits?since=${SINCE}&per_page=100" 2>/dev/null || true)
  report "$name" "$repo" "https://gitlab.com/$repo/-/commits/main" "$(count "$json" '.author_name')"
done

# What the base installs and removes lives in ublue-os/main's build_files/
# and packages.json: every commit there is listed, bots included, because
# one of them can take a package away (#3157, 2026-11-29: kernel-tools,
# found only when the package-removal guard stopped the build).
echo
base_pages=""
base_ok=1
for path in build_files packages.json; do
  if ! page=$(gh api -X GET /repos/ublue-os/main/commits -f since="$SINCE" -f path="$path" -f per_page=100 2>/dev/null) \
     || ! jq -e 'type == "array"' <<<"$page" >/dev/null 2>&1; then
    base_ok=0; break
  fi
  base_pages+="$page"$'\n'
done
if (( ! base_ok )); then
  echo "ublue-os/main: could not list the commits to build_files/ and packages.json."
else
  base=$(jq -rs 'add | unique_by(.sha) | sort_by(.commit.author.date) | .[]
    | "    \(.sha[0:9]) \(.commit.author.date[0:10]) \(.author.login // .commit.author.name): \(.commit.message | split("\n")[0])"' \
    <<<"$base_pages")
  if [[ -n "$base" ]]; then
    any_activity=1
    echo "ublue-os/main: $(grep -c . <<<"$base") new commit(s) to build_files/ or packages.json, what the base installs and removes:"
    echo "$base"
  else
    echo "ublue-os/main: nothing new in build_files/ or packages.json."
  fi
fi

echo
if (( any_activity )); then
  cat <<EOF
For each upstream with new commits, skim the commit log on GitHub or GitLab.
If anything affects what's listed in docs/upstream-inspirations.md
(custom-kernel script for Origami, build pattern for MorrOS, packages
and units of the base, chunkah's flags, …) update the
'Last reviewed' date in that table row to today: $(date -u +%Y-%m-%d)
EOF
else
  echo "No new activity; nothing to do."
fi
