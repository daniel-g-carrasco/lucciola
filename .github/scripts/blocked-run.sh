#!/usr/bin/env bash
# The image stands still: say so in one issue, and close it when it moves.
#
#   blocked-run.sh <workflow file> <issue title> <failures in a row that open it>
#   env: GH_TOKEN, GH_REPO, RUN_ID (this run), RESULT (its job's result),
#        JOB (the job's name)
#
# A job that hits its time limit is "cancelled" for GitHub, like one a person
# or a newer push stopped. The workflows call this only when the run itself
# was not cancelled, so here "cancelled" means the time limit. It opens the
# issue at once, because the list of runs cannot tell a time limit from a
# superseded run and would never count to two; unless RETRY is true, when
# build-retry.yml is about to run it again and that attempt decides.
#
# WHY (2026-12-25). From 23 to 25 December eight builds in a row stopped at
# the same step for the same reason, one every six to eight hours. Each sent
# its own "Build FAILED" notification; nothing said that it was one problem,
# since when, or what it needed. The issue says it once: which step stops,
# the errors it printed, how many runs in a row, since which one. It is
# updated only when the errors change and closes itself with the first run
# that passes.
set -euo pipefail
workflow="${1:?workflow file}" title="${2:?issue title}" least="${3:?failures in a row}"
here="$(dirname "$0")"
run="https://github.com/$GH_REPO/actions/runs/$RUN_ID"

case "$RESULT" in
  success) "$here/tracking-issue.sh" close "$title" "Over: [this run]($run) passed."; exit 0 ;;
  failure) ;;
  cancelled)
    if [[ "${RETRY:-false}" == true ]]; then echo "stopped by its time limit: the automatic retry decides"; exit 0; fi
    least=1 ;;
  *) echo "result $RESULT: neither blocked nor over"; exit 0 ;;
esac

# This run is still going, so it is not in the list. In the list, cancelled
# and skipped runs say nothing about the image.
before="$(gh run list --workflow "$workflow" --branch main --status completed --limit 60 \
  --json databaseId,conclusion,createdAt --jq '.[] | "\(.databaseId) \(.conclusion) \(.createdAt)"')"
count=1 first="$RUN_ID" since=""
while read -r id conclusion created; do
  [[ -n "$id" && "$id" != "$RUN_ID" ]] || continue
  case "$conclusion" in
    failure) count=$((count + 1)); first="$id"; since="${created%T*}" ;;
    success) break ;;
  esac
done <<<"$before"
if (( count < least )); then
  echo "failure $count in a row, an issue opens at $least: the next run may cure it"; exit 0
fi

job="$(gh api "repos/$GH_REPO/actions/runs/$RUN_ID/jobs?per_page=100" \
  --jq ".jobs[] | select(.name == \"$JOB\" and .conclusion == \"$RESULT\") | \"\\(.id) \\([.steps[] | select(.conclusion == \"$RESULT\") | .name] | join(\"; \"))\"" || true)"
errors=""
if [[ -n "$job" ]]; then
  errors="$(gh api "repos/$GH_REPO/check-runs/${job%% *}/annotations?per_page=100" \
    --jq '.[] | select(.annotation_level == "failure") | .message' | grep -v '^Process completed with exit code' | head -c 8000 || true)"
  # Text a build printed, not ours: it must not close the block it is quoted in.
  fence='```'; errors="${errors//"$fence"/"'''"}"
fi
body="$(mktemp)"; trap 'rm -f "$body"' EXIT
{
  echo "\`$workflow\` does not pass on main, so \`:stable\` stays at the last image that did, without the updates that came after it."
  echo
  echo "**Stops at:** $([[ -n "$job" ]] && echo "${job#* }" || echo "unknown: see the run")"
  echo
  echo "**Errors:**"
  echo '````'
  echo "${errors:-none printed: see the run}"
  echo '````'
  echo
  echo "$count in a row${since:+ since $since}: the [first](https://github.com/$GH_REPO/actions/runs/$first), the [latest]($run)."
  echo
  echo "This issue closes itself with the first run that passes."
} > "$body"
"$here/tracking-issue.sh" open "$title" "$body"
