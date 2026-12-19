#!/usr/bin/env bash
# Do the on-demand layers still resolve against the published image, and
# should a build start because one does not?
#
#   usage: layer-watch.sh <image-ref>        (base-watch.yml, about every six hours)
#   env:   LAYERS        the layers to check (default: gaming-native developer phone,
#                        the ones build.yml checks)
#          MAX_TRIES     builds after the image before giving up (default 2)
#          LAYER_RESOLVE the check (default: layer-resolve.sh beside this script)
#          CONFIRM_PAUSE seconds between two looks at a layer (default 60)
#   writes to $GITHUB_OUTPUT: rebuild=true|false, stuck=true|false,
#          broken=<layers>, message=<one line for ntfy>; to
#          $GITHUB_STEP_SUMMARY which layer and which packages.
#   exit:  0, whatever the verdict (the workflow acts on the outputs)
#
# WHY (2026-12-11). The layers are checked when an image is built
# (build.yml) and booted (smoke-boot), but Fedora keeps moving after that:
# a stable release keeps only the newest build of a package in updates,
# so when it pushed libcurl-8.21.0-13 the i686 build of -12, the twin of
# the image's x86_64 libcurl, was gone, and every machine with the gaming
# layer stopped updating (rpm-ostree could not depsolve the layer), as
# did `ujust lucciola-gaming-native` on a new machine. Builds started on
# commits, on Sundays and when the base moved: nothing noticed. A build
# cures it: the build aligns the image with what the repositories hold
# (build_files/custom-kernel/gaming-align.sh).
#
# The verdict is layer-resolve.sh's, against the image people run: rc 1
# when the layer does not resolve and, since 2026-12-14, when it resolves
# with an i686 package off its x86_64 twin's version, which rpm-ostree may
# refuse to install. A build cures that when its alignment moves the
# image's twin; when it does not (a pair the layer brings in two versions
# while Fedora is halfway through a push, a twin dnf saw no need to
# upgrade), two builds later the verdict is "stuck" below and a person is
# told. The majority of up to three looks decides it (two that agree end it): the
# mirrors disagree while a push propagates, and each look picks its mirror
# afresh. On 2026-12-11 one mirror still served libcurl -12 and another -13:
# the image of the 10th failed on the second and resolved on the first,
# and an image built with -13 failed on the first. One look, or "fails
# twice in a row", would have started a build for nothing or missed the
# break.
#   - every layer resolves, or a layer has no majority (rc 2, or podman
#     could not run it: an unreachable mirror is not a broken layer):
#     nothing to do;
#   - a layer does not resolve (two looks with rc 1) and a build is queued
#     or running:
#     nothing to do, that build may be the cure (build.yml cancels a run in
#     progress, as base-watch already knows);
#   - a layer does not resolve and fewer than MAX_TRIES builds of main have
#     finished since the image was built: rebuild;
#   - otherwise the builds did not cure it (Fedora halfway through a push,
#     a package that is really broken, a build red for another reason):
#     stuck, no build, and the workflow sends the ntfy notification at
#     every watch until the image resolves again. That is the bound on the
#     loop: at most MAX_TRIES builds for one image, then a person.
set -euo pipefail

IMAGE="${1:?usage: layer-watch.sh <image-ref>}"
LAYERS="${LAYERS:-gaming-native developer phone}"
MAX_TRIES="${MAX_TRIES:-2}"
LAYER_RESOLVE="${LAYER_RESOLVE:-$(dirname "$0")/layer-resolve.sh}"
OUT="${GITHUB_OUTPUT:-/dev/null}"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
LOGS="$(mktemp -d)"; trap 'rm -rf "$LOGS"' EXIT

# decide <broken layers> <builds queued or running, "?" when GitHub did
# not say> <builds finished since the image> <max> [<layers without a
# verdict>]: ok | unknown | busy | rebuild | stuck.
decide() {
  local broken="$1" busy="$2" tries="$3" max="$4" unknown="${5:-}"
  if [[ -z "$broken" ]]; then
    [[ -n "$unknown" ]] && echo unknown || echo ok
  elif [[ "$busy" != 0 ]]; then
    echo busy
  elif (( tries >= max )); then
    echo stuck
  else
    echo rebuild
  fi
}
out() { printf '%s=%s\n' "$1" "$2" >> "$OUT"; }

pulled=false
for attempt in 1 2 3; do
  if podman pull --quiet "$IMAGE" > /dev/null; then pulled=true; break; fi
  echo "pull of $IMAGE, attempt $attempt, failed; retrying in ${PULL_PAUSE:-15} s"; sleep "${PULL_PAUSE:-15}"
done
if [[ "$pulled" != true ]]; then
  echo "::warning::could not pull $IMAGE: the layers were not checked"
  { echo "### On-demand layers against $IMAGE"; echo; echo "Not checked: the image could not be pulled."; } >> "$SUMMARY"
  out rebuild false; out stuck false
  exit 0
fi

broken="" unknown=""
{
  echo "### On-demand layers against $IMAGE"
  echo
  echo "| Layer | Verdict |"
  echo "|---|---|"
} >> "$SUMMARY"
for layer in $LAYERS; do
  passes=0 fails=0 looks=""
  while (( ${#looks} < 3 && passes < 2 && fails < 2 )); do
    [[ -z "$looks" ]] || sleep "${CONFIRM_PAUSE:-60}"
    rc=0
    "$LAYER_RESOLVE" "$IMAGE" "$layer" > "$LOGS/look.log" 2>&1 || rc=$?
    case "$rc" in
      0) passes=$(( passes + 1 )); looks+=P ;;
      1) fails=$(( fails + 1 )); looks+=F; cp "$LOGS/look.log" "$LOGS/$layer.log" ;;
      *) looks+=U ;;
    esac
    echo "$layer: look ${#looks}, rc $rc $(grep -E 'MARGINE-[A-Z]+-RESOLVE: ' "$LOGS/look.log" | tail -n 1 | sed -E 's/^.*-RESOLVE: //' || true)"
  done
  # The line of a failing look when the layer is broken, else the last one.
  (( fails >= 2 )) || cp "$LOGS/look.log" "$LOGS/$layer.log"
  line="$(grep -E 'MARGINE-[A-Z]+-RESOLVE: ' "$LOGS/$layer.log" | tail -n 1 | sed -E 's/^.*-RESOLVE: //; s/\|/\//g' || true)"
  if (( fails >= 2 )); then
    verdict="**does not resolve**"; broken="${broken:+$broken }$layer"
  elif (( passes >= 2 )); then
    verdict="resolves"
  else
    verdict="no verdict"; unknown="${unknown:+$unknown }$layer"
  fi
  echo "| $layer | $verdict (looks: $looks): ${line:-no verdict line} |" >> "$SUMMARY"
done
for layer in $broken; do
  {
    echo
    echo "#### $layer: what dnf says"
    echo '```'
    # dnf's problems, or the i686 packages off their twin, "  name (version, image|layer version)".
    grep -E '^Problem|^  - |cannot install|conflicting|^  [^ ]+ \([^ ]+, (image|layer) [^ ]+\)$' "$LOGS/$layer.log" | head -n 20 || true
    echo '```'
  } >> "$SUMMARY"
done

busy=0 tries=0 since=""
if [[ -n "$broken" ]]; then
  runs() { gh run list --workflow build.yml --branch main "$@" 2>/dev/null; }
  running="$(runs --status in_progress --json databaseId --jq length || true)"
  queued="$(runs --status queued --json databaseId --jq length || true)"
  if [[ "$running" =~ ^[0-9]+$ && "$queued" =~ ^[0-9]+$ ]]; then
    busy=$(( running + queued ))
  else
    echo "::warning::GitHub did not list the build runs: no build started this time"
    busy="?"
  fi
  # When the image was built: the label build.yml writes, else the
  # image's own creation time. Without either, no count: stuck.
  since="$(podman image inspect --format '{{index .Labels "org.opencontainers.image.created"}}' "$IMAGE" 2>/dev/null || true)"
  [[ "$since" == *T*Z ]] || since="$(podman image inspect --format '{{.Created.UTC.Format "2006-01-02T15:04:05Z"}}' "$IMAGE" 2>/dev/null || true)"
  if [[ "$since" == *T*Z ]]; then
    tries="$(runs --status completed --limit 50 --json createdAt --jq "[.[] | select(.createdAt > \"$since\")] | length" || true)"
    [[ "$tries" =~ ^[0-9]+$ ]] || { echo "::warning::GitHub did not list the finished builds: no build started this time"; busy="?"; tries=0; }
  else
    echo "::warning::no creation time on $IMAGE: the builds since it cannot be counted"
    tries="$MAX_TRIES"
  fi
fi

verdict="$(decide "$broken" "$busy" "$tries" "$MAX_TRIES" "$unknown")"
msg=""
case "$verdict" in
  ok)      echo "Every layer resolves against $IMAGE." ;;
  unknown) echo "::notice::no verdict for: $unknown (repositories unreachable?); nothing to do" ;;
  busy)    echo "::notice::$broken does not resolve against $IMAGE; a build is already queued or running" ;;
  rebuild) echo "::warning::$broken does not resolve against $IMAGE; starting a build ($tries of $MAX_TRIES builds since $since)" ;;
  stuck)
    msg="$broken does not resolve against $IMAGE, and $tries builds since it ($since) did not fix it: machines with the layer cannot update. No more builds start on their own."
    echo "::error::$msg" ;;
esac
echo "Decision: **$verdict**${broken:+ ($broken; builds since the image: $tries of $MAX_TRIES)}" | tee -a "$SUMMARY"

out rebuild "$([[ "$verdict" == rebuild ]] && echo true || echo false)"
out stuck "$([[ "$verdict" == stuck ]] && echo true || echo false)"
out broken "$broken"
out message "$msg"
exit 0
