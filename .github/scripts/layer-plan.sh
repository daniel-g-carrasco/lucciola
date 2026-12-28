# shellcheck shell=bash
# Reading the table of `dnf5 install --assumeno` and judging it, for
# layer-resolve.sh and tests/layer-resolve.test.sh. layer-resolve.sh runs
# in the image's container, where this repository is not: it hands these
# functions to the container's bash in front of its own script.
#
# A row is " <name> <arch> <epoch:version-release> <repository> <size>".

# The rows of a plan (stdin) that dnf would install: the table up to
# "Skipping packages with broken dependencies", since the newer builds dnf
# passed over for the locked ones are not installed.
plan_rows() {
  sed '/^Skipping packages/,$d' | grep -E '^ [^ ]+ +(x86_64|i686|noarch) +[^ ]+ +[^ ]+ ' || true
}

# plan_missing REQUEST...: the requests no row (stdin) installs, one per
# line. A request is a list line: name.arch (vkBasalt.i686) wants the row
# of that name and architecture; a plain name wants a row of that name
# which no name.arch request claims. dnf reads a plain name as "any build
# of it": asked for libFAudio and libFAudio.i686 it installs the i686 build
# and nothing else (2026-12-14), and that is one request left out.
plan_missing() {
  awk -v list="$*" '
    BEGIN { n = split(list, want, " "); for (i = 1; i <= n; i++) asked[want[i]] = 1 }
    { na = $1 "." $2; if (na in asked) got[na] = 1; else if ($1 in asked) got[$1] = 1 }
    END { for (i = 1; i <= n; i++) if (!(want[i] in got)) print want[i] }'
}

# plan_skew INSTALLED: the i686 rows (stdin) at a version other than their
# x86_64 twin, "<name> (<version>, image|layer <twin version>)" per line.
# INSTALLED lists the image's packages, "<name> <arch>
# <epoch:version-release>" per line. The twin is the image's package; for a
# library the image does not carry (vkBasalt, libFAudio: both builds come
# with the layer) it is the x86_64 row of the same plan.
plan_skew() {
  awk '
    FILENAME == ARGV[1] { if ($2 == "x86_64") { twin[$1] = $3; from[$1] = "image" }; next }
    $2 == "x86_64" && !($1 in twin) { twin[$1] = $3; from[$1] = "layer" }
    $2 == "i686" { name[++n] = $1; evr[n] = $3 }
    END {
      for (i = 1; i <= n; i++)
        if ((name[i] in twin) && twin[name[i]] != evr[i])
          printf "%s (%s, %s %s)\n", name[i], evr[i], from[name[i]], twin[name[i]]
    }' "$1" -
}

# plan_verdict MARK INSTALLED REQUEST...: the verdict on a transaction dnf
# resolved (its output on stdin), for the REQUESTs of a layer's list.
# Prints what the log needs and, last, "MARK: PASS (...)" or "MARK: FAIL
# ..."; returns 0 when rpm-ostree can layer the transaction as it is, 1
# when it cannot:
#   - installs only: an upgrade, downgrade, replacement or removal of an
#     image package is something rpm-ostree cannot do while layering;
#   - every request lands, or is already in the image (rpm says): dnf lists
#     what it passes over under "Skipping", and a run that drops a request
#     is not the transaction the recipe asks for;
#   - no i686 package off its x86_64 twin's version (plan_skew), the
#     image's twin or the layer's: rpm-ostree accepts the pair only when
#     the files the two share are identical, and with two versions the
#     install can stop at "File exists" after a depsolve that passed. Until
#     2026-12-14 the pairs were named and the verdict stayed PASS. An i686
#     package with no x86_64 build anywhere has no twin to be off.
plan_verdict() {
  local mark="$1" installed="$2" out bad rows skewed p n n686 size
  local -a dropped=() skew=()
  shift 2
  out="$(cat)"
  # Without the image's inventory every i686 row would lack an image twin
  # and the skew check would pass on the layer's rows alone.
  if [[ ! -s "$installed" ]]; then
    echo "$mark: FAIL the package inventory of the image ($installed) is missing or empty: no verdict on the i686 twins"
    return 1
  fi
  bad="$(grep -E '^ ?(Upgrading|Downgrading|Replacing|Reinstalling|Removing)' <<<"$out" || true)"
  if [[ -n "$bad" ]]; then
    tail -n 60 <<<"$out"
    echo "$mark: FAIL the layer would change image packages: $(tr -s ' \n' ' ' <<<"$bad")"
    return 1
  fi
  rows="$(plan_rows <<<"$out")"
  while read -r p; do
    [[ -n "$p" ]] || continue
    rpm -q "$p" >/dev/null 2>&1 && continue
    rpm -q --whatprovides "$p" >/dev/null 2>&1 && continue
    dropped+=("$p")
  done < <(plan_missing "$@" <<<"$rows")
  if (( ${#dropped[@]} )); then
    tail -n 60 <<<"$out"
    echo "$mark: FAIL dnf would leave out ${dropped[*]}: not installable against this image"
    return 1
  fi
  n="$(grep -c . <<<"$rows" || true)"
  n686="$(awk '$2 == "i686"' <<<"$rows" | grep -c . || true)"
  if ! skewed="$(plan_skew "$installed" <<<"$rows")"; then
    echo "$mark: FAIL the i686 twins could not be compared (awk on $installed failed)"
    return 1
  fi
  [[ -z "$skewed" ]] || mapfile -t skew <<<"$skewed"
  size="$(grep -E '^Total size of inbound packages' <<<"$out" | sed -E 's/^Total size of inbound packages is ([^.]+)\..*/\1/' || true)"
  sed -n '/^Transaction Summary/,$p' <<<"$out" | head -n 8
  if (( ${#skew[@]} )); then
    echo "i686 packages at a version other than their x86_64 twin (${#skew[@]}):"
    printf '  %s\n' "${skew[@]}"
    echo "$mark: FAIL ${#skew[@]} i686 package(s) off their twin version (rpm-ostree may refuse the pair): $(printf '%s; ' "${skew[@]}" | sed 's/; $//')"
    return 1
  fi
  echo "$mark: PASS ($# requested, $n packages to install, $n686 of them i686, none off its twin version, ${size:-download size unknown})"
}
