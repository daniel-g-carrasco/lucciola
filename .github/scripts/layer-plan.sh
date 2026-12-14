# shellcheck shell=bash
# Reading the table of `dnf5 install --assumeno`, for layer-resolve.sh and
# tests/layer-resolve.test.sh. layer-resolve.sh runs in the image's
# container, where this repository is not: it hands these functions to the
# container's bash in front of its own script.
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
