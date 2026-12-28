#!/usr/bin/env bash
# Components installed outside RPM reach the published SBOM (review N9,
# 2026-10-20), on a fake rootfs and a minimal syft-like SBOM:
#   - build_files/sbom-component.py records scrcpy (name, version, supplier,
#     download URL, the archive's sha256, licence, purl, CPE, every file
#     with sha1 and sha256);
#   - .github/scripts/sbom-add-components.py adds it to the SBOM: package
#     with all of that, CONTAINed by the described root, linked to syft's
#     entry for a file it already lists, adding the others;
#   - it refuses a record whose file no longer matches the image, and a
#     required component that is missing;
#   - the build records scrcpy, and which components must be there is the
#     list of the commit that was built (build_files/
#     sbom-required-components.txt), read by a step of each workflow that is
#     run here as it is written: on this tree it gives scrcpy and
#     game-devices-udev; on a tree from before the list, the kernel reserve
#     (which builds the commit of :stable with main's workflow) gives scrcpy
#     alone and the merge passes without the newer component, while a tree
#     that has the list and an image that lost a component still fails.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WRITE="$ROOT/build_files/sbom-component.py"
MERGE="$ROOT/.github/scripts/sbom-add-components.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=0
check() {  # check <name> <condition...>
  local name="$1"; shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$T/out" 2>/dev/null | tail -n 20 || true; fails=$((fails+1)); fi
}

R="$T/rootfs"
mkdir -p "$R/usr/lib/margine/scrcpy"
printf 'ELF stand-in' > "$R/usr/lib/margine/scrcpy/scrcpy"
printf 'server' > "$R/usr/lib/margine/scrcpy/scrcpy-server"
SHA="$(printf '9%.0s' {1..64})"
RC=0
python3 "$WRITE" --root "$R" --name scrcpy --version 5.0.1 --supplier "Organization: Genymobile" \
  --url https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/scrcpy-linux-x86_64-v5.0.1.tar.gz \
  --sha256 "$SHA" --license Apache-2.0 --purl pkg:github/Genymobile/scrcpy@v5.0.1 \
  --cpe "cpe:2.3:a:genymobile:scrcpy:5.0.1:*:*:*:*:*:*:*" /usr/lib/margine/scrcpy > "$T/out" 2>&1 || RC=$?
check "component recorded (rc $RC)" test -s "$R/usr/share/margine/sbom/scrcpy.spdx.json"

# A syft-like SBOM that already lists one of the two files.
cat > "$T/sbom.json" <<'JSON'
{"spdxVersion": "SPDX-2.3", "SPDXID": "SPDXRef-DOCUMENT", "name": "img",
 "packages": [{"name": "/rootfs", "SPDXID": "SPDXRef-DocumentRoot-Directory-rootfs"},
              {"name": "bash", "SPDXID": "SPDXRef-Package-rpm-bash", "versionInfo": "5.3"}],
 "files": [{"fileName": "/usr/lib/margine/scrcpy/scrcpy", "SPDXID": "SPDXRef-File-syft-1"}],
 "relationships": [{"spdxElementId": "SPDXRef-DOCUMENT", "relationshipType": "DESCRIBES",
                    "relatedSpdxElement": "SPDXRef-DocumentRoot-Directory-rootfs"}]}
JSON
cp "$T/sbom.json" "$T/s1.json"
RC=0; python3 "$MERGE" --rootfs "$R" --sbom "$T/s1.json" --require scrcpy > "$T/out" 2>&1 || RC=$?
check "merged (rc $RC)" [ "$RC" = 0 ]
python3 - "$T/s1.json" "$SHA" > "$T/out" 2>&1 <<'PY' && RC=0 || RC=$?
import json, sys
d = json.load(open(sys.argv[1])); sha = sys.argv[2]
bad = []
pk = [p for p in d["packages"] if p["name"] == "scrcpy"]
if len(pk) != 1:
    sys.exit(f"{len(pk)} scrcpy packages")
p = pk[0]
want = {"versionInfo": "5.0.1", "supplier": "Organization: Genymobile", "licenseDeclared": "Apache-2.0",
        "downloadLocation": "https://github.com/Genymobile/scrcpy/releases/download/v5.0.1/scrcpy-linux-x86_64-v5.0.1.tar.gz"}
bad += [f"{k}={p.get(k)!r}" for k, v in want.items() if p.get(k) != v]
if {"algorithm": "SHA256", "checksumValue": sha} not in p.get("checksums", []):
    bad.append("archive sha256 missing")
refs = {r["referenceType"]: r["referenceLocator"] for r in p.get("externalRefs", [])}
if refs.get("purl") != "pkg:github/Genymobile/scrcpy@v5.0.1" or not refs.get("cpe23Type", "").startswith("cpe:2.3:a:genymobile:scrcpy:5.0.1"):
    bad.append(f"refs {refs}")
rel = {(r["spdxElementId"], r["relationshipType"], r["relatedSpdxElement"]) for r in d["relationships"]}
if ("SPDXRef-DocumentRoot-Directory-rootfs", "CONTAINS", p["SPDXID"]) not in rel:
    bad.append("root does not CONTAIN the package")
if (p["SPDXID"], "CONTAINS", "SPDXRef-File-syft-1") not in rel:
    bad.append("package not linked to syft's entry for the binary")
server = [f for f in d["files"] if f["fileName"] == "/usr/lib/margine/scrcpy/scrcpy-server"]
if len(server) != 1 or (p["SPDXID"], "CONTAINS", server[0]["SPDXID"]) not in rel:
    bad.append("file syft did not list is not added and linked")
if len([f for f in d["files"] if f["fileName"] == "/usr/lib/margine/scrcpy/scrcpy"]) != 1:
    bad.append("the binary is listed twice")
ids = [x["SPDXID"] for x in d["packages"] + d["files"]]
if len(ids) != len(set(ids)):
    bad.append("duplicate SPDXIDs")
print("\n".join(bad) or "ok")
sys.exit(1 if bad else 0)
PY
check "SBOM: scrcpy with version, supplier, URL, sha256, licence, purl, CPE and its files" [ "$RC" = 0 ]

cp "$T/sbom.json" "$T/s2.json"
printf 'changed' > "$R/usr/lib/margine/scrcpy/scrcpy-server"
RC=0; python3 "$MERGE" --rootfs "$R" --sbom "$T/s2.json" > "$T/out" 2>&1 || RC=$?
check "a record that does not match the image is refused (rc $RC)" bash -c "[ '$RC' = 1 ] && cmp -s '$T/s2.json' '$T/sbom.json'"
rm -rf "$R/usr/share/margine/sbom"
cp "$T/sbom.json" "$T/s3.json"
RC=0; python3 "$MERGE" --rootfs "$R" --sbom "$T/s3.json" --require scrcpy > "$T/out" 2>&1 || RC=$?
check "a missing required component fails (rc $RC)" [ "$RC" = 1 ]
RC=0; python3 "$WRITE" --root "$R" --name scrcpy --version 1 --supplier x --url x --sha256 short \
  --license x --purl x /usr/lib/margine/scrcpy > "$T/out" 2>&1 || RC=$?
check "the writer refuses a checksum that is not a sha256 (rc $RC)" [ "$RC" != 0 ]

# The build and the workflows use them.
grep -q 'python3 /ctx/sbom-component.py --name scrcpy' "$ROOT/build_files/70-phone-cam/install.sh" > "$T/out" 2>&1 && RC=0 || RC=1
check "70-phone-cam records scrcpy" [ "$RC" = 0 ]
# --- which components must be there: the built commit's list -----------------------
LISTFILE="$ROOT/build_files/sbom-required-components.txt"
mapfile -t LISTED < <(grep -vE '^[[:space:]]*(#|$)' "$LISTFILE")
# What the build scripts record on every run: the call at the start of a line.
mapfile -t ALWAYS < <(grep -rhoE '^python3 /ctx/sbom-component\.py --name [A-Za-z0-9._-]+' "$ROOT/build_files" --include=install.sh | awk '{print $NF}' | LC_ALL=C sort -u)
check "the list names what the build records on every run, and nothing else (${ALWAYS[*]})" \
  [ "$(printf '%s\n' "${LISTED[@]}" | LC_ALL=C sort | tr '\n' ' ')" = "$(printf '%s\n' "${ALWAYS[@]}" | tr '\n' ' ')" ]
check "  scrcpy and game-devices-udev among them" bash -c '[[ " $1 " == *" scrcpy "* && " $1 " == *" game-devices-udev "* ]]' _ "${LISTED[*]}"

# The step of a workflow that says which components the commit must record,
# as written in the workflow, run in a tree; the names it gives in NAMES.
step_script() {  # step_script WORKFLOW: the run script of the step
  python3 -c '
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
runs = [s["run"] for j in wf["jobs"].values() for s in j.get("steps", []) if s.get("id") == "sbom_required"]
sys.exit("no single sbom_required step") if len(runs) != 1 else print(runs[0])' "$ROOT/.github/workflows/$1"
}
required_in() {  # required_in WORKFLOW TREE: rc in RC, names in NAMES
  RC=0; NAMES=""; : > "$T/ghout"
  step_script "$1" > "$T/step.sh"
  ( cd "$2" && GITHUB_OUTPUT="$T/ghout" bash "$T/step.sh" ) > "$T/out" 2>&1 || RC=$?
  NAMES="$(sed -n 's/^names=//p' "$T/ghout")"
}
# Three trees: this one; one from before the list and the game-devices step
# (the :stable of 2026-12-14, commit 48af96a); one whose list is empty.
NOW="$T/tree-now"; BEFORE="$T/tree-before"; EMPTY="$T/tree-empty"
mkdir -p "$NOW" "$BEFORE" "$EMPTY/build_files"
cp -R "$ROOT/build_files" "$NOW/"
cp -R "$ROOT/build_files" "$BEFORE/"; rm -r "$BEFORE/build_files/sbom-required-components.txt" "$BEFORE/build_files/65-game-devices"
printf '# nothing\n' > "$EMPTY/build_files/sbom-required-components.txt"

required_in build.yml "$NOW"
check "build.yml, this tree: scrcpy and game-devices-udev (rc $RC)" [ "$RC $NAMES" = "0 scrcpy game-devices-udev" ]
required_in build.yml "$BEFORE"
check "build.yml builds its own commit: a tree without the list fails (rc $RC)" [ "$RC" != 0 ]
required_in build.yml "$EMPTY"
check "build.yml: a list that names nothing fails (rc $RC)" [ "$RC" != 0 ]
required_in build-fedora-kernel.yml "$EMPTY"
check "the reserve: a list that names nothing fails (rc $RC)" [ "$RC" != 0 ]
required_in build-fedora-kernel.yml "$NOW"
check "the reserve, this tree: scrcpy and game-devices-udev (rc $RC)" [ "$RC $NAMES" = "0 scrcpy game-devices-udev" ]
NOW_NAMES="$NAMES"
required_in build-fedora-kernel.yml "$BEFORE"
check "the reserve, a tree from before the list: scrcpy alone (rc $RC)" [ "$RC $NAMES" = "0 scrcpy" ]
BEFORE_NAMES="$NAMES"

# The merge with those names, on the image each tree builds: scrcpy alone
# before, scrcpy and game-devices-udev now.
python3 "$WRITE" --root "$R" --name scrcpy --version 5.0.1 --supplier "Organization: Genymobile" --url https://example.invalid/s.tar.gz \
  --sha256 "$SHA" --license Apache-2.0 --purl pkg:github/Genymobile/scrcpy@v5.0.1 /usr/lib/margine/scrcpy > "$T/out" 2>&1
merge() {  # merge NAMES: rc in RC
  local n; local -a req=()
  for n in $1; do req+=(--require "$n"); done
  cp "$T/sbom.json" "$T/s4.json"; RC=0
  python3 "$MERGE" --rootfs "$R" --sbom "$T/s4.json" "${req[@]}" > "$T/out" 2>&1 || RC=$?
}
merge "$BEFORE_NAMES"
check "an image built from before the list passes the merge without game-devices-udev (rc $RC)" [ "$RC" = 0 ]
merge "$NOW_NAMES"
check "an image of this tree that lost game-devices-udev fails the merge (rc $RC)" \
  bash -c '[ "$1" = 1 ] && grep -q "required component game-devices-udev is not in the SBOM" "$2"' _ "$RC" "$T/out"
mkdir -p "$R/usr/lib/udev/rules.d"; printf '# rule\n' > "$R/usr/lib/udev/rules.d/71-valve-gdu.rules"
python3 "$WRITE" --root "$R" --name game-devices-udev --version 1.1 --supplier "Person: Fabian Bornschein" --url https://example.invalid/g.tar.gz \
  --sha256 "$SHA" --license MIT --purl pkg:generic/game-devices-udev@1.1 /usr/lib/udev/rules.d/71-valve-gdu.rules > "$T/out" 2>&1
merge "$NOW_NAMES"
check "  and passes with it (rc $RC)" [ "$RC" = 0 ]

for wf in build.yml build-fedora-kernel.yml; do
  check "$wf merges with the names of that step, and names no component itself" \
    bash -c 'grep -q "sbom-add-components.py --rootfs \"\$ROOTFS\"" "$1" && grep -q -- "--sbom sbom.spdx.json \"\${REQUIRE\[@\]}\"" "$1" &&
             grep -q "REQUIRED: \${{ steps.sbom_required.outputs.names }}" "$1" && ! grep -qE -- "--require (scrcpy|game-devices-udev)" "$1"' _ "$ROOT/.github/workflows/$wf"
done

[ "$fails" = 0 ] && echo "sbom-components: all checks passed" || { echo "sbom-components: $fails failed"; exit 1; }
