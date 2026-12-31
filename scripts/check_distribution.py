"""Check actual package contents and preserve the pinned core attribution."""
import os
import re
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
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
    readme = package.read("README.md").decode("utf-8")
    assert f"moon add Charles67676767/MoonDhall@{version}" in readme
    page = package.read("examples/browser/index.html").decode("utf-8")
    assert 'href="../../LICENSE"' in page and 'href="../../NOTICE"' in page
    assert not any(name.startswith(".local/") for name in package.namelist())
    assert not any("__pycache__" in Path(name).parts or name.endswith((".pyc", ".pyo"))
                   for name in package.namelist())
print("Distribution license and attribution checks passed")

# Run the exact package and source blocks shipped in the library quickstart.
section = readme.split("## 作为库使用", 1)[1].split("| API |", 1)[0]
pkg, source, expected = re.findall(r"```(?:text|mbt)\n(.*?)```", section, re.S)
with TemporaryDirectory(prefix="quickstart", dir=ROOT / "examples") as directory:
    example = Path(directory)
    (example / "moon.pkg").write_text(pkg, encoding="utf-8")
    (example / "main.mbt").write_text(source, encoding="utf-8")
    actual = subprocess.check_output(
        ["moon", "run", str(example.relative_to(ROOT)), "--deny-warn"],
        cwd=ROOT, text=True, encoding="utf-8")
    assert actual == expected, (actual, expected)
print("README quickstart output verified")
