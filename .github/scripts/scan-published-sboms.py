#!/usr/bin/env python3
"""Rescan the signed inventories of published Lucciola images with Grype."""
import argparse
import json
import re
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPO = "ghcr.io/daniel-g-carrasco/lucciola"
KEY = ROOT / "secrets/cosign.pub"
SPDX_ARTIFACT = "application/vnd.spdx+json"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
RETAINED_TAGS = 2  # per channel, plus the current channel pointer


def command(*args):
    try:
        return subprocess.run(args, check=True, capture_output=True, text=True, timeout=180).stdout
    except subprocess.CalledProcessError as exc:
        raise RuntimeError(f"{args[0]} {args[1]} failed: {exc.stderr.strip()}") from exc


def read_json(*args):
    return json.loads(command(*args))


def published_digests(reserve):
    channels = ("stable", reserve)
    available = command("oras", "repo", "tags", REPO).splitlines()
    tags = list(channels)
    for channel in channels:
        dated = sorted((tag for tag in available if re.fullmatch(rf"{re.escape(channel)}\.[0-9]{{8}}", tag)),
                       reverse=True)
        tags.extend(dated[:RETAINED_TAGS])
    pinned = {}
    for tag in tags:
        try:
            digest = command("oras", "resolve", f"{REPO}:{tag}").strip()
            if not DIGEST.fullmatch(digest):
                raise ValueError("registry did not return a SHA-256 digest")
        except (RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
            # Keep scanning the other images, but make incomplete coverage visible.
            print(f"- {tag}: could not resolve digest ({exc})", flush=True)
            pinned.setdefault(None, []).append(tag)
            continue
        pinned.setdefault(digest, []).append(tag)
    return pinned


def fetch_sbom(digest, dest):
    """Accept only an image signature and a signed, directly attached SPDX inventory."""
    ref = f"{REPO}@{digest}"
    command("cosign", "verify", "--key", str(KEY), "--new-bundle-format=false", ref)
    found = read_json("oras", "discover", "--artifact-type", SPDX_ARTIFACT, "--format", "json", "--depth", "1", ref)
    errors = []
    for descriptor in found["referrers"]:
        artifact_digest = descriptor["digest"]
        if descriptor.get("artifactType") != SPDX_ARTIFACT or not DIGEST.fullmatch(artifact_digest):
            continue
        artifact = f"{REPO}@{artifact_digest}"
        try:
            manifest = read_json("oras", "manifest", "fetch", artifact)
            layers = manifest.get("layers", [])
            if (manifest.get("subject", {}).get("digest") != digest
                    or manifest.get("artifactType") != SPDX_ARTIFACT
                    or len(layers) != 1 or layers[0].get("mediaType") != "application/spdx+json"
                    or not DIGEST.fullmatch(layers[0].get("digest", ""))):
                raise RuntimeError("SPDX manifest has the wrong subject or content")
            command("cosign", "verify", "--key", str(KEY), artifact)
            command("oras", "blob", "fetch", f"{REPO}@{layers[0]['digest']}", "--output", str(dest))
            return
        except (RuntimeError, subprocess.TimeoutExpired, ValueError) as exc:
            errors.append(str(exc))
    raise RuntimeError(f"no valid signed SPDX inventory for {ref}: {'; '.join(errors) or 'no referrer'}")


def rpmvercmp(a, b):
    """rpm's version segment comparison (rpmvercmp in rpmio), for one of
    epoch-less version or release strings: -1, 0 or 1."""
    if a == b:
        return 0
    i = j = 0

    def alnum(c):
        return c.isascii() and c.isalnum()

    while i < len(a) or j < len(b):
        while i < len(a) and not alnum(a[i]) and a[i] not in "~^":
            i += 1
        while j < len(b) and not alnum(b[j]) and b[j] not in "~^":
            j += 1
        if (i < len(a) and a[i] == "~") or (j < len(b) and b[j] == "~"):
            if not (i < len(a) and a[i] == "~"):
                return 1
            if not (j < len(b) and b[j] == "~"):
                return -1
            i, j = i + 1, j + 1
            continue
        if (i < len(a) and a[i] == "^") or (j < len(b) and b[j] == "^"):
            if i >= len(a):
                return -1
            if j >= len(b):
                return 1
            if a[i] != "^":
                return 1
            if b[j] != "^":
                return -1
            i, j = i + 1, j + 1
            continue
        if i >= len(a) or j >= len(b):
            break
        numeric = a[i].isdigit()
        same = (lambda c: c.isascii() and c.isdigit()) if numeric else (lambda c: c.isascii() and c.isalpha())
        si, sj = i, j
        while i < len(a) and same(a[i]):
            i += 1
        while j < len(b) and same(b[j]):
            j += 1
        one, two = a[si:i], b[sj:j]
        if not two:
            return 1 if numeric else -1
        if numeric:
            one, two = one.lstrip("0"), two.lstrip("0")
            if len(one) != len(two):
                return 1 if len(one) > len(two) else -1
        if one != two:
            return 1 if one > two else -1
    if i >= len(a) and j >= len(b):
        return 0
    return 1 if i < len(a) else -1


def evr(text):
    """[epoch:]version[-release] -> (epoch, version, release)."""
    epoch, _, rest = text.rpartition(":")
    version, _, release = rest.partition("-")
    return int(epoch or 0), version, release


def newer(fixed, installed):
    """Whether the RPM EVR `fixed` is newer than `installed`, as dnf sees it."""
    (e1, v1, r1), (e2, v2, r2) = evr(fixed), evr(installed)
    if e1 != e2:
        return e1 > e2
    return rpmvercmp(v1, v2) > 0 or (rpmvercmp(v1, v2) == 0 and bool(r1 and r2) and rpmvercmp(r1, r2) > 0)


def high_advisories(data):
    """Grype's High and Critical matches, in two lists.

    actionable: RPMs for which the distribution has published a build that
    fixes the advisory and the image does not carry it (installed older than
    the fix, epoch included). That means the image is behind its repositories:
    a build that stopped, a promotion held back, a pinned package.
    other: every other High or Critical match, by package: Go modules and
    Python packages inside distribution RPMs, fixed upstream but not yet in a
    distribution build; matches without a distribution fix; matches by a
    generic CPE (the kernel). Those follow the distribution's cadence, and
    are reported without failing the scan.
    """
    actionable, other = set(), {}
    for match in data["matches"]:
        vulnerability, artifact = match["vulnerability"], match.get("artifact", {})
        severity, advisory = vulnerability["severity"], vulnerability["id"]
        if severity not in {"Critical", "High"}:
            continue
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:+-]*", advisory):
            raise ValueError("invalid advisory identifier in Grype report")
        name, installed = artifact.get("name", "?"), artifact.get("version", "")
        fix = vulnerability.get("fix") or {}
        fixes = [v for v in fix.get("versions") or [] if newer(v, installed)] if (
            artifact.get("type") == "rpm" and fix.get("state") == "fixed"
            and str(vulnerability.get("namespace", "")).startswith(("fedora:", "redhat:"))) else []
        if fixes:
            actionable.add((severity, advisory, name, installed, fixes[0]))
        else:
            other.setdefault(name, set()).add((severity, advisory))
    return sorted(actionable), other


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--digest", help="scan one retained Lucciola manifest by SHA-256")
    args = parser.parse_args()
    if args.digest and not DIGEST.fullmatch(args.digest):
        parser.error("--digest must be sha256: followed by 64 lower-case hex characters")

    print("## Published Lucciola advisory scan", flush=True)
    try:
        reserve = (ROOT / "build_files/system_files/usr/share/margine/kernel-reserve-tag").read_text().splitlines()[0]
        refs = {args.digest: ["requested digest"]} if args.digest else published_digests(reserve)
    except (RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
        print(f"Could not list published images: {exc}")
        return 1
    failed = None in refs
    for digest, tags in refs.items():
        if digest is None:
            continue
        print(f"\n### {', '.join(tags)}\n\n{REPO}@{digest}\n", flush=True)
        try:
            with tempfile.TemporaryDirectory() as work:
                sbom = Path(work) / "sbom.spdx.json"
                fetch_sbom(digest, sbom)
                actionable, other = high_advisories(read_json("grype", f"sbom:{sbom}", "-o", "json"))
        except (RuntimeError, ValueError, KeyError, subprocess.TimeoutExpired) as exc:
            print(f"No scan verdict: {exc}")
            failed = True
            continue
        # A dated tag the channel has moved past is a rollback point: newer
        # fixes are expected to be missing there, and the current image is
        # what counts. A requested digest counts as asked.
        current = bool(args.digest) or any(tag in ("stable", reserve) for tag in tags)
        if actionable:
            failed = failed or current
            print("Fixed in the distribution, not in this image" + (
                " (rebuild, or find what holds the update back):" if current
                else " (superseded by the channel's current image, reported only):"))
            for severity, advisory, name, installed, fixed in actionable:
                print(f"- {severity}: {advisory} in {name} {installed} (fixed in {fixed})")
        else:
            print("No High or Critical advisory that the distribution has fixed and this image lacks.")
        if other:
            count = sum(len(found) for found in other.values())
            by_package = sorted(other.items(), key=lambda item: (-len(item[1]), item[0]))
            print(f"\nOther High or Critical matches, following the distribution's cadence ({count}):")
            print(", ".join(f"{name} ({len(found)})" for name, found in by_package))
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
