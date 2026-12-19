#!/usr/bin/env bash
# Whether this tick of base-watch.yml runs the watch: prints true or false.
#
# The schedule ticks every hour because GitHub drops about half of its
# scheduled runs; the watch itself is due every six hours. Due when the run
# is manual (EVENT=workflow_dispatch), or when no run of base-watch.yml
# other than this one (RUN_ID), started in the last WATCH_EVERY_MINUTES
# (330: six hours, less half an hour of GitHub's lateness), has a "watch"
# job that completed with success. When the runs cannot be read, due: a watch
# too many costs minutes, one too few can cost a day.
#   env: GH_TOKEN, GH_REPO, EVENT, RUN_ID; WATCH_EVERY_MINUTES, NOW (tests)
set -euo pipefail
every="${WATCH_EVERY_MINUTES:-330}"
now="${NOW:-$(date -u +%s)}"
if [[ "${EVENT:-}" == workflow_dispatch ]]; then echo true; exit 0; fi
since="$(date -u -d "@$((now - every * 60))" +%Y-%m-%dT%H:%M:%SZ)"
if ! runs="$(gh run list --workflow base-watch.yml --created ">=$since" --limit 30 \
      --json databaseId --jq '.[].databaseId' 2>/dev/null)"; then
  echo "::warning::cannot list the runs of base-watch.yml: watching anyway" >&2
  echo true; exit 0
fi
while read -r id; do
  [[ -n "$id" && "$id" != "${RUN_ID:-}" ]] || continue
  if ! jobs="$(gh run view "$id" --json jobs --jq '.jobs[] | select(.name | startswith("Compare base digest")) | .conclusion' 2>/dev/null)"; then
    echo "::warning::cannot read run $id: watching anyway" >&2
    echo true; exit 0
  fi
  if grep -qx success <<<"$jobs"; then
    echo "::notice::run $id watched within the last $every minutes: nothing to do" >&2
    echo false; exit 0
  fi
done <<<"$runs"
echo "::notice::no watch completed in the last $every minutes: watching" >&2
echo true
