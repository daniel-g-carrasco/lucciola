# Image security baseline

What `.github/scripts/scan-image-security.py` compares every built image
with (build.yml, step "Security scan of the image"). Each file is the
reviewed state of one category; a change to any of them is a security
decision and goes through a PR like code.

The scan reads the chunked image, the one that is pushed and signed (since
2026-10-20, review N3): the push step refuses a registry manifest whose
config is not the scanned image's. A build chunked with the rpm-ostree
fallback (a manual dispatch) keeps `/run` and reports buildah's resolv.conf
mount point there as new residue.

| file | content |
|---|---|
| `privileged.txt` | setuid / setgid files and files with capabilities |
| `writable.txt` | world-writable files and non-sticky dirs under usr and etc |
| `residue.txt` | entries left in run, tmp, var/tmp, the homes, root's home |
| `units.txt` | enabled systemd units (wants/requires/upholds links) |
| `configs/` | copies of security-relevant configuration files |
| `secrets-allow.txt` | the only exceptions to the secrets check, each with a reason |

The two Universal Blue keys under `configs/etc/pki/containers/` are also what
the build checks the base image's signature with
(`.github/scripts/resolve-base.sh`, register C22): accepting a new key here
is trusting it for the next build.

Secrets (private keys, tokens, ssh host keys, a set machine-id) have no
baseline: they fail the build on every event.

## When the scan reports drift

The scan runs where the image is built: on main (a push, the weekly
schedule, a dispatch). No pull request builds the image, so nothing here
fails a pull request (register C6, item E9).

- **A change of ours** (a new enabled unit, a privileged file, a watched
  configuration file) shows up at the first build after its merge. Add its
  lines here in the same pull request, by hand, with the reason.
- **On main** (usually a base-image update) the build goes on, so security
  updates are never held back, and the "Security baseline drift" issue gets
  the diff. Review each change against its source, then commit the accepted
  ones from the `security-baseline-proposed` artifact of that run in a PR:
  the artifact carries neither this file nor the comments of `residue.txt`,
  which stay.
