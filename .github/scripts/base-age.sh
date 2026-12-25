#!/usr/bin/env bash
# How old is the base image, and how old is what it was built from?
#
#   usage: base-age.sh <image-ref> <max age in days>
#   prints (for $GITHUB_OUTPUT):
#     image=       the reference
#     state=       fresh | stale | gone | source-stale | source-unknown
#     age=         days since Universal Blue built it
#     source=      the version of the Fedora image under it (45.20261222.0)
#     source_age=  days since that version's date
#   (the last three as far as they are known)
#   exit 0 whatever the state is: the caller raises the alarm.
#
# The two ages are not the same thing. Universal Blue has no daily build: it
# rebuilds on every change merged in its repository, a new Fedora image or
# anything else. When the Fedora image under it stops, the next unrelated
# change still gives a base created today, on the same old Fedora. Universal
# Blue writes its own date in the version LABEL; the manifest's version
# ANNOTATION is inherited from the Fedora image, and is the one read here. The
# two differ in form too (45.20261223 the label, 45.20261222.0 the source).
set -euo pipefail
image="${1:?usage: base-age.sh <image-ref> <max days>}" max="${2:?max age in days}"
now="$(date -u +%s)"
days() {  # days <date>: how long ago; fails on what is not a date, or is to come
  local at; at="$(date -u -d "$1" +%s 2>/dev/null)" && (( at <= now )) && echo $(( (now - at) / 86400 ))
}
is() { echo "state=$1"; exit 0; }

echo "image=$image"
if ! created="$(skopeo inspect --retry-times 3 --no-tags "docker://${image}" | jq -er '.Created')" \
   || ! age="$(days "$created")" \
   || ! manifest="$(skopeo inspect --retry-times 3 --raw "docker://${image}")"; then
  echo "::warning::cannot inspect ${image}, or it has no date" >&2
  is gone
fi
echo "age=$age"
(( age <= max )) || is stale

# Someone else's text, on its way to $GITHUB_OUTPUT: only a version passes.
source="$(jq -r '.annotations["org.opencontainers.image.version"] // empty' <<<"$manifest")"
# Not a pass: the check has lost what it reads and has to be looked at.
if [[ ! "$source" =~ ^[0-9]+\.(20[0-9]{6})\.[0-9]+$ ]] || ! source_age="$(days "${BASH_REMATCH[1]}")"; then
  is source-unknown
fi
echo "source=$source"
echo "source_age=$source_age"
(( source_age <= max )) || is source-stale
is fresh
