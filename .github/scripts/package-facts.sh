#!/usr/bin/env bash
# What the package-removal guard needs to know about packages that left the
# image, read from the image that still has them. Runs inside that image:
#
#   podman run --rm -v "$PWD/.github/scripts/package-facts.sh:/facts.sh:ro" \
#     --entrypoint /usr/bin/bash IMAGE /facts.sh PACKAGE... > facts.tsv
#
# One fact per line, tab-separated:
#   <package> file <permissions> <path>     every file and directory it owns
#   <package> required-by <package>         an installed package that needs
#                                           something it provides
set -euo pipefail
for pkg in "$@"; do
  rpm -q "$pkg" > /dev/null 2>&1 || continue
  rpm -q --qf '[%{=NAME}\tfile\t%{FILEMODES:perms}\t%{FILENAMES}\n]' "$pkg"
  # "no package requires ..." has spaces, a package name has none.
  { rpm -q --qf '[%{PROVIDENAME}\n]' "$pkg" | sort -u \
      | xargs -r -d '\n' rpm -q --whatrequires --qf '%{NAME}\n' 2> /dev/null || true; } \
    | { grep -v ' ' || true; } | { grep -vxF -- "$pkg" || true; } | sort -u \
    | while IFS= read -r by; do printf '%s\trequired-by\t%s\n' "$pkg" "$by"; done
done
