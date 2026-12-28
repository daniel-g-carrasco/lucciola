#!/usr/bin/env python3
"""Is this Fedora's image, and nothing else? For an image Fedora does not sign.

    verify-fedora-image.py image ROOT --inspect JSON --key KEY --data DIR --again OUT
    verify-fedora-image.py again LIST

quay.io/fedora/fedora-silverblue has no signature of its own, so a digest says
only which image the registry handed out. Its packages are signed, each of
them, with Fedora's release key. `image` starts from there, with rpm and Python
from outside the image and without running anything of it:

  - every package header in ROOT's rpm database carries a valid signature of
    KEY, the only key accepted: a header changed by one bit is refused, and so
    is one with no signature, which rpm itself lets pass; no other key has been
    imported;
  - every file a package owns has the content, type, link target, capabilities
    and owner its signed header records, and lets nobody else do more with it;
    folders too;
  - what no package owns, or differs from its package, is one of: a file or a
    link Fedora's recipe makes, as DIR pins it (files.sha256, links), and none
    of those is gone; a file `again` makes a second time (AGAIN); a cache or an
    index (GENERATED), which may be neither executable nor a binary. All of it
    is root's, folders included, and nobody else can write there;
  - no account has a password, no group a member, and rpm-ostree's generated
    tmpfiles.d only make directories and links in /var;
  - the image's configuration (JSON, from podman image inspect) sets nothing
    but a command and labels: no variable for the build's shells to obey.

`again`, run inside the image once `image` has passed, takes the files listed
in OUT. The certificates, the dconf databases and the settings schemas are made
again with the image's own tools, from sources verified by then, and must come
out the same. So must the Python bytecode, part of which the image build
compiles again: with -X pycache_prefix Python does not load the files under
check.

What this cannot see: the content of the GENERATED files. SELinux's compiled
policy is among them; so is the initramfs, but the build writes its own. Nor
/sysroot, the ostree repository, which the build leaves out of what it ships.
And a package Fedora signed is accepted at any version, an old one too.

Exit 0 when all of it holds; 1 with one line for each thing that does not.
"""
import argparse
import concurrent.futures
import hashlib
import json
import marshal
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile

GHOST = 1 << 6  # RPMFILE_GHOST: the package names the file, not its content

# Made by the image's own tools from what the packages ship, with another
# content on every build or on every update of a package.
GENERATED = re.compile("|".join((
    r"/etc/(passwd|group|shadow|gshadow|machine-id|brlapi\.key|ld\.so\.cache|udev/hwdb\.bin)",
    r"/etc/(hostname|hosts|resolv\.conf)",
    r"/etc/alternatives-admindir/.+",
    r"/etc/selinux/targeted/((active|contexts/files|policy)/.+|[^/]+)",
    r"/usr/lib/(passwd|group|os-release)",
    r"/usr/lib/bootupd/updates/(BIOS|EFI)\.json",
    r"/usr/lib/fontconfig/cache/.+",
    r"/usr/lib/modules/[^/]+/(modules\.[a-z.]+|initramfs\.img)",
    r"/usr/lib/(sysimage/rpm-ostree-base-db|sysimage/rpm)/.+",
    r"/usr/lib/(rpm-ostree/tmpfiles\.d/.+|tmpfiles\.d/rpm-ostree-autovar\.conf)",
    r"/usr/lib64/(gconv/gconv-modules|gio/modules/giomodule|gtk-3\.0/[^/]+/immodules|gdk-pixbuf-2\.0/[^/]+/loaders)\.cache",
    r"/usr/share/applications/mimeinfo\.cache",
    r"/usr/share/icons/[^/]+/icon-theme\.cache",
    r"/usr/share/mime/.+",
    r"/usr/share/rpm/[^/]+",
    r"/usr/share/rpm-ostree/treefile\.json",
)))
# Made the same way, and `again` can make them a second time.
AGAIN = re.compile(r"/etc/pki/ca-trust/extracted/.+|/etc/dconf/db/[a-z]+|/usr/share/glib-2\.0/schemas/gschemas\.compiled|.+\.pyc")
# Links of a cache, which come and go with it.
CACHED_LINK = re.compile(r"/usr/lib/fontconfig/cache/[^/]+ -> [^/]+"
                         r"|/etc/pki/tls/certs/[^/]+ -> /etc/pki/ca-trust/extracted/pem/directory-hash/[^/]+")
# Directories of the package that an ostree system has as links.
LINKED = {"/home": "var/home", "/media": "run/media", "/mnt": "var/mnt", "/opt": "var/opt", "/root": "var/roothome",
          "/srv": "var/srv", "/usr/local": "../var/usrlocal", "/usr/sbin": "bin", "/usr/lib/sysimage/rpm": "../../share/rpm"}
# The folder of a service that is not root's, in no package.
SERVICE_FOLDERS = {"/etc/gnome-remote-desktop"}
# The capabilities Fedora's packages give to programs, by their number.
CAPABILITIES = {"cap_dac_read_search": 2, "cap_setgid": 6, "cap_setuid": 7, "cap_net_bind_service": 10,
                "cap_net_admin": 12, "cap_net_raw": 13, "cap_sys_nice": 23}
# Not in an image: made at boot, or by the boot loader's installer.
RUNTIME = ("/var/", "/run/", "/boot/", "/afs")
AUTOVAR = re.compile(r"(#.*|[dL] (/var/|/run/)\S+( .*)?|)")
# os-release is a script for the shells that read it: values only.
OS_RELEASE = re.compile(r"""[A-Z0-9_]+=("[^"$`\\]*"|'[^']*'|[\w.:/+-]*)|""")


def packages(root, key):
    """(name, [(path, sha256, mode, link target, flags, capabilities, user, group), ...]) of every package
    in ROOT, from headers whose signature KEY verifies. Raises ValueError on any other."""
    import rpm  # python3-rpm, only where the check runs
    ts, ring = rpm.TransactionSet(), rpm.keyring()
    with open(key, "rb") as f:
        ring.addKey(rpm.pubkey(f.read()))
    ts.setKeyring(ring)
    ts.setVSFlags(0)
    with tempfile.TemporaryDirectory() as tmp:
        # A copy: SQLite writes next to a database it opens.
        for name in ("rpmdb.sqlite", "rpmdb.sqlite-wal", "rpmdb.sqlite-shm"):
            if os.path.exists(f"{root}/usr/share/rpm/{name}"):
                shutil.copy(f"{root}/usr/share/rpm/{name}", tmp)
        db = sqlite3.connect(f"{tmp}/rpmdb.sqlite")
        blobs = [row[0] for row in db.execute("select blob from Packages")]
        db.close()
    for blob in blobs:
        stored = rpm.hdr(blob)
        name = f"{stored['name']}-{stored['evr']}"
        if stored["name"] == "gpg-pubkey":
            raise ValueError(f"{name}: a key imported into the image, which every dnf of the build would trust")
        try:
            ts.hdrCheck(blob)
        except rpm.error as e:
            raise ValueError(f"{name}: {str(e).strip()}") from None
        # The signed part alone: rpm lets data added after it win.
        h = rpm.hdr(stored[rpm.RPMTAG_HEADERIMMUTABLE])
        # hdrCheck refuses a wrong signature, not a missing one. The signature
        # it reads is this tag, outside the part it signs; rpm 6 has another
        # tag for newer signatures, which an older rpm skips without a word.
        if not stored[rpm.RPMTAG_RSAHEADER] or h[rpm.RPMTAG_RSAHEADER]:
            raise ValueError(f"{name}: no signature")
        if h["filenames"] and h["filedigestalgo"] != 8:
            raise ValueError(f"{name}: its file digests are not SHA-256")
        yield name, list(zip(h["filenames"], h["filedigests"], h["filemodes"],
                             h["filelinktos"], h["fileflags"],
                             h["filecaps"] or [""] * len(h["filenames"]),
                             h["fileusername"], h["filegroupname"]))


class Tree:
    """Paths of an image mounted at ROOT, never resolved outside it, and its
    accounts. SUPERUSER is who root's files belong to (the tests are not root)."""

    def __init__(self, root, superuser=(0, 0)):
        self.root = root.rstrip("/")
        self.dirs = {}
        self.superuser = superuser
        # System accounts alone: from 1000 on they are people.
        self.ids = {"passwd": {}, "group": {}}
        for kind, ids in self.ids.items():
            for folder in ("/usr/lib", "/etc"):
                if os.path.isfile(f"{self.root}{folder}/{kind}"):
                    with open(f"{self.root}{folder}/{kind}", encoding="utf-8") as f:
                        ids.update((name, int(number)) for name, _, number, *_ in (line.split(":") for line in f if line.count(":") > 2 or kind == "group")
                                   if int(number) < 1000)
            ids["root"] = superuser[kind == "group"]

    def real(self, path):
        """The path with the links of its directories followed (/bin/sh is
        /usr/bin/sh), the last component as it is."""
        parent, base = os.path.split(path)
        if parent not in self.dirs:
            done, todo, links = [], parent.split("/"), 0
            while todo:
                part = todo.pop(0)
                if part in ("", "."):
                    continue
                if part == "..":
                    done = done[:-1]
                    continue
                here = f"{self.root}/{'/'.join([*done, part])}"
                if os.path.islink(here) and links < 40:
                    links += 1
                    target = os.readlink(here)
                    done = [] if target.startswith("/") else done
                    todo = target.split("/") + todo
                else:
                    done.append(part)
            self.dirs[parent] = "/" + "/".join(done)
        return f"{self.dirs[parent].rstrip('/')}/{base}"

    def sha256(self, path):
        with open(self.root + path, "rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()

    def access(self, st, claims):
        """What is wrong with the owner or the permissions, or None. CLAIMS are
        the package's: [(mode, user, group), ...], one of them must fit."""
        problem = None
        for mode, user, group in claims:
            # Root in place of another owner is no harm, unless the program
            # runs as its owner.
            uids = {self.ids["passwd"].get(user)} | (set() if st.st_mode & stat.S_ISUID else {self.superuser[0]})
            gids = {self.ids["group"].get(group)} | (set() if st.st_mode & stat.S_ISGID else {self.superuser[1]})
            more = st.st_mode & ~mode & 0o7077  # what root itself may do does not count
            if st.st_gid == self.superuser[1]:
                more &= ~0o020
            if stat.S_ISDIR(st.st_mode):
                more = more & ~0o055 | mode & ~st.st_mode & stat.S_ISVTX
            if st.st_uid not in uids or st.st_gid not in gids:
                problem = f"belongs to {st.st_uid}:{st.st_gid}, not to {user}:{group}"
            elif more:
                problem = f"mode {stat.S_IMODE(st.st_mode):o}, its package has {stat.S_IMODE(mode):o}"
            else:
                return None
        return problem

    def entries(self):
        """Every path, but for /sysroot: it holds the ostree repository, whose
        objects are these same files."""
        for folder, dirs, names in os.walk(self.root):
            at = folder[len(self.root):]
            if at == "":
                dirs[:] = [d for d in dirs if d not in ("sysroot", "proc", "sys", "dev")]
            for name in names + dirs:
                yield f"{at}/{name}"


def capabilities(text):
    """The security.capability of a program whose package says TEXT, as
    "cap_net_raw,cap_setuid=ep" (version 2 of the kernel's format)."""
    if not text:
        return None
    names, flags = text.split("=")
    if set(flags) - {"e", "p"} or any(name not in CAPABILITIES for name in names.split(",")):
        return b"unknown"
    given = sum(1 << CAPABILITIES[name] for name in names.split(","))
    return (0x02000000 | ("e" in flags)).to_bytes(4, "little") + given.to_bytes(4, "little") + bytes(12)


def owned_file(tree, path, claims):
    """What is wrong with a path packages own: None, "changed" (its content is
    not the package's) or a sentence. Several packages may own it."""
    try:
        st = os.lstat(tree.root + path)
    except FileNotFoundError:
        if path.startswith(RUNTIME) or any(claim[3] & GHOST for claim in claims):
            return None
        if all(stat.S_ISDIR(claim[1] & 0xffff) for claim in claims):
            return None  # an empty directory is no harm missing
        return "missing"
    if stat.S_ISDIR(st.st_mode) or stat.S_ISREG(st.st_mode):
        # The group of a file somebody makes later may read it, not write it.
        made = any(claim[3] & GHOST for claim in claims) and not st.st_mode & 0o020
        who = os.stat_result((*st[:5], tree.superuser[1], *st[6:])) if made and st.st_gid < 1000 else st
        problem = tree.access(who, [(claim[1] & 0xffff, *claim[5:]) for claim in claims])
        if problem:
            return problem
    if stat.S_ISDIR(st.st_mode) and any(claim[3] & GHOST for claim in claims):
        return None
    problem = None
    for digest, mode, link, flags, caps, *_ in claims:
        mode &= 0xffff
        if stat.S_IFMT(mode) != stat.S_IFMT(st.st_mode):
            if stat.S_ISDIR(mode) and stat.S_ISLNK(st.st_mode) and os.readlink(tree.root + path) == LINKED.get(path):
                return None
            problem = "changed" if flags & GHOST else "not the kind of file its package has"
        elif stat.S_ISLNK(mode):
            target = os.readlink(tree.root + path)
            if target == link:
                return None
            problem = "changed" if flags & GHOST else f"links to {target}, its package to {link}"
        elif not stat.S_ISREG(mode):
            return None
        elif (os.getxattr(tree.root + path, "security.capability") if "security.capability" in os.listxattr(tree.root + path)
              else None) != capabilities(caps):
            problem = f"has other capabilities than its package gives ({caps or 'none'})"
        elif not flags & GHOST and tree.sha256(path) == digest:
            return None
        else:
            problem = "changed"
    return problem


IN_NO_PACKAGE = "in no package"


def loose_file(tree, path, pins, why, made_again):
    """What is wrong with a path no package vouches for (WHY says how), or
    None. MADE_AGAIN: its content is for the second half."""
    full = tree.root + path
    st = os.lstat(full)
    if stat.S_ISLNK(st.st_mode):
        # A link enables a service, or masks one: only the pinned ones.
        target = os.readlink(full)
        if made_again or pins.get(path) == f"-> {target}" or CACHED_LINK.fullmatch(f"{path} -> {target}"):
            return None
        return f"a link to {target}, {why}"
    if why == IN_NO_PACKAGE and path not in SERVICE_FOLDERS:
        problem = tree.access(st, [(st.st_mode & ~0o7022, "root", "root")])
        if problem:
            return problem
    if stat.S_ISDIR(st.st_mode) or made_again:
        return None
    if path in pins:
        return None if tree.sha256(path) == pins[path] else "not the file Fedora's recipe wrote when it was pinned"
    if not GENERATED.fullmatch(path):
        return why
    if not stat.S_ISREG(st.st_mode):
        return "not a regular file"
    with open(full, "rb") as f:
        start = f.read(4)
    if st.st_mode & 0o111 or start == b"\x7fELF" or start[:2] == b"#!":
        return f"a program, {why}"
    if path.endswith(("/group", "/gshadow")):
        with open(full, encoding="utf-8") as f:
            for line in f:
                if not line.rstrip("\n").endswith(":"):
                    return f"{line.split(':')[0]} has a member"
    if path.endswith(("/passwd", "/etc/shadow")):
        with open(full, encoding="utf-8") as f:
            for line in f:
                name, password, uid = (line.rstrip("\n").split(":") + ["", ""])[:3]
                if not password.startswith(("!", "*") if path == "/etc/shadow" else ("!", "*", "x")):
                    return f"{name} has a password, or none is asked"
                if path != "/etc/shadow" and uid == "0" and name != "root":
                    return f"{name} is a second root"
    for part, allowed, problem in (("tmpfiles.d/", AUTOVAR, "does more than make directories"),
                                   ("/os-release", OS_RELEASE, "more than a value")):
        if part in path:
            with open(full, encoding="utf-8") as f:
                for line in f:
                    if not allowed.fullmatch(line.rstrip("\n")):
                        return f"{problem}: {line.strip()[:80]}"
    return None


def check_image(tree, owned, pins):
    """(problems, files to make again). OWNED: {path: [(sha256, mode, link
    target, flags, capabilities, user, group), ...]}, with real paths; PINS: {path: sha256,
    or "-> " and the target of a link}."""
    problems, loose = [], []

    def one(item):
        return item[0], owned_file(tree, *item)

    with concurrent.futures.ThreadPoolExecutor() as pool:
        for path, problem in pool.map(one, owned.items(), chunksize=256):
            if problem == "changed":
                loose.append((path, "not what its package ships"))
            elif problem:
                problems.append(f"{path}: {problem}")
    changed = {path for path, _ in loose}
    loose += [(p, IN_NO_PACKAGE) for p in tree.entries() if tree.real(p) not in owned]
    again = {p for p, _ in loose if AGAIN.fullmatch(p) and (p in changed or not p.endswith(".pyc"))
             and not stat.S_ISDIR(os.lstat(tree.root + p).st_mode)}
    for path, why in loose:
        problem = loose_file(tree, path, pins, why, path in again)
        if problem:
            problems.append(f"{path}: {problem}")
    # A service nobody enables any more is a change too.
    problems += [f"{p}: gone, and Fedora's recipe makes it" for p in pins if not os.path.lexists(tree.root + p)]
    return sorted(problems), sorted(again)


def check_config(inspected):
    """What the image's configuration sets, but for a command and labels."""
    config = {**(inspected[0].get("Config") or {}), "Healthcheck": inspected[0].get("Healthcheck")}
    return [f"the image's configuration sets {key}: {str(value)[:80]}" for key, value in sorted(config.items())
            if value and key not in ("Cmd", "Labels")]


def undated(store):
    """A Java keystore without the date each certificate went in, and without
    the digest over it all."""
    out, at = store[:12], 12
    for _ in range(int.from_bytes(store[8:12])):
        date = at + 6 + int.from_bytes(store[at + 4:at + 6])
        size = date + 10 + int.from_bytes(store[date + 8:date + 10])
        end = size + 4 + int.from_bytes(store[size:size + 4])
        out += store[at:date] + store[date + 8:end]
        at = end
    return out + store[at:-20]


def check_made_again(paths, run=subprocess.run):
    """Make the certificates, dconf databases and schemas again, compare. Runs
    inside the image."""
    problems = []
    with tempfile.TemporaryDirectory() as tmp:
        certificates, schemas = "/etc/pki/ca-trust/extracted", "/usr/share/glib-2.0/schemas"
        os.mkdir(f"{tmp}/ca")
        for command in (["update-ca-trust", "extract", "--output", f"{tmp}/ca"],
                        ["glib-compile-schemas", f"--targetdir={tmp}", schemas],
                        *(["dconf", "compile", f"{tmp}/{os.path.basename(p)}", f"{p}.d"] for p in paths if p.startswith("/etc/dconf/"))):
            run(command, check=False, stderr=subprocess.DEVNULL)  # what it did not make is named below
        for path in paths:
            fresh = f"{tmp}/ca{path[len(certificates):]}" if path.startswith(certificates) else f"{tmp}/{os.path.basename(path)}"
            if not os.path.lexists(fresh):
                same = False
            elif os.path.islink(path) or os.path.islink(fresh):
                same = os.path.islink(path) and os.path.islink(fresh) and os.readlink(path) == os.readlink(fresh)
            else:
                with open(path, "rb") as old, open(fresh, "rb") as new:
                    old, new = old.read(), new.read()
                same = old == new or (path.endswith("/java/cacerts") and undated(old) == undated(new))
            if not same:
                problems.append(f"{path}: not what the image's own tools make")
    return problems


def check_bytecode(paths):
    """Compile the sources again, compare the code. Runs inside the image."""
    if os.path.exists(f"{sys.pycache_prefix or '/usr'}/lib"):
        return ["run with -X pycache_prefix=<a path that does not exist>: Python would load the files under check"]
    problems = []
    for path in paths:
        folder, name = os.path.split(path)
        m = re.fullmatch(rf"(.+)\.{re.escape(sys.implementation.cache_tag)}(?:\.opt-([12]))?\.pyc", name)
        source = f"{os.path.dirname(folder)}/{m[1]}.py" if m else ""
        if not os.path.isfile(source):
            problems.append(f"{path}: bytecode without its source")
            continue
        with open(path, "rb") as f:
            code = f.read()[16:]
        with open(source, "rb") as f:
            fresh = compile(f.read(), source, "exec", dont_inherit=True, optimize=int(m[2] or 0))
        try:
            same = marshal.loads(code) == fresh
        except (EOFError, ValueError, TypeError):
            same = False
        if not same:
            problems.append(f"{path}: not what {source} compiles to")
    return problems


def read_pins(data):
    """{path: sha256, or "-> " and the target of a link} from DIR's two lists."""
    pins = {}
    for name in ("files.sha256", "links"):
        with open(f"{data}/{name}", encoding="utf-8") as f:
            for line in f.read().splitlines():
                if line and not line.startswith("#"):
                    first, rest = line.split(None, 1)
                    pins.update({f"/{first}": rest} if name == "links" else {f"/{rest}": first})
    return pins


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = parser.add_subparsers(dest="mode", required=True)
    image = sub.add_parser("image")
    image.add_argument("root")
    image.add_argument("--inspect", required=True)
    image.add_argument("--key", required=True)
    image.add_argument("--data", required=True)
    image.add_argument("--again", required=True)
    sub.add_parser("again").add_argument("list")
    args = parser.parse_args()
    if args.mode == "again":
        with open(args.list, encoding="utf-8") as f:
            paths = f.read().splitlines()
        python = [p for p in paths if p.endswith(".pyc")]
        problems = check_bytecode(python) + check_made_again([p for p in paths if not p.endswith(".pyc")])
        done = f"{len(python)} Python files and {len(paths) - len(python)} others come out the same when made again"
    else:
        tree, owned, count, again = Tree(args.root), {}, 0, []
        try:
            for _, files in packages(args.root, args.key):
                count += 1
                for path, *claim in files:
                    owned.setdefault(tree.real(path), []).append(tuple(claim))
            problems, again = check_image(tree, owned, read_pins(args.data))
            with open(args.inspect, encoding="utf-8") as f:
                problems += check_config(json.load(f))
        except ValueError as e:
            problems = [str(e)]
        with open(args.again, "w", encoding="utf-8") as f:
            f.writelines(p + "\n" for p in again)
        done = (f"{count} packages signed with Fedora's key, {len(owned)} paths as their packages have them, "
                f"{len(again)} files left to make again")
    for problem in problems[:50]:
        print(problem)
    if problems:
        print(f"{len(problems)} problems: this is not the image Fedora's packages make")
        return 1
    print(done)
    return 0


if __name__ == "__main__":
    sys.exit(main())
