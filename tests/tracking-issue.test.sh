#!/usr/bin/env bash
# The issues the pipeline keeps (.github/scripts/tracking-issue.sh and
# blocked-run.sh), on a fake gh with its own store of issues: one issue per
# condition; an unchanged report writes no comment, a changed one does; the
# end of the condition closes it; an issue with the same title opened by
# someone else is never touched; a new monthly review closes the last one.
# A blocked build opens its issue at the second failure in a row, names the
# step and the errors, does not repeat itself, and is closed by a build that
# passes. Then the wiring in the workflows.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
S="$ROOT/.github/scripts"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; python3 -m json.tool "$T/store" | sed 's/^/     /'; fails=$((fails+1)); fi
}

mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'PY'
#!/usr/bin/env python3
"""gh over a JSON file: the calls the two scripts make, and no others."""
import json, os, subprocess, sys
path = os.environ["STORE"]
store = json.load(open(path))
a = sys.argv[1:]
def opt(name, default=None):
    return a[a.index(name) + 1] if name in a else default
def show(data):
    q = opt("--jq")
    out = subprocess.run(["jq", "-r", q], input=json.dumps(data), text=True, capture_output=True, check=True).stdout
    sys.stdout.write(out)
issues = store["issues"]
if a[:2] == ["issue", "list"]:
    assert opt("--state") == "open"
    # As gh 2.108.0 does: --app finds nothing without a label or a search.
    if "--app" in a and "--label" not in a and "--search" not in a:
        issues = []
    app = opt("--app") and "app/" + opt("--app")
    show([i for i in issues if i["state"] == "open"
          and (app is None or i["author"]["login"] == app)
          and (opt("--label") is None or opt("--label") in i["labels"])])
elif a[:2] == ["issue", "create"]:
    n = max([i["number"] for i in issues], default=0) + 1
    issues.append({"number": n, "title": opt("--title"), "state": "open",
                   "author": {"login": "app/github-actions", "is_bot": True},
                   "labels": [opt("--label")] if opt("--label") else [], "comments": [],
                   "body": open(opt("--body-file")).read().rstrip("\n")})
    print(f"https://github.com/o/r/issues/{n}")
elif a[0] == "issue":
    i = next(i for i in issues if i["number"] == int(a[2]))
    if a[1] == "view": show(i)
    elif a[1] == "edit": i["body"] = open(opt("--body-file")).read().rstrip("\n")
    elif a[1] == "comment": i["comments"].append(opt("--body"))
    elif a[1] == "close": i["state"] = "closed"; i["comments"].append(opt("--comment"))
    else: sys.exit(f"fake gh: {a}")
elif a[:2] == ["run", "list"]:
    show(store["runs"])
elif a[0] == "api" and "/jobs" in a[1]:
    show({"jobs": store["jobs"]})
elif a[0] == "api" and "/annotations" in a[1]:
    show(store["annotations"])
else:
    sys.exit(f"fake gh: {a}")
json.dump(store, open(path, "w"))
PY
chmod +x "$T/bin/gh"
export STORE="$T/store" PATH="$T/bin:$PATH" GH_REPO=o/r GH_TOKEN=x
reset() { echo '{"issues": [], "runs": [], "jobs": [], "annotations": []}' > "$STORE"; }
put() { jq "$1" "$STORE" > "$T/next" && mv "$T/next" "$STORE"; }  # put <jq update>
is() { [ "$(jq -r "$1" "$STORE")" = "$2" ]; }                      # is <jq query> <value>
issue() { "$S/tracking-issue.sh" "$@"; }

reset
printf 'Built by https://github.com/o/r/actions/runs/1\n+ one.service\n' > "$T/body"
check "no issue yet: it is opened"                           [ "$(issue open Drift "$T/body")" = new ]
check "...with the report"                                    is '.issues[0].body | contains("+ one.service")' true
printf 'Built by https://github.com/o/r/actions/runs/2\n+ one.service\n' > "$T/body"
check "the same report from another run: same"               [ "$(issue open Drift "$T/body")" = same ]
check "...no second issue, no comment"                        is '[(.issues|length), (.issues[0].comments|length)] | join(" ")' "1 0"
check "...and the text points at the last run"                is '.issues[0].body | contains("runs/2")' true
printf 'Built by https://github.com/o/r/actions/runs/3\n+ two.service\n' > "$T/body"
check "another report: changed"                              [ "$(issue open Drift "$T/body")" = changed ]
check "...one comment, the new text"                          is '[(.issues[0].comments|length), (.issues[0].body|contains("two.service"))] | join(" ")' "1 true"
echo 'add the line x 2026-12-24 why' > "$T/body"; issue open Drift "$T/body" > /dev/null
echo 'add the line x 2026-12-25 why' > "$T/body"
check "only the date moved: same"                            [ "$(issue open Drift "$T/body")" = same ]
check "the condition is over: closed"                        [ "$(issue close Drift 'matches again')" = closed ]
check "...with the reason"                                    is '[.issues[0].state, .issues[0].comments[-1]] | join(" ")' "closed matches again"
check "nothing to close: none"                               [ "$(issue close Drift again)" = none ]

reset; put '.issues = [{number: 5, title: "Drift", state: "open", author: {login: "someone", is_bot: false}, labels: [], comments: [], body: "x"}]'
check "someone else's issue with the title is not ours"      [ "$(issue open Drift "$T/body")" = new ]
check "...nor closed as ours"                                 bash -c "'$S/tracking-issue.sh' close Drift over > /dev/null && [ \"\$(jq -r '.issues[0].state' '$STORE')\" = open ]"
check "...nor written to"                                     is '.issues[0] | [.body, (.comments|length)] | join(" ")' "x 0"

reset; put '.issues = [{number: 5, title: "Drift of the clock", state: "open", author: {login: "app/github-actions", is_bot: true}, labels: [], comments: [], body: "x"}]'
check "a title that only starts the same is another issue"   [ "$(issue open Drift "$T/body")" = new ]
reset; python3 -c 'print("+ a line of the report, long enough to fill it\n" * 3000, end="")' > "$T/long"
issue open Drift "$T/long" > /dev/null
check "a report too long for GitHub is cut, and says so"     is '.issues[0].body | [(length < 65536), startswith("**Shortened:**"), contains("<!-- report ")] | all' true
printf 'x%.0s' {1..70000} > "$T/one-line"; issue open Line "$T/one-line" > /dev/null
check "...one endless line too, and not to nothing"         is '.issues[-1].body | [(length < 65536), (length > 50000)] | all' true
check "...the same one again is still the same"              [ "$(issue open Drift "$T/long")" = same ]

reset
issue open "Review (2026-11)" "$T/body" review > /dev/null; issue open "Other" "$T/body" > /dev/null
check "this month's review closes the last one"              bash -c "'$S/tracking-issue.sh' open 'Review (2026-12)' '$T/body' review > /dev/null && [ \"\$(jq -r '[.issues[].state] | join(\" \")' '$STORE')\" = 'closed open open' ]"
check "...pointing at the new one"                            is '.issues[0].comments[-1] | contains("Superseded by #3")' true

# --- a blocked build -----------------------------------------------------------
blocked() { RESULT="$1" RUN_ID="$2" JOB=Build "$S/blocked-run.sh" build.yml "Image build blocked" "${3:-2}" > "$T/out" 2>&1; }
jobs() { put '.jobs = [{id: 77, name: "Build", conclusion: "failure", steps: [{name: "Checkout", conclusion: "success"}, {name: "Package guard", conclusion: "failure"}]}]
  | .annotations = [{annotation_level: "failure", message: "Process completed with exit code 1."}, {annotation_level: "warning", message: "a warning"}, {annotation_level: "failure", message: "perl-AutoLoader left the image\n````\n# not a title"}]'; }
reset; jobs
put '.runs = [{databaseId: 1, conclusion: "success", createdAt: "2026-12-22T01:00:00Z"}]'
blocked failure 2
check "one failed build opens nothing"                       is '.issues | length' 0
put '.runs = [{databaseId: 3, conclusion: "cancelled", createdAt: "2026-12-23T12:00:00Z"}, {databaseId: 2, conclusion: "failure", createdAt: "2026-12-23T10:00:00Z"}] + .runs'
blocked failure 4
check "the second in a row does, a cancelled one between"    is '.issues[0].title' "Image build blocked"
for says in "Stops at:** Package guard" "perl-AutoLoader left the image" "2 in a row since 2026-12-23" "actions/runs/2)" "actions/runs/4)"; do
  check "...it says: $says"                                   is ".issues[0].body | contains(\"$says\")" true
done
check "...the error cannot close the block it is quoted in"   is '[.issues[0].body | scan("````")] | length' 2
check "...not the noise around the error"                     is '.issues[0].body | (contains("exit code") or contains("a warning"))' false
put '.runs = [{databaseId: 4, conclusion: "failure", createdAt: "2026-12-23T18:00:00Z"}] + .runs'
blocked failure 5
check "the third for the same reason writes no comment"      is '[(.issues|length), (.issues[0].comments|length)] | join(" ")' "1 0"
check "...and counts"                                         is '.issues[0].body | contains("3 in a row since 2026-12-23")' true
blocked skipped 6
check "a skipped build says nothing"                         is '.issues[0] | [.state, (.body | contains("runs/6"))] | join(" ")' "open false"
blocked success 7
check "a build that passes closes it"                        is '.issues[0].state' closed
reset; jobs
put '.runs = [{databaseId: 8, conclusion: "success", createdAt: "2026-12-24T10:00:00Z"}, {databaseId: 7, conclusion: "failure", createdAt: "2026-12-24T08:00:00Z"}, {databaseId: 6, conclusion: "failure", createdAt: "2026-12-24T06:00:00Z"}]'
blocked failure 9
check "failures before the last success do not count"        is '.issues | length' 0
reset; put '.jobs = [{id: 77, name: "Build", conclusion: "cancelled", steps: [{name: "Checkout", conclusion: "success"}, {name: "Chunk the image", conclusion: "cancelled"}]}]'
blocked cancelled 9
check "a build stopped by its time limit opens it at once"   is '.issues[0].body | contains("Stops at:** Chunk the image")' true
reset; RETRY=true blocked cancelled 9
check "...unless the automatic retry is about to run it"     is '.issues | length' 0
reset; put '.runs = []'
blocked failure 9 1
check "opened at the first failure when asked"               is '.issues | length' 1
check "...even when GitHub does not say which step"          is '.issues[0].body | contains("unknown: see the run")' true

# --- the wiring ------------------------------------------------------------------
python3 - "$ROOT" > "$T/wiring" 2>&1 <<'PY' && RC=0 || RC=$?
import sys, yaml
root = sys.argv[1]
bad = []
def jobs(f): return yaml.safe_load(open(f"{root}/.github/workflows/{f}"))["jobs"]
MAIN = "github.ref == 'refs/heads/main'"
IF = {
    ("build.yml", "blocked"): f"!cancelled() && {MAIN} && !inputs.base_image",
    ("build.yml", "security_drift"): f"!cancelled() && {MAIN} && !inputs.base_image && needs.build_push.result == 'success'",
    ("smoke-boot.yml", "blocked"): f"!cancelled() && needs.smoke_boot.result != 'skipped' && {MAIN}"
                                   " && (github.event_name != 'workflow_dispatch' || inputs.promote)",
}
for (f, name), want in IF.items():
    j = jobs(f)[name]
    # A trial, a test run, a cancelled or skipped run says nothing; and a
    # report that fails must not turn a good image's run red.
    if j.get("if") != "${{ " + want + " }}":
        bad.append(f"{f}: {name} runs if {j.get('if')}")
    if j.get("continue-on-error") is not True:
        bad.append(f"{f}: {name} can fail the run, and with it the promotion")
    if j.get("permissions", {}).get("issues") != "write":
        bad.append(f"{f}: {name} cannot write the issue")
drift = {s.get("name"): s.get("if") for s in jobs("build.yml")["security_drift"]["steps"]}
if drift.get("Open or update the drift issue") != "needs.build_push.outputs.security_drift == 'true'" \
        or drift.get("Close the drift issue") != "needs.build_push.outputs.security_drift == 'false'":
    bad.append(f"build.yml: the drift issue is opened and closed on {drift}")
for f, watched, last, least in (("build.yml", "build_push", "sign", 2), ("smoke-boot.yml", "smoke_boot", "smoke_boot", 1)):
    js = jobs(f); b = js.get("blocked", {})
    run = " ".join(s.get("run") or "" for s in b.get("steps", []))
    env = next((s["env"] for s in b.get("steps", []) if s.get("env")), {})
    if f"blocked-run.sh {f} " not in run or not run.endswith(f'blocked" {least}'):
        bad.append(f"{f}: no job reports a run blocked {least} time(s)")
    both = watched != last
    if b.get("needs") != ([watched, last] if both else watched):
        bad.append(f"{f}: the report must follow {watched} and {last}")
    # The first job that did not succeed is the one reported.
    pick = f"needs.{watched}.result != 'success' && %s || %s"
    want = {"RESULT": pick % (f"needs.{watched}.result", f"needs.{last}.result") if both else f"needs.{watched}.result",
            "JOB": pick % tuple(f"'{js[j]['name']}'" for j in (watched, last)) if both else None}
    want = {"RESULT": "${{ " + want["RESULT"] + " }}", "JOB": "${{ " + want["JOB"] + " }}" if both else js[watched]["name"]}
    want["RETRY"] = "${{ github.run_attempt == 1 && github.event_name != 'workflow_dispatch' }}" if both else None
    for key, value in want.items():
        if env.get(key) != value:
            bad.append(f"{f}: {key} is {env.get(key)!r}, not {value!r}")
for f in ("build.yml", "smoke-boot.yml", "security-review.yml", "check-upstreams.yml"):
    text = open(f"{root}/.github/workflows/{f}").read()
    if "gh issue create" in text or "gh issue comment" in text:
        bad.append(f"{f}: issues go through tracking-issue.sh")
    if "tracking-issue.sh" not in text and "blocked-run.sh" not in text:
        bad.append(f"{f}: does not use tracking-issue.sh")
print("\n".join(bad) or "wiring OK"); sys.exit(1 if bad else 0)
PY
cat "$T/wiring"; check "the workflows use them" [ "$RC" = 0 ]

if (( fails )); then echo "$fails tracking-issue case(s) failed"; exit 1; fi
echo "all tracking-issue cases passed"
