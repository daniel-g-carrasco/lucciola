"""Offline RPM series checks against throwaway Git trees."""

import runpy
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
review = runpy.run_path(str(root / ".github/scripts/review-patches.py"))
git, series, inspect = (review[k] for k in ("git", "series", "inspect"))
for folder, _, _ in review["PROJECTS"]:
    assert series(root / "lucciola" / folder)

with tempfile.TemporaryDirectory() as tmp:
    repo = Path(tmp)
    git(repo, "init", "-q")
    (repo / "a.spec").write_text("Patch10: b.patch\nPatch2: a.patch\n")
    for name, old, new in (("a", "initial", "first"), ("b", "first", "second")):
        (repo / f"{name}.patch").write_text(
            f"--- a/file\n+++ b/file\n@@ -1 +1 @@\n-{old}\n+{new}\n"
        )
    patches = series(repo)
    assert patches[0].name == "a.patch"
    for content, expected in (("initial", []), ("first", ["already present"]),
                              ("other", ["conflicts", "conflicts"])):
        (repo / "file").write_text(content + "\n")
        git(repo, "add", "file")
        tree = git(repo, "write-tree").stdout.strip()
        result = inspect(repo, tree, patches)
        assert len(result) == len(expected), result
        assert all(word in row for word, row in zip(expected, result)), result
        assert (repo / "file").read_text() == content + "\n"
    (repo / "untracked.patch").touch()
    try:
        series(repo)
    except ValueError:
        pass
    else:
        raise AssertionError("an undeclared patch must fail inventory")
print("patch review passed")
