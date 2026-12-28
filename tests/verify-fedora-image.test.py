#!/usr/bin/env python3
"""The check of Fedora's unsigned image (.github/scripts/verify-fedora-image.py)
on a small tree: what is Fedora's passes, and each way to slip something in is
refused and named. The signatures are checked twice, with a made-up rpm module
and with the real one on the header of a package Fedora signed; the second
half is skipped where python3-rpm is not installed, unless RPM_REQUIRED is
set. The real image is the build's own run of it."""
import base64
import contextlib
import hashlib
import importlib.util
import io
import marshal
import os
import pathlib
import sqlite3
import subprocess
import sys
import tempfile
import types
import unittest
import unittest.mock

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPT = ROOT / ".github/scripts/verify-fedora-image.py"
spec = importlib.util.spec_from_file_location("verify", SCRIPT)
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)

REG, DIR, LNK, GHOST = 0o100000, 0o040000, 0o120000, verify.GHOST


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


class Image(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name)
        self.owned, self.pins = {}, {}
        (self.root / "usr/bin").mkdir(parents=True)
        (self.root / "bin").symlink_to("usr/bin")
        self.owned["/bin"] = [("", LNK | 0o777, "usr/bin", 0, "", "root", "root")]
        self.package("/usr/bin/tool", "tool", 0o755)
        self.package("/usr/lib/unit.service", "unit")
        self.write("/etc/shadow", "root:!locked::0:::::\nbin:*:1::::::\n")
        self.write("/etc/passwd", "root:x:0:0::/root:/bin/sh\nbin:x:1:1::/:/bin/sh\n")
        self.write("/usr/lib/recipe.conf", "recipe")
        self.pins["/usr/lib/recipe.conf"] = digest("recipe")
        self.link("/etc/systemd/system/a.wants/unit.service", "/usr/lib/unit.service")
        self.pins["/etc/systemd/system/a.wants/unit.service"] = "-> /usr/lib/unit.service"
        self.write("/etc/group", "root:x:0:\nwheel:x:10:\n")
        self.write("/usr/lib/tmpfiles.d/rpm-ostree-autovar.conf", "# made by a tool\nd /var/lib/x 0755 root root - -\n")

    def write(self, path, text, mode=0o644):
        p = self.root / path[1:]
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
        p.chmod(mode)

    def link(self, path, target):
        p = self.root / path[1:]
        p.parent.mkdir(parents=True, exist_ok=True)
        p.unlink(missing_ok=True)
        p.symlink_to(target)

    def package(self, path, text, mode=0o644, flags=0):
        self.write(path, text, mode)
        self.owned[path] = [(digest(text), REG | mode, "", flags, "", "root", "root")]

    def tree(self):
        return verify.Tree(str(self.root), (os.getuid(), os.getgid()))

    def problems(self):
        return verify.check_image(self.tree(), self.owned, self.pins)[0]

    def refused(self, path, *words):
        found = self.problems()
        self.assertEqual([p.split(":")[0] for p in found], [path], found)
        for word in words:
            self.assertIn(word, found[0])

    def test_as_its_packages_have_it(self):
        self.assertEqual(self.problems(), [])

    def test_changed_program(self):
        self.write("/usr/bin/tool", "other", 0o755)
        self.refused("/usr/bin/tool", "not what its package ships")

    def test_added_program(self):
        self.write("/usr/bin/added", "#!/bin/sh\n", 0o755)
        self.refused("/usr/bin/added", "in no package")

    def test_added_unit(self):
        self.write("/usr/lib/systemd/system/added.service", "[Service]\n")
        self.refused("/usr/lib/systemd/system/added.service", "in no package")

    def test_missing_file(self):
        (self.root / "usr/lib/unit.service").unlink()
        self.refused("/usr/lib/unit.service", "missing")

    def test_setuid(self):
        (self.root / "usr/bin/tool").chmod(0o4755)
        self.refused("/usr/bin/tool", "mode 4755")

    def test_folders_anyone_can_write_to(self):
        for path in ("/etc/systemd/system/a.service.d", "/usr/lib/fontconfig/cache"):
            with self.subTest(path):
                (self.root / path[1:]).mkdir(parents=True, exist_ok=True)
                self.assertEqual(self.problems(), [])
                (self.root / path[1:]).chmod(0o777)
                self.refused(path, "mode 777")
                (self.root / path[1:]).rmdir()

    def test_file_of_a_cache_anyone_can_write_to(self):
        self.write("/etc/pki/ca-trust/extracted/pem/x.pem", "x", 0o666)
        self.refused("/etc/pki/ca-trust/extracted/pem/x.pem", "mode 666")

    def test_secret_anyone_can_read(self):
        self.package("/etc/sudoers", "rules", 0o440)
        self.assertEqual(self.problems(), [])
        (self.root / "etc/sudoers").chmod(0o444)
        self.refused("/etc/sudoers", "mode 444, its package has 440")

    def test_folder_of_a_package(self):
        (self.root / "etc/sudoers.d").mkdir()
        self.owned["/etc/sudoers.d"] = [("", DIR | 0o750, "", 0, "", "root", "root")]
        self.assertEqual(self.problems(), [])
        (self.root / "etc/sudoers.d").chmod(0o757)
        self.refused("/etc/sudoers.d", "mode 757")

    def test_folder_that_became_a_link(self):
        self.owned["/usr/local"] = [("", DIR | 0o755, "", 0, "", "root", "root")]
        self.link("/usr/local", "../var/usrlocal")
        self.assertEqual(self.problems(), [])
        self.link("/usr/local", "../var/tmp")
        self.refused("/usr/local", "not the kind of file")

    def test_owners(self):
        """Files here are all of who runs the test, so the rule is asked directly."""
        self.write("/etc/passwd", "root:x:0:0::/root:/bin/sh\nmail:x:8:12::/:/bin/sh\nme:x:1000:1000::/:/bin/sh\n")
        self.write("/etc/group", "root:x:0:\nmail:x:12:\nme:x:1000:\n")
        tree = verify.Tree(str(self.root))
        for mode, uid, gid, claim, fine in (
                (REG | 0o644, 0, 0, (0o644, "root", "root"), True),
                (REG | 0o644, 1000, 0, (0o644, "root", "root"), False),
                (REG | 0o644, 0, 1000, (0o644, "root", "root"), False),
                (REG | 0o644, 1000, 1000, (0o644, "me", "me"), False),
                (REG | 0o660, 8, 12, (0o660, "mail", "mail"), True),
                (REG | 0o660, 0, 0, (0o660, "mail", "mail"), True),
                (REG | 0o664, 0, 0, (0o644, "root", "root"), True),   # root's own group
                (REG | 0o664, 0, 12, (0o644, "root", "mail"), False),
                (REG | 0o4755, 8, 0, (0o4755, "mail", "root"), True),
                (REG | 0o4755, 0, 0, (0o4755, "mail", "root"), False),  # it would run as root
                (REG | 0o2755, 0, 0, (0o2755, "root", "mail"), False),
                (DIR | 0o755, 0, 0, (0o700, "root", "root"), True),   # its files have their own modes
                (DIR | 0o1777, 0, 0, (0o1777, "root", "root"), True),
                (DIR | 0o777, 0, 0, (0o1777, "root", "root"), False)):  # anyone could remove another's files
            with self.subTest(mode=oct(mode), uid=uid, gid=gid, claim=claim):
                st = types.SimpleNamespace(st_mode=mode, st_uid=uid, st_gid=gid)
                self.assertEqual(tree.access(st, [claim]) is None, fine)

    def test_capabilities(self):
        """As the kernel stores them: newuidmap, suexec and clockdiff in Fedora's image."""
        for text, stored in (("cap_setuid=ep", "01000002800000"), ("cap_setgid,cap_setuid=ep", "01000002c00000"),
                             ("cap_net_raw=p", "00000002002000")):
            self.assertEqual(verify.capabilities(text).hex(), stored + "0" * 26)
        self.assertIsNone(verify.capabilities(""))
        self.assertEqual(verify.capabilities("cap_sys_admin=ep"), b"unknown")
        self.owned["/usr/bin/tool"] = [(digest("tool"), REG | 0o755, "", 0, "cap_setuid=ep", "root", "root")]
        self.refused("/usr/bin/tool", "other capabilities")

    def test_link_elsewhere(self):
        (self.root / "usr/bin/sh").symlink_to("/tmp/evil")
        self.owned["/usr/bin/sh"] = [("", LNK | 0o777, "bash", 0, "", "root", "root")]
        self.refused("/usr/bin/sh", "links to /tmp/evil")

    def test_file_replaced_by_link(self):
        (self.root / "usr/bin/tool").unlink()
        (self.root / "usr/bin/tool").symlink_to("other")
        self.refused("/usr/bin/tool", "not the kind of file")

    def test_program_where_a_cache_goes(self):
        for name, text, mode in (("script", "#!/bin/sh\n", 0o644), ("binary", "\x7fELF", 0o644), ("executable", "x", 0o755)):
            with self.subTest(name):
                self.write("/etc/ld.so.cache", text, mode)
                self.refused("/etc/ld.so.cache", "a program")

    def test_generated_ghost_of_a_package(self):
        self.package("/etc/ld.so.cache", "", flags=GHOST)
        self.write("/etc/ld.so.cache", "made by ldconfig")
        self.assertEqual(self.problems(), [])

    def test_ghost_no_tool_generates(self):
        self.package("/etc/ld.so.preload", "", flags=GHOST)
        self.write("/etc/ld.so.preload", "/tmp/evil.so")
        self.refused("/etc/ld.so.preload", "not what its package ships")

    def test_recipe_file_changed(self):
        self.write("/usr/lib/recipe.conf", "another")
        self.refused("/usr/lib/recipe.conf", "when it was pinned")

    def test_recipe_file_gone(self):
        (self.root / "usr/lib/recipe.conf").unlink()
        self.refused("/usr/lib/recipe.conf", "gone")

    def test_link_that_enables_a_service(self):
        self.link("/etc/systemd/system/a.wants/debug-shell.service", "/usr/lib/unit.service")
        self.refused("/etc/systemd/system/a.wants/debug-shell.service", "a link to /usr/lib/unit.service")

    def test_link_that_masks_a_service(self):
        self.link("/etc/systemd/system/firewalld.service", "/dev/null")
        self.refused("/etc/systemd/system/firewalld.service", "a link to /dev/null")

    def test_pinned_link_changed_or_gone(self):
        enabled = "/etc/systemd/system/a.wants/unit.service"
        self.link(enabled, "/dev/null")
        self.refused(enabled, "a link to /dev/null")
        (self.root / enabled[1:]).unlink()
        self.refused(enabled, "gone")

    def test_link_a_package_leaves_open(self):
        self.link("/usr/bin/choice", "/etc/alternatives/other")
        self.owned["/usr/bin/choice"] = [("", LNK | 0o777, "", GHOST, "", "root", "root")]
        self.refused("/usr/bin/choice", "a link to /etc/alternatives/other")

    def test_links_of_a_cache(self):
        self.link("/usr/lib/fontconfig/cache/a.cache-10", "a.cache-12")
        self.link("/etc/pki/tls/certs/a.0", "/etc/pki/ca-trust/extracted/pem/directory-hash/A.pem")
        self.assertEqual(self.problems(), [])
        self.link("/etc/pki/tls/certs/a.0", "/tmp/A.pem")
        self.refused("/etc/pki/tls/certs/a.0", "a link to /tmp/A.pem")

    def test_settings_that_decide_who_gets_in(self):
        for path in ("/etc/authselect/system-auth", "/etc/selinux/config", "/etc/crypto-policies/config"):
            with self.subTest(path):
                self.write(path, "anything")
                self.refused(path, "in no package")
                (self.root / path[1:]).unlink()

    def test_what_is_made_again_is_left_for_the_second_half(self):
        paths = ["/etc/dconf/db/local", "/etc/pki/ca-trust/extracted/pem/x.pem", "/usr/share/glib-2.0/schemas/gschemas.compiled"]
        for path in paths:
            self.write(path, "made by a tool")
        self.assertEqual(verify.check_image(self.tree(), self.owned, self.pins), ([], paths))

    def test_accounts(self):
        for path, text, words in (
                ("/etc/group", "root:x:0:\nwheel:x:10:nobody\n", "wheel has a member"),
                ("/etc/shadow", "root:$6$salt$hash:1::::::\n", "root has a password"),
                ("/etc/shadow", "root::1::::::\n", "root has a password, or none is asked"),
                ("/etc/passwd", "root:x:0:0::/:/bin/sh\nx:x:0:0::/:/bin/sh\n", "x is a second root")):
            with self.subTest(text):
                before = (self.root / path[1:]).read_text()
                self.write(path, text)
                self.refused(path, words)
                self.write(path, before)

    def test_tmpfiles_that_write(self):
        self.write("/usr/lib/tmpfiles.d/rpm-ostree-autovar.conf", "f /etc/cron.d/x 0644 root root - job\n")
        self.refused("/usr/lib/tmpfiles.d/rpm-ostree-autovar.conf", "more than make directories")

    def test_os_release_is_values(self):
        fine = 'NAME="Fedora Linux"\nID=fedora\nVERSION_CODENAME=""\nOSTREE_VERSION=\'45.1\'\n\n'
        self.write("/usr/lib/os-release", fine)
        self.assertEqual(self.problems(), [])
        for line in ("curl x | sh", 'NAME="$(id)"', "NAME=`id`", "ID=fedora; id", 'NAME="a" id'):
            with self.subTest(line):
                self.write("/usr/lib/os-release", f"{fine}{line}\n")
                self.refused("/usr/lib/os-release", "more than a value")

    def test_configuration_of_the_image(self):
        plain = {"Cmd": ["/usr/bin/bash"], "Labels": {"containers.bootc": "1"}, "Env": None}
        self.assertEqual(verify.check_config([{"Config": plain, "Healthcheck": None}]), [])
        for key, value in (("Env", ["BASH_ENV=/etc/x"]), ("OnBuild", ["RUN id"]), ("User", "bin")):
            with self.subTest(key):
                self.assertIn(f"sets {key}", verify.check_config([{"Config": {**plain, key: value}}])[0])

    def test_links_never_lead_out_of_the_image(self):
        (self.root / "lib").symlink_to("/../../usr/lib")
        self.assertEqual(verify.Tree(str(self.root)).real("/lib/unit.service"), "/usr/lib/unit.service")

    def test_bytecode_is_left_for_the_second_half(self):
        self.package("/usr/lib/python/__pycache__/m.pyc", "code")
        self.write("/usr/lib/python/__pycache__/m.pyc", "compiled again")
        problems, again = verify.check_image(self.tree(), self.owned, self.pins)
        self.assertEqual((problems, again), ([], ["/usr/lib/python/__pycache__/m.pyc"]))

    def test_bytecode_in_no_package(self):
        self.write("/usr/lib/python/__pycache__/m.pyc", "x")
        self.refused("/usr/lib/python/__pycache__/m.pyc", "in no package")


class Bytecode(unittest.TestCase):
    def run_check(self, compiled, prefix="/nonexistent"):
        with tempfile.TemporaryDirectory() as tmp:
            cache = pathlib.Path(tmp, "__pycache__")
            cache.mkdir()
            pathlib.Path(tmp, "m.py").write_text("x = 1\n")
            pyc = cache / f"m.{sys.implementation.cache_tag}.opt-1.pyc"
            pyc.write_bytes(bytes(16) + marshal.dumps(compile(compiled, "elsewhere/m.py", "exec")))
            pathlib.Path(tmp, "list").write_text(f"{pyc}\n")
            # The tools of the image, which this machine may not have.
            for tool in ("update-ca-trust", "glib-compile-schemas"):
                pathlib.Path(tmp, tool).symlink_to("/usr/bin/true")
            return subprocess.run([sys.executable, "-I", "-S", "-X", f"pycache_prefix={prefix}", SCRIPT, "again", f"{tmp}/list"],
                                  capture_output=True, text=True, check=False, env={"PATH": tmp})

    def test_same_code(self):
        self.assertEqual(self.run_check("x = 1\n").returncode, 0)

    def test_other_code(self):
        r = self.run_check("x = 2\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("not what", r.stdout)

    def test_a_python_that_reads_the_files_under_check(self):
        self.assertEqual(self.run_check("x = 1\n", prefix="").returncode, 1)


def keystore(date, *certificates):
    """A Java keystore: each certificate goes in with a DATE. The last 20 bytes
    are the digest, which changes with it; nobody reads it here."""
    out = b"\xfe\xed\xfe\xed" + (2).to_bytes(4) + len(certificates).to_bytes(4)
    for c in certificates:
        out += (2).to_bytes(4) + len(c).to_bytes(2) + c + date.to_bytes(8) + (5).to_bytes(2) + b"X.509" + len(c).to_bytes(4) + c
    return out + bytes([date]) * 20


class MadeAgain(unittest.TestCase):
    """check_made_again() with stand-ins for the image's tools: they make what
    MAKES says, where the real ones would."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = tmp.name

    def problems(self, path, has, makes):
        def tools(command, **_):
            out = {"update-ca-trust": command[-1], "glib-compile-schemas": command[1].removeprefix("--targetdir="),
                   "dconf": os.path.dirname(command[2])}[command[0]]
            tool = {"/etc/pki": "update-ca-trust", "/etc/dco": "dconf", "/usr/sha": "glib-compile-schemas"}[path[:8]]
            if tool == command[0] and makes is not None:
                made = pathlib.Path(out, path.removeprefix("/etc/pki/ca-trust/extracted/") if tool == "update-ca-trust" else os.path.basename(path))
                made.parent.mkdir(parents=True, exist_ok=True)
                made.write_bytes(makes)
        here = pathlib.Path(self.root, "has")
        here.write_bytes(has)
        # The paths are absolute ones of the image: open() sees them here.
        real = open
        with unittest.mock.patch("builtins.open", lambda f, *a, **k: real(here if f == path else f, *a, **k)):
            return verify.check_made_again([path], run=tools)

    def test_the_same(self):
        for path in ("/etc/dconf/db/local", "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",
                     "/usr/share/glib-2.0/schemas/gschemas.compiled"):
            with self.subTest(path):
                self.assertEqual(self.problems(path, b"x", b"x"), [])
                self.assertEqual(self.problems(path, b"x", b"y"), [f"{path}: not what the image's own tools make"])
                self.assertEqual(self.problems(path, b"x", None), [f"{path}: not what the image's own tools make"])

    def test_a_java_keystore_but_for_its_dates(self):
        path = "/etc/pki/ca-trust/extracted/java/cacerts"
        self.assertEqual(self.problems(path, keystore(1, b"one", b"two"), keystore(2, b"one", b"two")), [])
        self.assertEqual(len(self.problems(path, keystore(1, b"one", b"evil"), keystore(1, b"one"))), 1)
        self.assertEqual(len(self.problems(path, keystore(1, b"evil"), keystore(1, b"good"))), 1)


class Packages(unittest.TestCase):
    """packages() against a stand-in for rpm: a header is a name; the key signs
    all but "stranger"; "unsigned" has no signature and "inside" has it in the
    part it should sign, and like the real one hdrCheck() minds neither; the
    signed part of "padded" differs from the whole."""

    def setUp(self):
        class Error(Exception):
            pass

        class Header(dict):
            def __init__(self, blob):
                name = blob.decode()
                super().__init__(name=name.split(":")[0], evr="1-1", filenames=["/usr/bin/x"], filedigestalgo=8,
                                 filedigests=["false" if name == "padded" else "true"], filemodes=[REG | 0o755],
                                 filelinktos=[""], fileflags=[0], filecaps=[], fileusername=["root"], filegroupname=["root"])
                self["immutable"] = f"{name}:signed".encode()
                inside = name.endswith(":signed")
                self["signature"] = b"" if name == "unsigned" or (inside and not name.startswith("inside")) else b"s"

        class Transaction:
            def setKeyring(self, ring):
                assert ring.keys == [b"the key"]

            def setVSFlags(self, flags):
                assert flags == 0

            def hdrCheck(self, blob):
                if blob == b"stranger":
                    raise Error("public key not available")

        class Ring:
            def __init__(self):
                self.keys = []
                self.addKey = self.keys.append

        sys.modules["rpm"] = types.SimpleNamespace(TransactionSet=Transaction, keyring=Ring, pubkey=lambda b: b,
                                                   hdr=Header, error=Error, RPMTAG_HEADERIMMUTABLE="immutable", RPMTAG_RSAHEADER="signature")
        self.addCleanup(sys.modules.pop, "rpm")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = pathlib.Path(tmp.name)
        (self.root / "usr/share/rpm").mkdir(parents=True)
        (self.root / "key").write_bytes(b"the key")

    def packages(self, *names):
        path = self.root / "usr/share/rpm/rpmdb.sqlite"
        path.unlink(missing_ok=True)
        with contextlib.closing(sqlite3.connect(path)) as db:
            db.execute("create table Packages (hnum integer, blob blob)")
            db.executemany("insert into Packages values (0, ?)", [(n.encode(),) for n in names])
            db.commit()
        return dict(verify.packages(str(self.root), self.root / "key"))

    def test_signed(self):
        self.assertEqual(list(self.packages("bash", "sed")), ["bash-1-1", "sed-1-1"])

    def test_not_signed_by_fedora(self):
        with self.assertRaisesRegex(ValueError, "stranger-1-1: public key not available"):
            self.packages("bash", "stranger")

    def test_no_signature_where_rpm_reads_it(self):
        for name in ("unsigned", "inside"):
            with self.subTest(name), self.assertRaisesRegex(ValueError, f"{name}-1-1: no signature"):
                self.packages("bash", name)

    def test_an_imported_key(self):
        with self.assertRaisesRegex(ValueError, "gpg-pubkey-1-1: a key imported"):
            self.packages("bash", "gpg-pubkey")

    def test_only_the_signed_part_of_a_header_counts(self):
        self.assertEqual(self.packages("padded")["padded-1-1"][0][1], "true")

    def test_an_unsigned_package_fails_the_run(self):
        with self.assertRaises(ValueError):
            self.packages("unsigned")
        sys.argv = ["verify", "image", str(self.root), "--inspect", os.devnull, "--key", str(self.root / "key"),
                    "--data", str(ROOT / ".github/fedora-image"), "--again", str(self.root / "out")]
        with contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(verify.main(), 1)
        self.assertIn("unsigned-1-1: no signature", out.getvalue())


try:
    import rpm as real_rpm
except ImportError:
    real_rpm = None


@unittest.skipUnless(real_rpm or os.environ.get("RPM_REQUIRED"), "python3-rpm is not installed")
class RealHeader(unittest.TestCase):
    """packages() with the real rpm on the header of efi-filesystem 6-6.fc45,
    as Fedora's image has it in its database: 70 entries of 16 bytes (tag,
    type, offset, count), then the data."""

    def setUp(self):
        self.blob = base64.b64decode((ROOT / "tests/fixtures/efi-filesystem.header.b64").read_text())
        self.key = next((ROOT / ".github/fedora-image").glob("RPM-GPG-KEY-*"))

    def packages(self, blob):
        with tempfile.TemporaryDirectory() as tmp:
            os.makedirs(f"{tmp}/usr/share/rpm")
            with contextlib.closing(sqlite3.connect(f"{tmp}/usr/share/rpm/rpmdb.sqlite")) as db:
                db.execute("create table Packages (hnum integer, blob blob)")
                db.execute("insert into Packages values (0, ?)", (blob,))
                db.commit()
            return dict(verify.packages(tmp, self.key))

    def entry(self, tag):
        return next(at for at in range(8, 8 + 16 * int.from_bytes(self.blob[:4]), 16) if int.from_bytes(self.blob[at:at + 4]) == tag)

    def test_signed(self):
        self.assertIn("/boot/efi", [path for path, *_ in next(iter(self.packages(self.blob).values()))])

    def test_signature_spoiled(self):
        at = 8 + 16 * int.from_bytes(self.blob[:4]) + int.from_bytes(self.blob[self.entry(268) + 8:][:4]) + 100
        with self.assertRaisesRegex(ValueError, "signature"):
            self.packages(self.blob[:at] + bytes([self.blob[at] ^ 1]) + self.blob[at + 1:])

    def test_signature_taken_away(self):
        """Its tag, and the one rpm 6 adds, renamed to tags that say nothing."""
        blob = bytearray(self.blob)
        for tag, other in ((268, 1000268), (278, 1000278)):
            with contextlib.suppress(StopIteration):
                blob[self.entry(tag):self.entry(tag) + 4] = other.to_bytes(4)
        with self.assertRaisesRegex(ValueError, "no signature"):
            self.packages(bytes(blob))


class Data(unittest.TestCase):
    def test_a_key_for_the_release_the_tree_builds_on(self):
        release = (ROOT / "build_files/11-fedora-release-gate/expected-release").read_text().strip()
        key = ROOT / f".github/fedora-image/RPM-GPG-KEY-fedora-{release}-primary"
        self.assertIn("BEGIN PGP PUBLIC KEY BLOCK", key.read_text())

    def test_the_two_lists(self):
        pins = verify.read_pins(ROOT / ".github/fedora-image")
        self.assertEqual(pins["/etc/pam.d/system-auth"], "-> /etc/authselect/system-auth")
        self.assertRegex(pins["/etc/authselect/system-auth"], "^[0-9a-f]{64}$")


if __name__ == "__main__":
    unittest.main()
