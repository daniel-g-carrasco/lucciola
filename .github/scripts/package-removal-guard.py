#!/usr/bin/env python3
"""No package leaves the image unnoticed: the new image against the published one.

    package-removal-guard.py --new FILE --published FILE --expected FILE
                             [--base-packages FILE] [--facts FILE]
                             [--sources PATH...] [--enforce]
                             [--today YYYY-MM-DD] [--grace-days 14]
                             [--summary FILE]

FILE for --new and --published hold package names, one per line, as
`rpm -qa --qf '%{NAME}\\n'` prints them in the freshly built image and in
the :candidate the registry serves today. On 2026-10-11 a base-image change
made the base-trim step remove more than it was written for, and images
without Nautilus and Ptyxis were published with every check green: nothing
compared what shipped yesterday with what ships today. This does.

Every package added or removed goes to the summary. A kernel module package akmods built
(kmod-<module>-<kernel version>-<module version>) counts by its module:
kmod-<module>, whatever kernel it was built for. A removed package must
be listed in --expected (build_files/expected-removals.txt):

    <package name>  <YYYY-MM-DD, the day the removal was decided>  [why]

A line serves for --grace-days after its date (the removal ships, the
next builds see the package in neither image). After that it allows
nothing: a package that leaves then is unexpected again, so the file never
grows into a permanent allowlist that would hide a later accident. An
expired line is a warning, not a failure (since 2026-12-25: a leftover
line must not hold back the image and its security updates). Within the
grace period a line whose package is still in both images is a warning
(the removal has not happened), one whose package is in neither a notice
(delete it when convenient).

With --base-packages (the same kind of list, from the base image this one
is built FROM), an unexpected removal also says whose it is: a package the
base does not have was dropped by the base (kernel-tools, 2026-11-29,
ublue-os/main#3157) or came with a package we install (scx-tools,
2026-12-05), and the line for the file says so; one the base still has was
removed by this build.

A LEFTOVER DEPENDENCY NEEDS NO LINE (2026-12-25). perl-AutoLoader left the
base when perl-Net-SSLeay stopped requiring it, and the image, security
updates included, stood still for three days waiting for a line in a file.
With --facts (package-facts.sh, read from the published image) and
--sources (what this image is built from), an unexpected removal is
accepted, and reported, when all of this is known to be true:

  - the base does not have the package: this build did not remove it;
  - an installed package required it in the published image: it came as a
    dependency, and nothing needs it now, or rpm would have kept it;
  - it holds nothing but libraries, Perl or Python modules and their
    documentation: no command, service, rule, configuration or plugin;
  - our sources name neither it, nor a library or path it owns, nor load one
    of its modules (use, require, import...: many modules are called like a
    common word, perl-if or python3-click).

What it cannot see is a library another package loads by name at run time
without an rpm dependency on it. Of the 1733 packages of the image of
2026-12-22 about 550 would be accepted; none was found to be such a case.

Anything else, and anything not known, still stops the build: toolbox,
kernel-tools or openh264 leaving the base would.

Exit 0 when nothing is wrong, or when not --enforce (then problems are
warnings: a pull request or a trial build); 1 on an unexpected removal
with --enforce; 2 on a malformed expected-removals or facts file, whatever
the mode.
"""
import argparse
import datetime
import os
import re
import sys

NAME_RE = re.compile(r"^[A-Za-z0-9._+-]+$")


KMOD_RE = re.compile(r"^kmod-(.+?)-\d+\.\d+[^-]*-")


def family(name):
    """The name a package keeps across kernels. akmods names the module
    package after the kernel it was built for (kmod-v4l2loopback-7.3.0-
    4.cachyos1.fc45.x86_64), so every kernel bump read as a removal and an
    addition (main stopped on 2026-10-23, 7.3.0-cachyos1 to 7.3.0-4):
    kmod-<module> is what must not leave the image."""
    m = KMOD_RE.match(name)
    return f"kmod-{m.group(1)}" if m else name


def read_names(path):
    with open(path, encoding="utf-8") as f:
        return {family(ln.strip()) for ln in f if ln.strip() and not ln.startswith("#")}


def read_expected(path):
    """{name: (date, reason, line number)}"""
    out = {}
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            parts = line.split(None, 2)
            if len(parts) < 2 or not NAME_RE.match(parts[0]):
                raise ValueError(f"{path}:{n}: expected '<package> <YYYY-MM-DD> [why]', got: {raw.rstrip()}")
            try:
                date = datetime.date.fromisoformat(parts[1])
            except ValueError:
                raise ValueError(f"{path}:{n}: '{parts[1]}' is not a date (YYYY-MM-DD)") from None
            if parts[0] in out:
                raise ValueError(f"{path}:{n}: {parts[0]} is listed twice")
            out[parts[0]] = (date, parts[2] if len(parts) > 2 else "", n)
    return out


# How Perl and Python code, a command line or a spec asks for a module. The
# keywords only where a statement can start: "no" and "from" are also words.
START = r"""(?:^|[;:{("'`])\s*"""
LOADS = {
    "perl": START + r"""(?:(?:use|no|require)\s+(?:(?:parent|base)\s+(?:qw\s*\(\s*)?)?["']?)"""
                    r"""|[\s=]-[mM]|\bperl\(""",
    "python": START + r"""(?:from|import)[\s\\]+(?:[\w.]+(?:\s+as\s+\w+)?[\s\\]*,[\s\\]*)*"""
                      r"""|\b(?:import_module|__import__|find_spec|importorskip)\(\s*["']"""
                      r"""|\s-m\s*|\bpython3(?:\.\d+)?dist\(""",
}


def loads(language, module, sources):
    return module in sources and re.search(rf"(?:{LOADS[language]}){re.escape(module)}(?![\w+-]|::)", sources, re.M)


# What a leftover dependency may hold. libnss_* are left out: glibc loads
# them by the names in nsswitch.conf, without any package requiring them.
PASSIVE_RE = re.compile(
    r"^/usr/(?:lib/\.build-id/|share/(?:doc|info|licenses|locale|man)/"
    r"|lib(?:64)?/(?!libnss_)lib[^/]+\.so[^/]*$"
    r"|(?:share|lib64)/perl5/|lib(?:64)?/python3[^/]*/site-packages/)")
PERL_RE = re.compile(r"^/usr/(?:share|lib64)/perl5/(?:vendor_perl/)?(.+)\.pm$")
PYTHON_RE = re.compile(r"^/usr/lib(?:64)?/python3[^/]*/site-packages/([A-Za-z_][A-Za-z0-9_]*)")


def read_facts(path):
    """{name: (files, directories, packages that required it)}"""
    out = {}
    with open(path, encoding="utf-8") as f:
        for n, raw in enumerate(f, 1):
            parts = raw.rstrip("\n").split("\t")
            files, dirs, by = out.setdefault(parts[0], (set(), set(), set()))
            if len(parts) == 4 and parts[1] == "file":
                (dirs if parts[2].startswith("d") else files).add(parts[3])
            elif len(parts) == 3 and parts[1] == "required-by":
                by.add(parts[2])
            else:
                raise ValueError(f"{path}:{n}: not a fact of package-facts.sh: {raw.rstrip()}")
    return out


def read_sources(paths, skip):
    """The text of every file under the paths, but for the expected-removals
    file, which names packages because they leave."""
    text = []
    for top in paths:
        if not os.path.exists(top):
            raise ValueError(f"--sources {top}: no such file or directory")
        found = [top] if os.path.isfile(top) else [
            os.path.join(d, f) for d, _, fs in os.walk(top) for f in sorted(fs)]
        for path in found:
            if os.path.isfile(path) and not os.path.samefile(path, skip):
                with open(path, encoding="utf-8", errors="replace") as f:
                    text.append(f.read())
    return "\n".join(text)


def why_not_leftover(name, base, facts, sources):
    """None when the package is a leftover dependency (see the top of this
    file), else the reason it is not known to be one."""
    if base is None or name in base:
        return "the base still has it, or its packages are not known"
    if facts is None or name not in facts or sources is None:
        return "nothing is known about what it held"
    files, dirs, required_by = facts[name]
    if not required_by:
        return "no package required it: it was in the base for its own sake"
    active = sorted(f for f in files if not PASSIVE_RE.match(f))
    if active:
        return "it held more than libraries and modules: " + ", ".join(active[:5])
    words, modules = {name} | files | dirs, set()
    for path in files:
        perl, python = PERL_RE.match(path), PYTHON_RE.match(path)
        if perl:
            modules.add(("perl", perl.group(1).replace("/", "::")))
        if python and python.group(1) != "__pycache__":
            modules.add(("python", python.group(1)))
        if re.search(r"/lib[^/]+\.so[^/]*$", path):
            words.add(os.path.basename(path))
    words |= {m for _, m in modules if "::" in m}
    words = {w for w in words if not w.startswith("/usr/lib/.build-id")}
    # The plain search first: it is what makes hundreds of paths affordable.
    for word in sorted(words):
        if word in sources and re.search(rf"(?<![\w.+-]){re.escape(word)}(?![\w+-])", sources):
            return f"our sources name {word}"
    for language, module in sorted(modules):
        if loads(language, module, sources):
            return f"our sources load the module {module}"
    return None


def judge(new, published, expected, today, grace, expected_path, base=None, facts=None, sources=None):
    """(problems, notes, added, removed). base: the base image's packages,
    facts and sources: what is known about a removed one; None when they
    are not known."""
    added = sorted(new - published)
    removed = sorted(published - new)
    problems, notes = [], []
    lines = expected
    expected = {name: line for name, line in lines.items() if (today - line[0]).days <= grace}
    for name in removed:
        if name not in expected:
            held = why_not_leftover(name, base, facts, sources)
            if held is None:
                notes.append(f"::notice::{name}: a dependency nothing needs any more "
                             f"({', '.join(sorted(facts[name][2]))} required it); nothing calls it: accepted")
                continue
            why = "<why>"
            whose = ""
            if base is not None and name not in base:
                why = "not in the base image"
                whose = (" The base this image is built on does not have it either: the base dropped it, or it came "
                         "with a package we install that needs it no more.")
            elif base is not None:
                whose = " The base this image is built on still has it: this build removed it."
            if facts is not None and base is not None and name not in base:
                whose += f" Not accepted on its own: {held}."
            problems.append(f"{name} is in the published image and not in this one, and {expected_path} does not "
                            f"list it: a package left the image.{whose} If that is intended, add the line "
                            f"'{name} {today.isoformat()} {why}' to {expected_path}")
    for name, (date, reason, n) in sorted(lines.items()):
        age = (today - date).days
        if age < 0:
            raise ValueError(f"{expected_path}:{n}: {name} is dated {date.isoformat()}, in the future")
        if age > grace:
            notes.append(f"::warning::{expected_path}:{n}: {name} is dated {date.isoformat()}, {age} days ago, past "
                         f"the {grace}-day window: the line allows nothing any more, delete it")
        elif name in removed:
            notes.append(f"{name}: removed as expected ({expected_path}:{n}{', ' + reason if reason else ''})")
        elif name in new:
            notes.append(f"::warning::{expected_path}:{n} expects {name} to be removed, but it is still in the "
                         f"image; the line is {age} days old and expires after {grace}")
        else:
            notes.append(f"{name}: already gone from both images; delete the line {expected_path}:{n} "
                         f"before {(date + datetime.timedelta(days=grace)).isoformat()}")
    return problems, notes, added, removed


def summary(problems, notes, added, removed, enforce, new, published):
    lines = ["### Packages since the published image", ""]
    lines.append(f"{len(new)} packages in this image, {len(published)} in the published one: "
                 f"{len(added)} added, {len(removed)} removed.")
    if added:
        lines += ["", "Added:", "```", *added, "```"]
    if removed:
        lines += ["", "Removed:", "```", *removed, "```"]
    if problems:
        lines += ["", "**" + ("Failing" if enforce else "Would fail on a main build") + ":**", ""]
        lines += [f"- {p.replace('::error::', '')}" for p in problems]
    if notes:
        lines += ["", "Notes:", ""] + [f"- {n.replace('::warning::', 'warning: ').replace('::notice::', '')}" for n in notes]
    return "\n".join(lines) + "\n"


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--new", required=True)
    ap.add_argument("--published", required=True)
    ap.add_argument("--expected", required=True)
    ap.add_argument("--base-packages", help="the base image's packages, to tell its removals from ours")
    ap.add_argument("--facts", help="package-facts.sh's output for the removed packages")
    ap.add_argument("--sources", nargs="+", help="what the image is built from, searched for a removed package's names")
    ap.add_argument("--enforce", action="store_true", help="exit 1 on a problem (main builds)")
    ap.add_argument("--today", default=datetime.date.today().isoformat())
    ap.add_argument("--grace-days", type=int, default=14)
    ap.add_argument("--summary", help="write the markdown summary here as well as to stdout")
    a = ap.parse_args(argv)
    try:
        new, published = read_names(a.new), read_names(a.published)
        expected = read_expected(a.expected)
        base = read_names(a.base_packages) if a.base_packages else None
        facts = read_facts(a.facts) if a.facts else None
        sources = read_sources(a.sources, a.expected) if a.sources else None
        today = datetime.date.fromisoformat(a.today)
        problems, notes, added, removed = judge(new, published, expected, today, a.grace_days, a.expected,
                                                base, facts, sources)
    except (OSError, ValueError) as e:
        print(f"::error::{e}")
        return 2
    text = summary(problems, notes, added, removed, a.enforce, new, published)
    print(text)
    if a.summary:
        with open(a.summary, "w", encoding="utf-8") as f:
            f.write(text)
    for n in notes:
        if n.startswith("::"):
            print(n)
    for p in problems:
        print(("::error::" if a.enforce else "::warning::") + p)
    if problems and a.enforce:
        print(f"package guard: {len(problems)} problem(s)")
        return 1
    print("package guard: " + ("no unexpected removal" if not problems else
                               f"{len(problems)} problem(s), reported only (not a main build)"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
