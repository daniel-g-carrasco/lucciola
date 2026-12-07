#!/usr/bin/env bash
# .github/scripts/compare-builds.py, the double-build comparison (register
# item E4, claim C13): two equal trees are the same, and each kind of
# difference a rebuild can bring is found and named: a file only in one
# build, other content, another mode, another modification time, another
# symlink target, another extended attribute. And build.yml runs it on the
# two builds when a double build is asked for.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CMP="$ROOT/.github/scripts/compare-builds.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() { local n="$1"; shift; if "$@"; then echo "ok   $n"; else echo "FAIL $n"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 12; fails=$((fails+1)); fi; }
says() { grep -qF -- "$1" "$T/out"; }

tree() {  # DIR: the same small tree every time
  mkdir -p "$1/usr/bin" "$1/etc" "$1/proc/self"
  printf 'binary\n' > "$1/usr/bin/tool"; chmod 0755 "$1/usr/bin/tool"
  printf 'conf\n' > "$1/etc/tool.conf"
  ln -s ../usr/bin/tool "$1/etc/tool-link"
  printf 'kernel\n' > "$1/proc/self/status"
  touch -h -d '2026-01-01 00:00:00' "$1/usr/bin/tool" "$1/etc/tool.conf" "$1/etc/tool-link" "$1/usr/bin" "$1/etc" "$1/usr"
}
run() { RC=0; python3 "$CMP" "$T/a" "$T/b" --summary "$T/summary" > "$T/out" 2>&1 || RC=$?; }
fresh() { rm -rf "$T/a" "$T/b" "$T/summary"; tree "$T/a"; tree "$T/b"; }

fresh; run
check "two equal trees: exit 0 ($RC)" [ "$RC" = 0 ]
check "...reported as the same" says 'The same: '
check "...into the step summary too" grep -qF 'The same: ' "$T/summary"
fresh; printf 'other\n' > "$T/b/proc/self/status"; run
check "/proc is not compared" [ "$RC" = 0 ]

fresh; printf 'new\n' > "$T/b/etc/extra"; touch -d '2026-01-01' "$T/b/etc"; run
check "a file only in the second build: exit 1" [ "$RC" = 1 ]
check "...named" says '`/etc/extra`'
check "...under its kind" says 'only in the second build: 1'

fresh; printf 'CONF\n' > "$T/b/etc/tool.conf"; touch -d '2026-01-01' "$T/b/etc/tool.conf"; run
check "other content, same size: found" says 'content: 1'

fresh; chmod 0700 "$T/b/usr/bin/tool"; run
check "another mode: found" says 'type, mode or owner: 1'

fresh; touch -d '2026-02-02' "$T/b/etc/tool.conf"; run
check "another modification time: found" says 'modification time: 1'
check "...and only that" bash -c '! grep -qF "content:" "$1"' _ "$T/out"

fresh; ln -sfn ../usr/bin/other "$T/b/etc/tool-link"; touch -h -d '2026-01-01' "$T/b/etc/tool-link"; run
check "another symlink target: found as content" says 'content: 1'

fresh
if setfattr -n user.c13 -v x "$T/b/etc/tool.conf" 2>/dev/null || python3 -c 'import os,sys; os.setxattr(sys.argv[1], "user.c13", b"x")' "$T/b/etc/tool.conf" 2>/dev/null; then
  run
  check "another extended attribute: found" says 'extended attributes: 1'
else
  echo "skip extended attributes: this file system takes no user xattrs"
fi

RC=0; python3 "$CMP" "$T/absent" "$T/a" > "$T/out" 2>&1 || RC=$?
check "a root that is not there: exit 2" [ "$RC" = 2 ]

# build.yml asks for it and runs it on the two builds.
W="$ROOT/.github/workflows/build.yml"
check "build.yml takes the double build as a dispatch input" grep -qE '^      double_build:$' "$W"
check "...the monthly security review dispatches it" grep -qF 'gh workflow run build.yml --ref main -f double_build=true' "$ROOT/.github/workflows/security-review.yml"
check "...builds the second image without the cache" grep -qE -- '--no-cache' "$W"
check "...and compares the two roots with this script" grep -qF '.github/scripts/compare-builds.py "$FIRST" "$SECOND"' "$W"

if (( fails )); then echo "$fails check(s) failed"; exit 1; fi
echo "all checks passed"
