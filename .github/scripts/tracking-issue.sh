#!/usr/bin/env bash
# One issue per condition, opened, kept current and closed by the pipeline.
#
#   tracking-issue.sh open  <title> <body file> [<label>]
#   tracking-issue.sh close <title> <comment>
#   env: GH_TOKEN, GH_REPO
#
# open:  no open issue with this title: it is created. There is one: its
#        text becomes the new body, and a comment says so only when the
#        report changed (links to runs aside), so an unchanged condition
#        does not write to everyone watching at every build ("Security
#        baseline drift" had thirty-one comments, most of them the same,
#        on 2026-12-25). With a label, the workflow's other open issues with
#        that label are closed as superseded: a monthly report holds
#        everything the last one did. Prints new, changed or same.
# close: the condition is over: the issue is closed with the comment.
#        Without an open one, nothing. Prints closed or none.
#
# Only issues opened by GitHub Actions count: anyone can open an issue with
# one of these titles on a public repository. The author is filtered here and
# not with gh's --app: without a label or a search gh takes another road, asks
# GitHub for the issues of a user called "app/github-actions", and gets none
# (gh 2.108.0, tried on 2026-12-26). No user name can hold a slash.
set -euo pipefail
what="${1:?usage: tracking-issue.sh open|close <title> ...}" title="${2:?title}" text="${3:?body file or comment}" label="${4:-}"

ours() {  # ours [gh options]: number and title of the workflow's open issues
  gh issue list --state open --limit 200 --json number,title,author "$@" \
    --jq '.[] | select(.author.is_bot and .author.login == "app/github-actions") | "\(.number)\t\(.title)"'
}
number() { awk -F'\t' -v t="$title" '$2 == t { print $1; exit }'; }

listed="$(ours)"
num="$(number <<<"$listed")"
case "$what" in
  open)
    # What changed, not which run saw it, nor on which day.
    print="$({ grep -v '/actions/runs/' "$text" || true; } | sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2}//g' | sha256sum | cut -c1-16)"
    mark="<!-- report $print -->"
    body="$(mktemp)"; trap 'rm -f "$body"' EXIT
    # GitHub refuses a body over 65536 characters: whole lines up to 60000
    # bytes, and the cut is said first, where no open code block hides it.
    if (( $(wc -c < "$text") > 60000 )); then
      { printf '**Shortened:** the whole report is in the run.\n\n'; cut="$(head -c 60000 "$text" | iconv -c -f utf-8 -t utf-8 || true)"; printf '%s\n' "${cut%$'\n'*}"; } > "$body"
    else
      cat "$text" > "$body"
    fi
    printf '\n\n%s\n' "$mark" >> "$body"
    if [[ -z "$num" ]]; then
      num="$(gh issue create --title "$title" --body-file "$body" ${label:+--label "$label"} | grep -oE '[0-9]+$')"
      state=new
    else
      old="$(gh issue view "$num" --json body --jq .body)"
      gh issue edit "$num" --body-file "$body" > /dev/null
      state=same
      if [[ "$old" != *"$mark"* ]]; then
        gh issue comment "$num" --body "The report changed: the description above is the current one." > /dev/null
        state=changed
      fi
    fi
    if [[ -n "$label" ]]; then
      while IFS=$'\t' read -r other _; do
        [[ -n "$other" && "$other" != "$num" ]] || continue
        gh issue close "$other" --comment "Superseded by #$num, which holds everything still open here." > /dev/null
      done < <(ours --label "$label")
    fi
    echo "$state" ;;
  close)
    if [[ -z "$num" ]]; then echo none; exit 0; fi
    gh issue close "$num" --comment "$text" > /dev/null
    echo closed ;;
  *) echo "usage: tracking-issue.sh open|close <title> ..." >&2; exit 64 ;;
esac
