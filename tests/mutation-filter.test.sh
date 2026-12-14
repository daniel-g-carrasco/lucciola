#!/usr/bin/env bash
# mutation.yml runs the mutants on pull requests that touch a guard: its
# `paths` filter must cover every file a mutant of tests/mutants breaks,
# and the test each mutant runs. Until 2026-12-14 the filter listed seven
# places and twenty-one mutated files were outside them (the game-devices
# step, the gaming list, the layers' preset): a pull request that changed
# only one of those ran no mutant, and a guard broken there waited for
# Monday's run.
#   - the matcher, on patterns written here;
#   - the tree: every `file =` and every test named in `must_fail =` of
#     tests/mutants/*.toml matches a path of the filter.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORKFLOW="$ROOT/.github/workflows/mutation.yml"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 30 || true; fails=$((fails+1)); fi
}

# The filter: the list under `paths:` of the workflow's pull_request trigger.
filter() { awk '/^  pull_request:/ {pr = 1; next} pr && /^    paths:/ {on = 1; next} on && /^      - / {gsub(/^      - |\x27|"/, ""); print; next} on {exit}' "$1"; }
# covered PATH: does a pattern on stdin match it? As GitHub reads the two
# shapes the filter uses: a file's own path, and folder/** for all below.
covered() {
  local path="$1" pattern
  while read -r pattern; do
    case "$pattern" in
      */\*\*) [[ "$path" == "${pattern%\*\*}"* ]] && return 0 ;;
      *[\*\?\[]*) echo "pattern $pattern: only a path or folder/** is understood here" >&2; return 2 ;;
      *) [[ "$path" == "$pattern" ]] && return 0 ;;
    esac
  done
  return 1
}
check "the matcher: a file under folder/**"       covered build_files/65-game-devices/install.sh <<<'build_files/65-game-devices/**'
check "the matcher: a file by its own path"       covered build_files/00-common.sh <<<'build_files/00-common.sh'
not_covered() { ! covered "$1"; }
check "the matcher: a folder with the same start is not under folder/**" not_covered build_files/65-game-devices-old/x <<<'build_files/65-game-devices/**'
check "the matcher: another file is not a file's path"                     not_covered build_files/00-common.sh.bak <<<'build_files/00-common.sh'

filter "$WORKFLOW" > "$T/filter"
check "mutation.yml has a pull request path filter" [ -s "$T/filter" ]
{
  grep -h '^file = ' "$ROOT"/tests/mutants/*.toml | sed -E 's/^file = "(.*)"$/\1/'
  grep -h '^must_fail = ' "$ROOT"/tests/mutants/*.toml | grep -oE '(tests|\.github/scripts)/[A-Za-z0-9._/-]+'
} | LC_ALL=C sort -u > "$T/needed"
check "the mutants name files and tests to cover" [ "$(wc -l < "$T/needed")" -gt 20 ]
: > "$T/out"
while read -r f; do
  covered "$f" < "$T/filter" || echo "$f: a mutant breaks or runs it, and no path of mutation.yml's filter covers it" >> "$T/out"
done < "$T/needed"
check "every file a mutant breaks, and every test it runs, is in the filter" [ ! -s "$T/out" ]
for f in build_files/65-game-devices/game-devices-udev.sh build_files/60-ujust-services/gaming-native-packages.txt \
         build_files/system_files/usr/lib/systemd/system-preset/50-lucciola-layers.preset; do
  check "  $f among them" covered "$f" < "$T/filter"
done

[ "$fails" = 0 ] && echo "mutation-filter: all checks passed" || { echo "mutation-filter: $fails check(s) failed"; exit 1; }
