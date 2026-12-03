"""Build the universal DMG and signed Sparkle feed for a GitHub release."""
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
        derived = repo / "build/updater"
        run("xcodebuild", "-quiet", "-project", "Repaste/Repaste.xcodeproj", "-scheme", "Repaste",
            "-configuration", "Release", "-destination", "generic/platform=macOS",
            "-derivedDataPath", derived,
            "-archivePath", archive, "ONLY_ACTIVE_ARCH=NO", "ARCHS=arm64 x86_64", "archive")
        # Export signs the embedded Sparkle helpers and XPC services as well as the host.
        options = Path(tmp) / "ExportOptions.plist"
        options.write_bytes(plistlib.dumps({"method": "debugging"}))
        export = Path(tmp) / "export"
        run("xcodebuild", "-quiet", "-exportArchive", "-archivePath", archive,
            "-exportOptionsPlist", options, "-exportPath", export)
        app = export / "Repaste.app"
        with (app / "Contents/Info.plist").open("rb") as f:
            info = plistlib.load(f)
        version = info["CFBundleShortVersionString"]
        tools = derived / "SourcePackages/artifacts/sparkle/Sparkle/bin"
        account = info["CFBundleIdentifier"]
        public_key = subprocess.check_output([tools / "generate_keys", "--account", account, "-p"], text=True).strip()
        if public_key != info["SUPublicEDKey"]:
            sys.exit("The Repaste signing key does not match the public key embedded in the app.")
        run("lipo", app / "Contents/MacOS/Repaste", "-verify_arch", "arm64", "x86_64")
        run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)
        content = Path(tmp) / "content"
        content.mkdir()
        run("ditto", app, content / app.name)
        (content / "Applications").symlink_to("/Applications")
        staging = Path(tmp) / "updates"
        staging.mkdir()
        dmg = staging / f"Repaste-V{version}.dmg"
        destination = repo / dmg.name
        if destination.exists():
            sys.exit(f"DMG already exists: {destination}")
        run("hdiutil", "create", "-volname", f"Repaste {version}", "-fs", "HFS+", "-format", "UDZO",
            "-srcfolder", content, dmg)
        run("hdiutil", "verify", dmg)
        release_url = f"https://github.com/klosexf/Repaste/releases/download/v{version}/"
        run(tools / "generate_appcast", "--account", account, "--maximum-deltas", "0",
            "--download-url-prefix", release_url, staging)
        feed = repo / "build/releases" / f"v{version}" / "appcast.xml"
        feed.parent.mkdir(parents=True, exist_ok=True)
        run("ditto", staging / "appcast.xml", feed)
        run("ditto", dmg, destination)
        print(f"GitHub release v{version} assets:\n{destination}\n{feed}")


if __name__ == "__main__":
    main()
