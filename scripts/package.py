"""Build a local universal DMG after the Swift and native panel checks pass."""
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

repo = Path(__file__).resolve().parents[1]
env = os.environ.copy()
env.setdefault("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")


def run(*args):
    subprocess.run(args, cwd=repo, env=env, check=True)


def main():
    run("xcrun", "swift", "test")
    run(sys.executable, "Tests/NativeSmoke/prepare.py", "--check-panel")
    with tempfile.TemporaryDirectory(prefix="repaste-package-") as tmp:
        archive = Path(tmp) / "Repaste.xcarchive"
        run("xcodebuild", "-quiet", "-project", "Repaste/Repaste.xcodeproj", "-scheme", "Repaste",
            "-configuration", "Release", "-destination", "generic/platform=macOS",
            "-archivePath", archive, "ONLY_ACTIVE_ARCH=NO", "ARCHS=arm64 x86_64", "archive")
        app = archive / "Products/Applications/Repaste.app"
        with (app / "Contents/Info.plist").open("rb") as f:
            version = plistlib.load(f)["CFBundleShortVersionString"]
        run("lipo", app / "Contents/MacOS/Repaste", "-verify_arch", "arm64", "x86_64")
        run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)
        content = Path(tmp) / "content"
        content.mkdir()
        run("ditto", app, content / app.name)
        (content / "Applications").symlink_to("/Applications")
        dmg = repo / f"Repaste-V{version}.dmg"
        run("hdiutil", "create", "-volname", f"Repaste {version}", "-fs", "HFS+", "-format", "UDZO",
            "-srcfolder", content, dmg)
        run("hdiutil", "verify", dmg)
        print(dmg)


if __name__ == "__main__":
    main()
