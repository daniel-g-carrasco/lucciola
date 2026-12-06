#!/usr/bin/env bash
# build_files/40-spec-scripts/scripts/check-upstreams.sh on a throwaway
# document and a fake gh and curl: the last review is the newest date in the
# table's last column and nothing else (a later date in a cell or in the
# text does not count: the 2026-11 run counted from the day of the base
# switch), a document without one stops the run, a full page of commits
# reads "100+", an upstream that did not move asks for no review, and the
# base is on the list while the archived rechunk is not. Commits by bots
# (ubot-7274, Renovate, Dependabot, GitHub Actions) are counted apart and
# alone ask for no review; every commit of ublue-os/main to build_files/ or
# packages.json is listed on its own, bots included.
# Needs jq.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CU="$ROOT/build_files/40-spec-scripts/scripts/check-upstreams.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() { local n="$1"; shift; if "$@"; then echo "ok   $n"; else echo "FAIL $n"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 8; fails=$((fails+1)); fi; }
says() { grep -qE -- "$1" "$T/out"; }
quiet() { ! grep -qE -- "$1" "$T/out"; }

mkdir -p "$T/bin" "$T/fake"
export FAKE="$T/fake"
cat > "$T/bin/gh" <<'SH'
#!/bin/sh
# gh api -X GET /repos/OWNER/NAME/commits -f since=... [-f path=P] -f per_page=100
# answers $FAKE/OWNER_NAME (or OWNER_NAME@P), an empty page without one.
echo "$*" >> "$FAKE/gh-calls"
name=$(printf '%s' "$4" | sed -e 's|^/repos/||' -e 's|/commits$||' -e 's|/|_|g')
for a; do case "$a" in path=*) name="$name@${a#path=}" ;; esac; done
[ -e "$FAKE/fail" ] && exit 1
cat "$FAKE/$name" 2>/dev/null || echo '[]'
SH
cat > "$T/bin/curl" <<'SH'
#!/bin/sh
echo "$*" >> "$FAKE/curl-calls"
cat "$FAKE/gitlab" 2>/dev/null || echo '[]'
SH
# commits FILE LOGIN... : a page with one commit per author login.
commits() {
  local f="$1"; shift
  python3 -c 'import json, sys
print(json.dumps([{"sha": "%040x" % i, "author": {"login": a},
  "commit": {"author": {"name": a, "date": "2026-11-%02dT10:00:00Z" % (i + 1)}, "message": "change %d\n\nbody" % i}}
  for i, a in enumerate(sys.argv[1:])]))' "$@" > "$FAKE/$f"
}
chmod +x "$T/bin/gh" "$T/bin/curl"
run() { RC=0; CHECK_UPSTREAMS_DOC="$T/doc.md" PATH="$T/bin:/usr/bin:/bin" bash "$CU" "$@" > "$T/out" 2>&1 || RC=$?; }

cat > "$T/doc.md" <<'MD'
# Upstreams

| Upstream | Role | Last reviewed |
| --- | --- | --- |
| base | ours since 2026-10-11, was something else until 2026-12-31 | 2026-10-03 |
| kernel | signing | 2026-09-01 |

## Review log

### 2026-10-03

Written on 2026-10-20, about a release of 2026-10-28.
MD

run --last-reviewed
check "the date comes from the last column (rc $RC)" [ "$RC" = 0 ]
check "...the newest one there" [ "$(cat "$T/out")" = "2026-10-03" ]
check "...and --last-reviewed asks the network nothing" [ ! -e "$FAKE/gh-calls" ]

sed -i 's/| 2026-09-01 |$/| 2026-11-10 |   /' "$T/doc.md"
run --last-reviewed
check "a row reviewed later moves it, trailing blanks or not" [ "$(cat "$T/out")" = "2026-11-10" ]

mapfile -t ubot < <(yes 'ubot-7274[bot]' | head -n 96)
commits ublue-os_main "${ubot[@]}" 'renovate[bot]' 'dependabot[bot]' alice bob
commits ublue-os_bazzite carol carol carol carol carol carol carol
commits ublue-os_bluefin 'renovate[bot]' 'github-actions[bot]'
run
check "a full run ends well (rc $RC)" [ "$RC" = 0 ]
check "...counting from that date" grep -q -- '-f since=2026-11-10T00:00:00Z -f per_page=100' "$FAKE/gh-calls"
check "...a full page is a lower bound, people and bots apart, and asks for a review" says '^  main +ublue-os/main +2\+ new commit\(s\), 98\+ by bots'
check "...a smaller count is the count" says '^  bazzite +ublue-os/bazzite +7 new commit\(s\), 0 by bots'
check "...bots alone ask for no review" says '^  bluefin +ublue-os/bluefin +0 commit\(s\) by people, 2 by bots \(no review needed\)$'
check "...an upstream that did not move asks for nothing" says '^  chunkah +coreos/chunkah +0 commit\(s\) \(no review needed\)'
check "...GitLab is asked too" grep -q 'rakuos%2Fimages%2Frakuos-base' "$FAKE/curl-calls"
check "...the archived rechunk is not asked" quiet 'hhd-dev/rechunk'
check "...nothing new in the base's build files" says '^ublue-os/main: nothing new in build_files/ or packages.json\.$'

python3 -c 'import json; print(json.dumps([{"author_name": "renovate-bot"}, {"author_name": "Renovate Bot"}, {"author_name": "Tulip"}]))' > "$FAKE/gitlab"
run
check "GitLab authors are judged the same way" says '^  rakuos-base +rakuos/images/rakuos-base +1 new commit\(s\), 2 by bots'
rm -f "$FAKE/gitlab"

rm -f "$FAKE"/ublue-os_*
commits ublue-os_main@build_files kinoite-fan 'ubot-7274[bot]'
commits ublue-os_main@packages.json kinoite-fan
run
check "base build files: both paths asked" bash -c "grep -q 'path=build_files' '$FAKE/gh-calls' && grep -q 'path=packages.json' '$FAKE/gh-calls'"
check "...a commit to both is listed once, bots too, oldest first" \
  bash -c "sed -n '/^ublue-os\/main: 2 new commit(s) to build_files\/ or packages.json/,\$p' '$T/out' | sed -n '2,3p' | tr -s ' ' > '$T/list'
    printf ' %s 2026-11-01 kinoite-fan: change 0\n %s 2026-11-02 ubot-7274[bot]: change 1\n' 000000000 000000000 | diff - '$T/list'"
check "...and it asks for a review on its own" says 'new commit\(s\)'

rm -f "$FAKE"/ublue-os_*
: > "$FAKE/fail"
run
check "gh failing: the counts say so, the run still ends (rc $RC)" bash -c "[ '$RC' = 0 ] && grep -qE '^  main +ublue-os/main +\? commit\(s\) \(could not ask\)' '$T/out'"
check "...and so does the base's list" says '^ublue-os/main: could not list the commits'
rm -f "$FAKE/fail"

run
check "nothing moved: nothing to do" says '^No new activity; nothing to do\.$'
check "...and no line the workflow would take for activity" quiet 'new commit\(s\)'

printf '# Upstreams\n\nReviewed on 2026-10-03, in words only.\n' > "$T/doc.md"
run --last-reviewed
check "a document with no date in the column stops the run (rc $RC)" [ "$RC" != 0 ]
check "...and says why" says "no 'Last reviewed' date found"

real=$(CHECK_UPSTREAMS_DOC="$ROOT/docs/upstream-inspirations.md" bash "$CU" --last-reviewed)
check "the real document has a last review ($real)" grep -qE '^202[0-9]-[0-9]{2}-[0-9]{2}$' <<<"$real"
newest_row=$(grep -E '^\| \[' "$ROOT/docs/upstream-inspirations.md" | grep -oE '202[0-9]-[0-9]{2}-[0-9]{2} \|$' | grep -oE '^[0-9-]+' | sort | tail -1)
check "...the newest of its table rows" [ "$real" = "$newest_row" ]

if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
