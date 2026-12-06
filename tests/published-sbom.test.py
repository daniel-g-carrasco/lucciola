import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / ".github/scripts/scan-published-sboms.py"
spec = importlib.util.spec_from_file_location("scan_published_sboms", SCRIPT)
scan = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scan)

IMAGE = "sha256:" + "1" * 64
SBOM = "sha256:" + "2" * 64
OTHER = "sha256:" + "3" * 64
BLOB = "sha256:" + "4" * 64


def rpm_match(severity, ident, name, installed, fixed):
    fix = {"state": "fixed", "versions": [fixed]} if fixed else {"state": "not-fixed", "versions": []}
    return {"vulnerability": {"severity": severity, "id": ident, "namespace": "fedora:distro:fedora:45", "fix": fix},
            "artifact": {"name": name, "version": installed, "type": "rpm"}}


class PublishedInventoryTest(unittest.TestCase):
    def test_pins_aliases_to_one_scan_per_digest(self):
        tags = "stable.20261120\nstable.20261121\nfedora-kernel.20261121\npr-25"
        with patch.object(scan, "command", side_effect=[tags, IMAGE, IMAGE, IMAGE, OTHER, OTHER]):
            refs = scan.published_digests("fedora-kernel")
        self.assertEqual(refs, {IMAGE: ["stable", "fedora-kernel", "stable.20261121"],
                                OTHER: ["stable.20261120", "fedora-kernel.20261121"]})

    def test_signed_inventory_is_the_image_subject(self):
        discovered = {"referrers": [{"digest": SBOM, "artifactType": scan.SPDX_ARTIFACT}]}
        manifest = {"subject": {"digest": IMAGE}, "artifactType": scan.SPDX_ARTIFACT,
                    "layers": [{"digest": BLOB, "mediaType": "application/spdx+json"}]}
        with (tempfile.TemporaryDirectory() as work, patch.object(scan, "command") as run,
              patch.object(scan, "read_json", side_effect=[discovered, manifest]) as read):
            dest = Path(work) / "sbom.spdx.json"
            scan.fetch_sbom(IMAGE, dest)
            self.assertIn(("cosign", "verify", "--key", str(scan.KEY),
                           "--new-bundle-format=false", f"{scan.REPO}@{IMAGE}"),
                          [call.args for call in run.call_args_list])
            self.assertEqual(run.call_args_list[-1].args[:4],
                             ("oras", "blob", "fetch", f"{scan.REPO}@{BLOB}"))
            self.assertIn(f"{scan.REPO}@{SBOM}", read.call_args.args)
            manifest["subject"]["digest"] = OTHER
            run.reset_mock()
            read.side_effect = [discovered, manifest]
            with self.assertRaises(RuntimeError):
                scan.fetch_sbom(IMAGE, dest)
            self.assertFalse(any("blob" in call.args for call in run.call_args_list))

    def test_wrong_signature_stops_before_reading_inventory(self):
        with (patch.object(scan, "command", side_effect=RuntimeError("wrong key")),
              patch.object(scan, "read_json") as read):
            with self.assertRaisesRegex(RuntimeError, "wrong key"):
                scan.fetch_sbom(IMAGE, Path("unreachable.spdx.json"))
            read.assert_not_called()

    def test_older_digest_still_alerts_and_uses_its_own_inventory(self):
        advisory = {"matches": [rpm_match("High", "CVE-2099-1000", "openssl-libs", "1:3.5.1-1.fc45",
                                          "1:3.5.1-2.fc45")]}
        with (patch("sys.argv", ["scan-published-sboms.py", "--digest", OTHER]),
              patch.object(scan, "fetch_sbom") as fetch, patch.object(scan, "read_json", return_value=advisory),
              patch("builtins.print")):
            self.assertEqual(scan.main(), 1)
            self.assertEqual(fetch.call_args.args[0], OTHER)

    def test_only_a_distribution_fix_the_image_lacks_fails(self):
        data = {"matches": [
            # Fixed in Fedora, the image is older: actionable (twice, one entry).
            rpm_match("High", "CVE-2099-1000", "openssl-libs", "1:3.5.1-1.fc45", "1:3.5.1-2.fc45"),
            rpm_match("High", "CVE-2099-1000", "openssl-libs", "1:3.5.1-1.fc45", "1:3.5.1-2.fc45"),
            # A third-party build with a higher epoch than Fedora's fix
            # (negativo17's ffmpeg): dnf would not take Fedora's, not actionable.
            rpm_match("High", "CVE-2099-2000", "libavcodec", "1:9.0.2-3.fc45", "0:9.0.2-4.fc45"),
            # Fixed upstream in a Go module inside an RPM: the distribution's cadence.
            {"vulnerability": {"severity": "Critical", "id": "CVE-2099-3000", "namespace": "nvd:cpe",
                               "fix": {"state": "fixed", "versions": ["1.27.4"]}},
             "artifact": {"name": "stdlib", "version": "go1.27.3", "type": "go-module"}},
            # No distribution fix yet.
            rpm_match("Critical", "CVE-2099-4000", "glibc", "2.43-1.fc45", None),
            # Medium is not reported.
            rpm_match("Medium", "CVE-2099-5000", "bash", "5.3-1.fc45", "5.3-2.fc45"),
        ]}
        actionable, other = scan.high_advisories(data)
        self.assertEqual(actionable, [("High", "CVE-2099-1000", "openssl-libs", "1:3.5.1-1.fc45", "1:3.5.1-2.fc45")])
        self.assertEqual(other, {"libavcodec": {("High", "CVE-2099-2000")},
                                 "stdlib": {("Critical", "CVE-2099-3000")},
                                 "glibc": {("Critical", "CVE-2099-4000")}})
        with self.assertRaises(KeyError):
            scan.high_advisories({})

    def test_nothing_actionable_reports_and_passes(self):
        advisory = {"matches": [rpm_match("Critical", "CVE-2099-4000", "glibc", "2.43-1.fc45", None)]}
        with (patch("sys.argv", ["scan-published-sboms.py", "--digest", OTHER]),
              patch.object(scan, "fetch_sbom"), patch.object(scan, "read_json", return_value=advisory),
              patch("builtins.print") as out):
            self.assertEqual(scan.main(), 0)
        self.assertIn("glibc (1)", " ".join(str(call.args) for call in out.call_args_list))

    def test_a_superseded_dated_tag_reports_without_failing(self):
        lacking = {"matches": [rpm_match("High", "CVE-2099-1000", "dnsmasq", "2.93-2.fc45", "0:2.93-4.fc45")]}
        clean = {"matches": []}
        for current_lacks, want in ((False, 0), (True, 1)):
            reads = [lacking, clean] if current_lacks else [clean, lacking]
            with (patch("sys.argv", ["scan-published-sboms.py"]),
                  patch.object(scan, "published_digests", return_value={IMAGE: ["stable", "stable.20261206"],
                                                                         OTHER: ["stable.20261205"]}),
                  patch.object(scan, "fetch_sbom"), patch.object(scan, "read_json", side_effect=reads),
                  patch("builtins.print")):
                self.assertEqual(scan.main(), want, current_lacks)

    def test_rpm_version_order(self):
        for one, two, want in [("1.10", "1.9", 1), ("1.0~rc1", "1.0", -1), ("1.0^git1", "1.0", 1),
                               ("1.0^git1", "1.0.1", -1), ("1.01", "1.1", 0), ("3.fc45", "4.fc45", -1),
                               ("a", "1", -1), ("1.0.0", "1.0", 1)]:
            self.assertEqual(scan.rpmvercmp(one, two), want, (one, two))
        self.assertTrue(scan.newer("9.0.2-4.fc45", "9.0.2-3.fc45"))
        self.assertFalse(scan.newer("0:9.0.2-4.fc45", "1:9.0.2-3.fc45"))
        self.assertFalse(scan.newer("9.0.2-3.fc45", "9.0.2-3.fc45"))


if __name__ == "__main__":
    unittest.main()
