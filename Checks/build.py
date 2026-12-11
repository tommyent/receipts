"""Exercise fresh bundle replacement without touching the installed app."""
import hashlib
import os
import json
import plistlib
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
scratch = Path(tempfile.mkdtemp(prefix="bundle-check.", dir=root / ".build"))
app = scratch / "Receipts.app"
shutil.copytree(root / "dist/Receipts.app", app, symlinks=True)
marker = app / "Contents/Resources/stale-check.txt"
marker.write_text("Synthetic leftover from a previous build.\n")
binary = app / "Contents/MacOS/Receipts"
before = hashlib.sha256(binary.read_bytes()).digest()

# A failed compile must leave the existing output usable.
tools = scratch / "failing-tools"
tools.mkdir()
compiler = tools / "swiftc"
compiler.write_text("#!/bin/sh\nexit 17\n")
compiler.chmod(0o755)
failed = subprocess.run(["zsh", "scripts/build.sh", str(app)], cwd=root,
                        env={**os.environ, "PATH": str(tools) + os.pathsep + os.environ["PATH"]},
                        capture_output=True, text=True)
assert failed.returncode != 0 and marker.is_file()
assert hashlib.sha256(binary.read_bytes()).digest() == before

subprocess.run(["zsh", "scripts/build.sh", str(app)], cwd=root, check=True)
assert not marker.exists(), "a fresh build must not carry old resources"
expected = {"register.mp3", "AppIcon.icns", "Assets.car", "LobeHub-LICENSE.txt", "Zstandard-LICENSE.txt"} | {p.name for p in (root / "Support/Icons").glob("*.svg")}
expected.add("Receipts-LICENSE.txt")
assert (app / "Contents/Resources/Receipts-LICENSE.txt").read_bytes() == (root / "LICENSE").read_bytes()
assert (app / "Contents/Resources/LobeHub-LICENSE.txt").read_bytes() == (root / "Support/LobeHub-LICENSE.txt").read_bytes()
assert (app / "Contents/Resources/Zstandard-LICENSE.txt").read_bytes() == (root / "Sources/zstd/LICENSE").read_bytes()
assert {p.name for p in (app / "Contents/Resources").iterdir()} == expected
assert {p.name for p in (app / "Contents/MacOS").iterdir()} == {"Receipts"}
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
assert info["CFBundleIconFile"] == info["CFBundleIconName"] == "AppIcon"
assets = json.loads(subprocess.check_output(["xcrun", "assetutil", "--info", str(app / "Contents/Resources/Assets.car")]))
stacks = [a for a in assets if a.get("AssetType") == "IconImageStack" and a.get("Name") == "AppIcon"]
assert {a["Appearance"] for a in stacks} == {"NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable"}
groups = [a for a in assets if a.get("AssetType") == "IconGroup" and
          any(layer.get("Name") == "AppIcon_Assets/Folded-R" for layer in a.get("Layers", []))]
assert {group["Appearance"] for group in groups} == {stack["Appearance"] for stack in stacks}
colors = {a["Name"]: a["Color components"] for a in assets if a.get("AssetType") == "Color"}
for stack in stacks:
    if stack["Appearance"] in {"NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"}:
        background = colors[stack["Layers"][0]["Name"]]
        assert len(background) == 4 and all(abs(channel - 44 / 255) < 0.001 for channel in background[:3])
        assert background[3] == 1
subprocess.run(["codesign", "--verify", "--strict", str(app)], check=True)
print("Bundle checks passed: safe rebuilds, current resources and folded-paper app icon.")
