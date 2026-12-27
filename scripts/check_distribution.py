"""Check actual package contents and preserve the pinned core attribution."""
import os
import re
import subprocess
from pathlib import Path
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
core = Path(os.environ.get("MOON_HOME", Path.home() / ".moon")) / "lib/core"
notice = (ROOT / "NOTICE").read_text(encoding="utf-8")
assert (core / "NOTICE").read_text(encoding="utf-8") in notice, "Core NOTICE changed"
assert (ROOT / "licenses/moonbit-core-LICENSE").read_text(encoding="utf-8") == (core / "LICENSE").read_text(encoding="utf-8"), "Apache license text differs"
manifest = (ROOT / "moon.mod").read_text(encoding="utf-8")
version = re.search(r'^version = "([^"]+)"', manifest, re.M)[1]
subprocess.run(["moon", "package"], cwd=ROOT, check=True)
archive = ROOT / "_build/publish" / f"Charles67676767-MoonDhall-{version}.zip"
with ZipFile(archive) as package:
    for name in ["LICENSE", "NOTICE", "SOURCES.md", "licenses/moonbit-core-LICENSE"]:
        assert package.read(name) == (ROOT / name).read_bytes(), f"Missing or altered {name}"
    for name in ("service", "dev", "test", "prod"):
        example = f"examples/deploy/{name}.dhall"
        assert package.read(example) == (ROOT / example).read_bytes(), example
    page = package.read("examples/browser/index.html").decode("utf-8")
    assert 'href="../../LICENSE"' in page and 'href="../../NOTICE"' in page
    assert not any(name.startswith(".local/") for name in package.namelist())
    assert not any("__pycache__" in Path(name).parts or name.endswith((".pyc", ".pyo"))
                   for name in package.namelist())
print("Distribution license and attribution checks passed")
