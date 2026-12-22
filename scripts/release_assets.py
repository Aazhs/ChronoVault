"""Build versioned bundles and select public downloads from CI artifacts."""

import hashlib
import os
from pathlib import Path
import re
import shutil
import sys

import release

DESKTOP = (
    "chronovault-linux-x64.tar.gz",
    "chronovault-macos-universal.zip",
    "chronovault-windows-x64.zip",
)
ANDROID = tuple(f"chronovault-android-{abi}.apk" for abi in release.ABIS)


def version(tag):
    match = re.fullmatch(
        r"v((?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2})(-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?",
        tag,
    )
    if not match:
        raise ValueError("Expected vX.Y.Z or vX.Y.Z-preview.1")
    return match.groups()


def build(target, tag, run_number):
    # Apple and Windows require a numeric version even for preview builds.
    name, _ = version(tag)
    flutter = shutil.which("flutter")
    if not flutter:
        raise FileNotFoundError("Flutter must be on PATH")
    release.run(flutter, "pub", "get", cwd=release.APP)
    release.run(flutter, "build", *release.TARGETS[target], "--release", "--no-pub",
                f"--build-name={name}", f"--build-number={int(run_number) + 1}",
                f"--dart-define=CV_VERSION={tag[1:]}", cwd=release.APP)
    release.package(target)


def stage(source, destination, tag, repository):
    _, preview = version(tag)
    names = list(DESKTOP)
    if any((source / name).exists() for name in ANDROID):
        names.extend(ANDROID)
        android = "Most Android phones use arm64-v8a. Starting with v1.0.4, APKs use a consistent release signing key. Android may reject an update from an older debug build. Back up local files and verify cloud access before removing any existing installation."
    else:
        android = "No signed Android update is available for this build."
    destination.mkdir()
    with (destination / "SHA256SUMS").open("w", encoding="ascii", newline="\n") as sums:
        for name in names:
            path = source / name
            if path.is_symlink() or not path.is_file() or not path.stat().st_size:
                raise ValueError(f"Missing or invalid download: {name}")
            with path.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            shutil.copyfile(path, destination / name)
            sums.write(f"{digest}  {name}\n")
    notes = f"""Back up your workspaces and quit ChronoVault. Verify the download against SHA256SUMS.
Extract the complete Linux or Windows bundle into a fresh directory, or replace the macOS app.
Windows builds are unsigned and macOS builds are ad hoc signed without notarization.
Respect system security warnings.

{android} iOS requires a separate signed distribution.

[Installation and update instructions](https://github.com/{repository}/blob/{tag}/docs/releases.md)
"""
    return notes, bool(preview)


if __name__ == "__main__":
    tag = os.environ["GITHUB_REF_NAME"]
    if sys.argv[1] == "stage":
        notes, preview = stage(Path("downloads"), Path("public"), tag, os.environ["GITHUB_REPOSITORY"])
        Path("notes.md").write_text(notes, encoding="utf-8")
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print(f"preview={str(preview).lower()}", file=output)
    else:
        build(sys.argv[1], tag, os.environ["GITHUB_RUN_NUMBER"])
