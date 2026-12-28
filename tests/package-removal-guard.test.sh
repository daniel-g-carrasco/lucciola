#!/usr/bin/env bash
# The package-removal guard (.github/scripts/package-removal-guard.py) on
# package lists: identical lists pass; a package gone from the new image
# fails when enforced and is a warning otherwise; an expected, dated removal
# passes; a line past its window allows nothing and is a warning; a leftover
# dependency the base dropped is accepted without a line, anything with a
# command, a plugin, nobody requiring it or a mention in our sources is not;
# a line whose package is still there, or already gone from both images, is a
# note within the window; additions are reported; a malformed or future-dated
# line is an error whatever the mode; with the base's packages, a removal says
# whether the base dropped it and fills in the line; a package that stays
# under a different vendor fails unless a dated line names that vendor.
#
# Then the wiring: build.yml and the kernel reserve (build-fedora-kernel.yml)
# run compare-packages.sh on the built image before chunking, on every trusted
# build, the files it reads are where it says, and the base's list comes from
# the local storage, never from a new pull. Last, the two steps themselves, run
# with a fake podman: they enforce on candidate builds and on public reserves.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="$ROOT/.github/scripts/package-removal-guard.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out"; fails=$((fails+1)); fi
}
packages() {  # packages <name or name=vendor ...>, a _ in a vendor is a space
  local p v; for p in "$@"; do v="${p#"${p%%=*}"}"; v="${v#=}"; printf '%s\t%s\n' "${p%%=*}" "$(tr _ ' ' <<<"${v:-Fedora_Project}")"; done
}
lists() {  # lists <new packages> <published packages>
  # shellcheck disable=SC2086
  { packages $1 > "$T/new"; packages $2 > "$T/published"; }
}
expect() { printf '%s\n' "$@" > "$T/expected"; }
vendors() { printf '%s\n' "$@" > "$T/vendors"; }
vendors "# nothing"
guard() {  # guard <args...> ; sets RC, output in $T/out
  RC=0
  env -i PATH=/usr/bin:/bin python3 -I "$GUARD" --new "$T/new" --published "$T/published" --expected "$T/expected" \
    --expected-vendors "$T/vendors" --today 2026-10-20 --summary "$T/summary.md" "$@" > "$T/out" 2>&1 || RC=$?
}
says() { grep -q -- "$1" "$T/out"; }

lists "a b c" "a b c"; expect "# nothing"
guard --enforce
check "identical lists pass (rc $RC)"                                        [ "$RC" = 0 ]
check "...and say so in the summary"                                          says "0 added, 0 removed"

lists "a b" "a b nautilus"; expect "# nothing"
guard --enforce
check "an unexpected removal fails on a main build (rc $RC)"                 [ "$RC" = 1 ]
check "...naming the package and the line to add"                             says "nautilus 2026-10-20 <why>"
check "...with an ::error::"                                                  says "^::error::nautilus is in the published image"
check "...and the summary lists it as removed"                                grep -qx nautilus "$T/summary.md"
guard
check "the same, not enforced: passes with a warning (rc $RC)"               [ "$RC" = 0 ]
check "...an ::warning:: instead"                                             says "^::warning::nautilus is in the published image"

lists "a b" "a b nautilus"; expect "nautilus 2026-10-18 replaced by Files from Flathub"
guard --enforce
check "an expected, dated removal passes (rc $RC)"                           [ "$RC" = 0 ]
check "...and the summary says why"                                           says "removed as expected"

lists "a b" "a b nautilus"; expect "nautilus 2026-10-06 two weeks ago"
guard --enforce
check "a line on its fourteenth day still serves (rc $RC)"                  [ "$RC" = 0 ]
lists "a b" "a b nautilus"; expect "nautilus 2026-10-01 long ago"
guard --enforce
check "a line past the 14-day window allows nothing (rc $RC)"               [ "$RC" = 1 ]
check "...the package is an unexpected removal again"                         says "^::error::nautilus is in the published image"
check "...and the line is to be deleted"                                      says "^::warning::.*allows nothing any more, delete it"
guard --enforce --grace-days 30
check "...the window is a parameter (30 days: rc $RC)"                      [ "$RC" = 0 ]

lists "a b" "a b"; expect "nautilus 2026-10-01 long ago"
guard --enforce
check "a leftover line past the window does not hold back the image (rc $RC)" [ "$RC" = 0 ]
check "...and is a warning"                                                   says "^::warning::.*allows nothing any more, delete it"

lists "a b nautilus" "a b nautilus"; expect "nautilus 2026-10-18 soon"
guard --enforce
check "a listed package still in both images: a warning, not a failure (rc $RC)" [ "$RC" = 0 ]
check "...saying it is still in the image"                                    says "::warning::.*still in the image"

lists "a b" "a b"; expect "nautilus 2026-10-18 shipped"
guard --enforce
check "a listed package gone from both images: a note (rc $RC)"              [ "$RC" = 0 ]
check "...with the date to delete it by"                                      says "delete the line .* before 2026-11-01"

lists "a b new1 new2" "a b"; expect "# nothing"
guard --enforce
check "added packages are no failure (rc $RC)"                               [ "$RC" = 0 ]
check "...and are listed"                                                     bash -c "grep -qx new1 '$T/summary.md' && grep -qx new2 '$T/summary.md' && grep -q '2 added, 0 removed' '$T/summary.md'"

lists "a a b" "a b b"; expect "# nothing"
guard --enforce
check "duplicate names (multilib) are one package (rc $RC)"                  [ "$RC" = 0 ]
lists "a kmod-v4l2loopback-7.3.0-4.cachyos1.fc45.x86_64" "a kmod-v4l2loopback-7.3.0-cachyos1.fc45.x86_64"; expect "# nothing"
guard --enforce
check "a kernel module rebuilt for a new kernel is the same package (rc $RC)" [ "$RC" = 0 ]
check "...nothing added, nothing removed"                                     says "0 added, 0 removed"
lists "a" "a kmod-v4l2loopback-7.3.0-cachyos1.fc45.x86_64"; expect "# nothing"
guard --enforce
check "a kernel module gone for good still fails (rc $RC)"                   [ "$RC" = 1 ]
check "...by its module name"                                                 says "kmod-v4l2loopback 2026-10-20 <why>"
lists "a" "a kmod-v4l2loopback-7.3.0-cachyos1.fc45.x86_64"; expect "kmod-v4l2loopback 2026-10-18 the loopback camera left"
guard --enforce
check "...and is expected by its module name (rc $RC)"                       [ "$RC" = 0 ]

lists "a b" "a b nautilus kernel-tools"; expect "# nothing"
packages a b nautilus > "$T/base"
guard --enforce --base-packages "$T/base"
check "with the base's packages, unexpected removals still fail (rc $RC)"   [ "$RC" = 1 ]
check "...one the base does not have: not removed by this build"              says "kernel-tools is in the published image.*does not have it either"
check "...and its line comes with the reason"                                 says "'kernel-tools 2026-10-20 not in the base image'"
check "...one the base still has: this build removed it"                      says "nautilus is in the published image.*still has it: this build removed it"
check "...and its line still asks why"                                        says "'nautilus 2026-10-20 <why>'"
guard --enforce
check "without the base's packages, nothing is said about whose"            bash -c "! grep -q 'the base' '$T/out'"
lists "a" "a kmod-v4l2loopback-7.3.0-cachyos1.fc45.x86_64"; expect "# nothing"
packages a kmod-v4l2loopback-7.3.4-1.cachyos1.fc45.x86_64 > "$T/base"
guard --enforce --base-packages "$T/base"
check "...kernel modules in the base's list count by their module"           says "still has it: this build removed it"
lists "a" "a"; expect "# nothing"
guard --base-packages "$T/nope"
check "a base list that cannot be read is an error (rc $RC)"                 [ "$RC" = 2 ]

# --- a leftover dependency needs no line --------------------------------------
fact() { printf '%s\tfile\t%s\t%s\n' "$1" "$2" "$3"; }
needs() { printf '%s\trequired-by\t%s\n' "$1" "$2"; }
mkdir -p "$T/src/build_files"; echo 'dnf5 -y install podman' > "$T/src/build_files/install.sh"
packages a b > "$T/base"
leftover() {  # leftover <name> < facts: the name left the image and the base (never at the end of a pipe: RC would be lost)
  cat > "$T/facts"; lists "a b" "a b $1"
  guard --enforce --base-packages "$T/base" --facts "$T/facts" --sources "$T/src/build_files"
}
expect "# nothing"
autoloader() {
  fact perl-AutoLoader -rw-r--r-- /usr/share/perl5/AutoLoader.pm
  fact perl-AutoLoader -rw-r--r-- /usr/share/man/man3/AutoLoader.3pm.gz
  fact perl-AutoLoader -rw-r--r-- /usr/share/doc/perl-AutoLoader/README
}
leftover perl-AutoLoader < <(autoloader; needs perl-AutoLoader perl-Net-SSLeay)
check "a Perl module nothing needs any more is accepted (rc $RC)"            [ "$RC" = 0 ]
check "...and reported, with who required it"                                 says "^::notice::perl-AutoLoader: .*perl-Net-SSLeay required it"
check "...the summary lists it as removed"                                    grep -qx perl-AutoLoader "$T/summary.md"
leftover graphviz-libs < <(fact graphviz-libs lrwxrwxrwx /usr/lib64/libcgraph.so.8; fact graphviz-libs drwxr-xr-x /usr/share/doc/graphviz
  needs graphviz-libs ImageMagick-libs)
check "...and so is a library (rc $RC)"                                      [ "$RC" = 0 ]

leftover perl-AutoLoader < <(autoloader)
check "a module nobody required still needs its line (rc $RC)"               [ "$RC" = 1 ]
check "...and the reason is given"                                            says "Not accepted on its own: no package required it"
{ autoloader; needs perl-AutoLoader perl-Net-SSLeay; } > "$T/facts"
lists "a b" "a b perl-AutoLoader"
guard --enforce --facts "$T/facts" --sources "$T/src/build_files"
check "...one whose base is not known too (rc $RC)"                          [ "$RC" = 1 ]
packages a b perl-AutoLoader > "$T/base-has-it"
guard --enforce --base-packages "$T/base-has-it" --facts "$T/facts" --sources "$T/src/build_files"
check "...one this build removed too (rc $RC)"                               [ "$RC" = 1 ]
guard --enforce --base-packages "$T/base" --facts "$T/facts"
check "...one nobody looked for in the sources too (rc $RC)"                 [ "$RC" = 1 ]
guard --enforce --base-packages "$T/base" --sources "$T/src/build_files"
check "...one without facts too (rc $RC)"                                    [ "$RC" = 1 ]

for held in /usr/bin/toolbox /etc/profile.d/toolbox.sh /usr/lib/systemd/system/x.service \
            /usr/lib/udev/rules.d/60-x.rules /usr/lib64/gstreamer-1.0/libgstx.so \
            /usr/lib64/security/pam_x.so /usr/lib64/libnss_x.so.2 /usr/share/applications/x.desktop; do
  leftover x < <(fact x -rwxr-xr-x "$held"; needs x podman)
  check "a package holding $held still needs its line (rc $RC)"              [ "$RC" = 1 ]
  check "...and the file is named"                                            says "more than libraries and modules: $held"
done

{ fact openh264 -rwxr-xr-x /usr/lib64/libopenh264.so.7; needs openh264 ffmpeg-libs; } > "$T/openh264"
echo 'dnf5 -y swap openh264 noopenh264' > "$T/src/build_files/install.sh"
leftover openh264 < "$T/openh264"
check "a library our sources name still needs its line (rc $RC)"             [ "$RC" = 1 ]
check "...and the name is given"                                              says "our sources name openh264"
echo 'python3 -c "import libdnf5"' > "$T/src/build_files/install.sh"
leftover python3-libdnf5 < <(fact python3-libdnf5 -rw-r--r-- /usr/lib64/python3.15/site-packages/libdnf5/base.py; needs python3-libdnf5 dnf5-tools)
check "...a Python module by the name it is imported with (rc $RC)"          [ "$RC" = 1 ]
echo 'use Foo::Bar;' > "$T/src/build_files/install.sh"
leftover perl-Foo-Bar < <(fact perl-Foo-Bar -rw-r--r-- /usr/share/perl5/vendor_perl/Foo/Bar.pm; needs perl-Foo-Bar perl-Baz)
check "...a Perl module too (rc $RC)"                                        [ "$RC" = 1 ]
echo 'cp /usr/share/doc/samples/one /etc/one' > "$T/src/build_files/install.sh"
leftover holds-samples < <(fact holds-samples -rw-r--r-- /usr/share/doc/samples/one; needs holds-samples podman)
check "...a file by its path (rc $RC)"                                       [ "$RC" = 1 ]
echo 'cp -r /usr/share/doc/samples /etc/samples' > "$T/src/build_files/install.sh"
leftover holds-samples < <(fact holds-samples drwxr-xr-x /usr/share/doc/samples; needs holds-samples podman)
check "...a folder by its path (rc $RC)"                                     [ "$RC" = 1 ]
echo 'dnf5 install holds-samples-extra my-holds-samples' > "$T/src/build_files/install.sh"
leftover holds-samples < <(fact holds-samples drwxr-xr-x /usr/share/doc/samples; needs holds-samples podman)
check "...but not a longer name that has it inside (rc $RC)"                 [ "$RC" = 0 ]
echo 'ctypes.CDLL("libnuma.so.1")' > "$T/src/build_files/install.sh"
leftover numactl-libs < <(fact numactl-libs lrwxrwxrwx /usr/lib64/libnuma.so.1; needs numactl-libs rocm-runtime)
check "...and a library by its file's name (rc $RC)"                         [ "$RC" = 1 ]
mkdir -p "$T/src/build_files/deep/er"; echo 'use if 1, "y";' > "$T/src/build_files/deep/er/z.pl"; : > "$T/src/build_files/install.sh"
perl_if() { fact perl-if -rw-r--r-- /usr/share/perl5/if.pm; needs perl-if perl-Net-SSLeay; }
leftover perl-if < <(perl_if)
check "...in any folder of the sources (rc $RC)"                             [ "$RC" = 1 ]
printf '%s\n' '# if it is there, click it from the menu: no __pycache__, no if' 'import re; it is from click, no if' >  "$T/src/build_files/deep/er/z.pl"
leftover perl-if < <(perl_if)
check "a module called like a common word is not found in every text (rc $RC)" [ "$RC" = 0 ]
click() { fact python3-click -rw-r--r-- /usr/lib/python3.15/site-packages/click/core.py; needs python3-click python3-typer
  fact python3-click -rw-r--r-- /usr/lib/python3.15/site-packages/__pycache__/click.cpython-315.pyc; }
leftover python3-click < <(click)
check "...nor a Python one (rc $RC)"                                         [ "$RC" = 0 ]
for load in 'import click' 'import os, click' 'from click.core import x' 'importlib.import_module("click")' 'python3 -m click' 'python3dist(click)' \
            'import os as o, click' 'try: import click' 'find_spec("click")' 'python3 -mclick' "python3 -c 'import click'"; do
  echo "$load" > "$T/src/build_files/deep/er/z.pl"; leftover python3-click < <(click)
  check "...but it is by: $load (rc $RC)"                                    [ "$RC" = 1 ]
done
for load in 'require if;' 'perl -Mif=x -e 1' 'dnf5 install "perl(if)"' "require 'if.pm';" 'PERL5OPT=-Mif x' 'use base qw(if);' "perl -e 'use if 1, 2'"; do
  echo "$load" > "$T/src/build_files/deep/er/z.pl"; leftover perl-if < <(perl_if)
  check "...and a Perl one by: $load (rc $RC)"                               [ "$RC" = 1 ]
done
echo 'import re' > "$T/src/build_files/deep/er/z.py"
leftover perl-re < <(fact perl-re -rw-r--r-- /usr/lib64/perl5/re.pm; needs perl-re perl-Net-SSLeay)
check "a Python import is not one of the Perl module of that name (rc $RC)"  [ "$RC" = 0 ]
rm -r "$T/src/build_files/deep"; echo 'perl-if 2026-10-01 long ago' > "$T/src/build_files/expected-removals.txt"
mv "$T/expected" "$T/keep"; ln -s "$T/src/build_files/expected-removals.txt" "$T/expected"
leftover perl-if < <(perl_if)
check "the expected-removals file is not one of our mentions (rc $RC)"       [ "$RC" = 0 ]
rm "$T/expected" "$T/src/build_files/expected-removals.txt"; mv "$T/keep" "$T/expected"
echo 'x file' > "$T/facts"; guard --base-packages "$T/base" --facts "$T/facts" --sources "$T/src/build_files"
check "facts that are not facts are an error (rc $RC)"                       [ "$RC" = 2 ]
cp "$T/openh264" "$T/facts"; guard --base-packages "$T/base" --facts "$T/facts" --sources "$T/nope"
check "sources that are not there are an error (rc $RC)"                     [ "$RC" = 2 ]

if command -v rpm > /dev/null && rpm -q bash > /dev/null 2>&1; then
  bash "$ROOT/.github/scripts/package-facts.sh" bash no-such-package > "$T/facts"
  check "package-facts.sh: what a real package holds"                         grep -qP '^bash\tfile\t-rwxr-xr-x\t/usr/bin/bash$' "$T/facts"
  check "...and who requires it"                                              grep -qP '^bash\trequired-by\t(?!bash$)\S+$' "$T/facts"
  check "...and nothing else"                                                 bash -c "! grep -vqP '^bash\t(file\t[-a-zA-Z]{10}\t/.*|required-by\t\S+)$' '$T/facts'"
fi

lists "a" "a"; expect "nautilus"
guard
check "a line without a date is an error, even unenforced (rc $RC)"         [ "$RC" = 2 ]
lists "a" "a"; expect "nautilus 2026-13-40 bad"
guard
check "a line with a bad date is an error (rc $RC)"                          [ "$RC" = 2 ]
lists "a" "a"; expect "nautilus 2026-11-05 tomorrow"
guard
check "a future date is an error (rc $RC)"                                   [ "$RC" = 2 ]
lists "a" "a"; expect "nautilus 2026-10-18 a" "nautilus 2026-10-19 b"
guard
check "a package listed twice is an error (rc $RC)"                          [ "$RC" = 2 ]

# --- a package that stays, from a different vendor ----------------------------------
expect "# nothing"
lists "a mesa-dri-drivers mesa-libGL ffmpeg=negativo17.org" "a mesa-dri-drivers=negativo17.org mesa-libGL=negativo17.org ffmpeg=negativo17.org"
guard --enforce
check "the same names, two from a different vendor: fails (rc $RC)"          [ "$RC" = 1 ]
check "...one error for both, with the vendors"                               says "^::error::from Fedora Project in this image and from negativo17.org in the published one: mesa-dri-drivers, mesa-libGL\."
check "...and the lines to add"                                               says "'mesa-dri-drivers 2026-10-20 Fedora Project'; 'mesa-libGL 2026-10-20 Fedora Project'"
check "...the package that did not change is not named"                       bash -c "! grep -q ffmpeg '$T/out'"
check "...and the summary lists them"                                         grep -qx "mesa-libGL: negativo17.org -> Fedora Project" "$T/summary.md"
check "...with their number"                                                  says "0 added, 0 removed, 2 from a different vendor"
guard
check "the same, not enforced: passes with a warning (rc $RC)"               [ "$RC" = 0 ]
check "...an ::warning:: instead"                                             says "^::warning::from Fedora Project"
vendors "mesa-dri-drivers 2026-10-18 Fedora Project # Fedora has the codecs now"
guard --enforce
check "a line allows its package only (rc $RC)"                              [ "$RC" = 1 ]
check "...the other is still an error"                                        says "^::error::from Fedora Project .* published one: mesa-libGL\."
vendors "mesa-dri-drivers 2026-10-18 Fedora Project # why" "mesa-libGL 2026-10-18 Fedora Project"
guard --enforce
check "both expected: passes (rc $RC)"                                       [ "$RC" = 0 ]
check "...and says so"                                                        says "mesa-libGL: from Fedora Project as expected"
vendors "mesa-dri-drivers 2026-10-18 RPM Fusion" "mesa-libGL 2026-10-18 Fedora Project"
guard --enforce
check "a line for a vendor other than the one found: fails (rc $RC)"          [ "$RC" = 1 ]
check "...with no hint about the reason"                                      bash -c "! grep -q 'goes after a #' '$T/out'"
check "...and says which one it has"                                          says "^::warning::.*expects mesa-dri-drivers from RPM Fusion, but it is from Fedora Project"
vendors "mesa-dri-drivers 2026-10-01 Fedora Project" "mesa-libGL 2026-10-18 Fedora Project"
guard --enforce
check "a line past the window allows no vendor either (rc $RC)"              [ "$RC" = 1 ]
check "...and is to be deleted"                                               says "^::warning::.*mesa-dri-drivers is dated 2026-10-01.*delete it"
vendors "# nothing"; expect "mesa-dri-drivers 2026-10-18 gone" "mesa-libGL 2026-10-18 gone"
guard --enforce
check "an expected removal does not allow a different vendor (rc $RC)"       [ "$RC" = 1 ]
expect "# nothing"; vendors "nautilus 2026-10-18 Fedora Project"; lists "a" "a nautilus"
guard --enforce
check "...nor an expected vendor a removal (rc $RC)"                         [ "$RC" = 1 ]
lists "a" "a"; vendors "a 2026-10-18 Fedora Project"
guard --enforce
check "a change already published: a note to delete the line (rc $RC)"       [ "$RC" = 0 ]
check "...with the date"                                                      says "^- a: nothing left to allow; delete the line .* before 2026-11-01"
vendors "# nothing"
lists "libva libva" "libva=negativo17.org libva"
guard --enforce
check "one architecture of two from a different vendor: fails (rc $RC)"      [ "$RC" = 1 ]
check "...with both named"                                                    says "from Fedora Project in this image and from Fedora Project + negativo17.org in the published one: libva"
lists "kmod-v4l2loopback-7.3.0-4.cachyos1.fc45.x86_64=(none)" "kmod-v4l2loopback-7.3.0-cachyos1.fc45.x86_64=(none)"
guard --enforce
check "a package built here has no vendor, in both images: passes (rc $RC)"  [ "$RC" = 0 ]
lists "umbriel ffmpeg=(none)" "umbriel=(none) ffmpeg=negativo17.org"
guard --enforce
check "...one from a repository in its place, or the reverse: fails (rc $RC)" [ "$RC" = 1 ]
check "...the first"                                                          says "^::error::from Fedora Project in this image and from (none) in the published one: umbriel\."
check "...and the second"                                                     says "^::error::from (none) in this image and from negativo17.org in the published one: ffmpeg\."
lists "a" "a=negativo17.org"; vendors "a 2026-10-18 Fedora Project has the codecs now"
guard --enforce
check "a reason without its # is taken for the vendor: fails (rc $RC)"       [ "$RC" = 1 ]
check "...and the warning says how to write it"                               says "^::warning::.*(the reason goes after a #), but it is from Fedora Project"
vendors "# nothing"
lists "a b=negativo17.org" "a"
guard --enforce
check "a package that is new has no vendor to compare (rc $RC)"              [ "$RC" = 0 ]
lists "a" "a"; echo a > "$T/new"
guard
check "a list without vendors is an error, even unenforced (rc $RC)"         [ "$RC" = 2 ]
lists "a" "a"; : > "$T/published"
guard
check "...and so is an empty one (rc $RC)"                                   [ "$RC" = 2 ]
lists "a" "a"; printf 'a\tFedora Project\nb\tCaf\351\n' | tee "$T/new" > "$T/published"
guard --enforce
check "a vendor that is not UTF-8 is still a vendor (rc $RC)"                [ "$RC" = 0 ]
lists "a" "a"; vendors "a 2026-10-18"
guard
check "a line without its vendor is an error (rc $RC)"                       [ "$RC" = 2 ]
vendors "a 2026-11-05 negativo17.org"
guard
check "a future date is an error here too (rc $RC)"                          [ "$RC" = 2 ]
vendors "# nothing"

# --- the wiring: compare-packages.sh, build.yml and the kernel reserve ------
python3 - "$ROOT" "$T" > "$T/out" 2>&1 <<'PY' && RC=0 || RC=$?
import os, re, sys, yaml
root = sys.argv[1]
bad = []
for f in ("expected-removals.txt", "expected-vendor-changes.txt"):
    if not os.path.isfile(f"{root}/build_files/{f}"):
        bad.append(f"build_files/{f} is missing")

def step(workflow, build, chunk):
    """The step that compares, which must be one, between the build and the chunking."""
    steps = yaml.safe_load(open(f"{root}/.github/workflows/{workflow}"))["jobs"]["build_push"]["steps"]
    names = [s.get("name", "") for s in steps]
    found = [i for i, s in enumerate(steps) if ".github/scripts/compare-packages.sh " in (s.get("run") or "")]
    if len(found) != 1:
        sys.exit(f"{workflow}: build_push must run compare-packages.sh in exactly one step")
    i, s = found[0], steps[found[0]]
    if not next(j for j, n in enumerate(names) if n.startswith(build)) < i < next(j for j, n in enumerate(names) if n.startswith(chunk)):
        bad.append(f"{workflow}: the guard must run after the build and before the chunking (the built image is removed then)")
    if s.get("if") is not None or s.get("continue-on-error") or "pull_request" in s["run"]:
        bad.append(f"{workflow}: the guard must run, and count, for every successful trusted build")
    if "--base \"$BASE\"" not in s["run"]:
        bad.append(f"{workflow}: the guard is told what the image was built FROM")
    with open(f"{sys.argv[2]}/{workflow}.sh", "w") as f:
        f.write(s["run"])
    return s["run"], {k: str(v) for k, v in s["env"].items()}

run, env = step("build.yml", "Build image", "Chunk the image")
pub = env.get("PUBLISHED", "")
if ("CANDIDATE_TAG" not in pub and ":candidate" not in pub) or "${{ env.IMAGE_NAME }}" not in pub:
    bad.append("build.yml: the guard compares with the published :candidate of this image")
if "steps.base.outputs.publish_tag" not in env.get("PUBLISH_TAG", ""):
    bad.append("build.yml: the guard enforces on builds that publish :candidate (steps.base.outputs.publish_tag)")
if "steps.base.outputs.base" not in env.get("BASE", ""):
    bad.append("build.yml: the base is the one this image was built FROM")
if "--without" in run:
    bad.append("build.yml: every package of the published image counts")

run, env = step("build-fedora-kernel.yml", "Build the image", "Chunk the image")
if "format('@{0}', needs.resolve.outputs.stable_digest) || ':stable'" not in env.get("STABLE", ""):
    bad.append("the reserve is compared with the :stable it is built for, by digest")
if env.get("PUBLIC") != "${{ needs.resolve.outputs.public }}" or env.get("BASE") != "${{ needs.resolve.outputs.base }}":
    bad.append("the reserve: PUBLIC and BASE come from the resolve job")

script = open(f"{root}/.github/scripts/compare-packages.sh").read()
for text, why in (
    ("--sources Containerfile build_files lucciola", "the sources the image is built from"),
    ("--expected build_files/expected-removals.txt --expected-vendors build_files/expected-vendor-changes.txt", "the expected-... files"),
    ("comm -23 <(cut -f1 published-packages.txt | sort -u) <(cut -f1 new-packages.txt | sort -u)", "the facts of the packages that are gone"),
    ('"$published" /facts.sh "${gone[@]}"', "the facts from the published image, which still has them"),
):
    if text not in script:
        bad.append(f"compare-packages.sh: the guard gets {why}")
if script.count("-qa --qf") != 1 or "--pull=never --entrypoint /usr/bin/rpm" not in script:
    bad.append("compare-packages.sh: one function lists an image's packages, of a local image")
if not script.index("package-facts.sh") < script.index("podman rmi"):
    bad.append("compare-packages.sh: the facts are read before the published image is removed (disk)")
if "--grace-days" in script:
    bad.append("compare-packages.sh: the window is the guard's own")
print("\n".join(bad) or "wiring OK")
sys.exit(1 if bad else 0)
PY
check "build.yml and the kernel reserve run the guard where and how they should" [ "$RC" = 0 ]

# The steps as the workflows have them, each time in a new folder with
# expected-... files of its own, and with a sudo that answers for podman: each
# image's packages are a file with its name. With <name>.fails beside it podman
# prints the file and fails, as when it is cut off halfway; with <name>.away the
# registry does not give the image, with <name>.unknown it does not know it.
mkdir -p "$T/bin"
cat > "$T/bin/sudo" <<'STUB'
#!/usr/bin/env bash
args="$*"
case "$args" in
  "skopeo inspect "*) [ ! -e "$IMAGES/${args##*/}.unknown" ] || { echo "manifest unknown" >&2; exit 1; } ;;
  */pull-image.sh\ *) [ ! -e "$IMAGES/${args##* }.away" ] ;;
  "podman rmi "*) ;;
  "podman run "*" /facts.sh "*) ;;
  "podman run "*" --entrypoint /usr/bin/rpm "*" -qa --qf %{NAME}\\t%{VENDOR}\\n") args="${args%% -qa *}"; cat "$IMAGES/${args##* }" && [ ! -e "$IMAGES/${args##* }.fails" ] ;;
  *) echo "unexpected: $args" >&2; exit 99 ;;
esac
STUB
chmod +x "$T/bin/sudo"
run_step() {  # run_step <workflow> <variable=value ...>: this image is $T/new, the published one $T/published
  RC=0; : > "$T/step-summary"
  local run workflow="$1"; shift; run="$(mktemp -d "$T/run.XXXXXX")"
  ln -s "$ROOT/.github" "$ROOT/lucciola" "$ROOT/Containerfile" "$run"
  mkdir "$run/build_files"; touch "$run/build_files/expected-removals.txt" "$run/build_files/expected-vendor-changes.txt"
  (cd "$run" && env -i PATH="$T/bin:$PATH" IMAGES="$T" BASE=base GITHUB_STEP_SUMMARY="$T/step-summary" "$@" \
    bash -e "$T/$workflow.sh") > "$T/out" 2>&1 || RC=$?
}
step() {  # step <publish tag>
  run_step build.yml IMG=new PUBLISHED=published PUBLISH_TAG="$1" CANDIDATE_TAG=candidate
}
reserve() {  # reserve <public: true|false>
  run_step build-fedora-kernel.yml SRC=new STABLE=published PUBLIC="$1"
}
packages x-lib x-app > "$T/base"
lists "x-lib=negativo17.org x-app" "x-lib=negativo17.org x-app"; step candidate
check "the step, two images alike: passes (rc $RC)"                          [ "$RC" = 0 ]
check "...because the guard said so"                                          says "^package guard: no unexpected removal or vendor"
lists "x-lib x-app" "x-lib=negativo17.org x-app"; step candidate
check "...one package from a different vendor: stops the build (rc $RC)"     [ "$RC" = 1 ]
check "...and says which, in the summary too"                                 grep -qx "x-lib: negativo17.org -> Fedora Project" "$T/step-summary"
step trial
check "...a trial build goes on (rc $RC)"                                    [ "$RC" = 0 ]
check "...with a warning"                                                     says "^::warning::from Fedora Project .*: x-lib\."
lists "x-app" "x-lib x-app"; step candidate
check "...a package gone: stops the build (rc $RC)"                          [ "$RC" = 1 ]
check "...and says whose it was"                                              says "^::error::x-lib .*this build removed it"
cp "$T/new" "$T/published"; : > "$T/base"; step candidate
check "...a base whose list is empty does not stop a good image (rc $RC)"    [ "$RC" = 0 ]
check "...and is as good as none"                                             says "^::notice::the base's package list is not available"
lists "x-app" "x-lib x-app"; rm "$T/base"; step candidate
check "...without the base's list too (rc $RC)"                              [ "$RC" = 1 ]
check "...and says that it has none"                                          says "^::notice::the base's package list is not available"
rm "$T/new"; step candidate
check "...an image whose packages cannot be read: stops the build (rc $RC)"  [ "$RC" != 0 ]
check "...before the guard compares anything"                                 bash -c "grep -q 'new: No such file' '$T/out' && ! grep -q 'packages in this image' '$T/out'"
lists "x-lib x-app" "x-app"; touch "$T/published.fails"; step candidate
check "...a list cut off halfway too, whatever it holds (rc $RC)"            [ "$RC" != 0 ]
check "...before the guard compares anything"                                 bash -c "! grep -q 'packages in this image' '$T/out'"
rm "$T/published.fails"; : > "$T/published"; step candidate
check "...and so does an empty list (rc $RC)"                                [ "$RC" = 2 ]
check "...and says so"                                                        says "^::error::published-packages.txt: no packages"
lists "x-app" "x-lib x-app"; touch "$T/published.away"; step candidate
check "...a published image the registry does not give: no verdict (rc $RC)" [ "$RC" = 0 ]
check "...and a warning says that the guard did not run"                      says "^::warning::published could not be pulled: the package guard did not run"
rm "$T/published.away"; touch "$T/published.unknown"; step candidate
check "...no published image yet: nothing to compare (rc $RC)"               [ "$RC" = 0 ]
check "...and says so"                                                        says "^no published published yet"
rm "$T/published.unknown"

# The kernel reserve against its :stable, with the packages of 2026-12-26.
packages kernel kernel-core x-lib x-app > "$T/base"
STABLE="x-lib=negativo17.org x-app kernel-cachyos=bieszczaders kernel-cachyos-core=bieszczaders kmod-v4l2loopback-7.4.0-5.cachyos1.fc45.x86_64"
RESERVE="x-app kernel kernel-core kmod-v4l2loopback-7.3.11-300.fc45.x86_64"
lists "$RESERVE x-lib=negativo17.org" "$STABLE"; reserve true
check "the reserve, only the kernel differs: passes (rc $RC)"                [ "$RC" = 0 ]
check "...because the guard said so"                                          says "^package guard: no unexpected removal or vendor"
lists "$RESERVE x-lib" "$STABLE"; reserve true
check "...one package from a different vendor: stops the build (rc $RC)"     [ "$RC" = 1 ]
check "...and says which, in the summary too"                                 grep -qx "x-lib: negativo17.org -> Fedora Project" "$T/step-summary"
reserve false
check "...a test run goes on (rc $RC)"                                       [ "$RC" = 0 ]
check "...with a warning"                                                     says "^::warning::from Fedora Project .*: x-lib\."
lists "$RESERVE" "$STABLE"; reserve true
check "...a package gone: stops the build (rc $RC)"                          [ "$RC" = 1 ]
check "...and it is the only one that counts"                                 bash -c "[ \"\$(grep -c '^::error::' '$T/out')\" = 1 ] && grep -q '^::error::x-lib ' '$T/out'"

if (( fails )); then echo "$fails package-removal-guard case(s) failed"; exit 1; fi
echo "all package-removal-guard cases passed"
