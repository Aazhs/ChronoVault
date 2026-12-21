"""Build Flutter release bundles and extract their exact native assets for download."""

import argparse
import ctypes
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "app"
BUILD = APP / "build"
DIST = ROOT / "build" / "release"
HEADER = ROOT / "core/include/chronovault/chronovault_c.h"
# The Flutter adapter may lag additive C ABI changes. Check the public header
# itself so a stale native build cannot silently omit blob support.
SYMBOLS = set(re.findall(r"^CV_API .*? (cv_\w+)\(", HEADER.read_text(encoding="utf-8"), re.M))
TARGETS = {
    "linux-x64": ("linux",),
    "windows-x64": ("windows",),
    "macos-universal": ("macos",),
    "ios-arm64-unsigned": ("ios", "--no-codesign"),
    "android-debug-signed": ("apk", "--split-per-abi"),
}
# ELF class and machine type from the ELF header.
ABIS = {
    "armeabi-v7a": (1, 40, "android_arm"),
    "arm64-v8a": (2, 183, "android_arm64"),
    "x86_64": (2, 62, "android_x64"),
}
ASSET_ID = "package:chronovault/core/ffi/native_bindings.dart"


def run(*args, cwd=ROOT):
    subprocess.run(args, cwd=cwd, check=True)


def check_archive(path, required):
    """Read the finished archive, including the actual binary behind Apple symlinks."""
    if path.name.endswith(".tar.gz"):
        with tarfile.open(path) as archive:
            for member in required:
                entry = archive.getmember(member)
                if not entry.isfile() or not entry.size:
                    raise ValueError(f"{path}: invalid {member}")
    else:
        with zipfile.ZipFile(path) as archive:
            for member in required:
                if not archive.getinfo(member).file_size:
                    raise ValueError(f"{path}: empty {member}")


def check_desktop_library(path):
    library = ctypes.CDLL(str(path.resolve(strict=True)))
    if library.cv_abi_version() != 1:
        raise ValueError(f"{path}: expected ChronoVault ABI 1")
    for symbol in SYMBOLS:
        getattr(library, symbol)


def android_exports(library):
    # The release runner pins ANDROID_NDK_HOME to Flutter's NDK. Use its
    # cross-platform tools to inspect actual dynamic exports after stripping.
    ndk = os.environ.get("ANDROID_NDK_HOME")
    if ndk:
        tool = "llvm-nm.exe" if os.name == "nt" else "llvm-nm"
        nm = next(Path(ndk).glob(f"toolchains/llvm/prebuilt/*/bin/{tool}"), None)
        if not nm:
            raise FileNotFoundError(f"Missing {tool} under {ndk}")
        output = subprocess.check_output([nm, "-D", "--defined-only", "-j", library], text=True)
        return set(output.splitlines())
    # Flutter can also discover an installed NDK without an environment
    # override. In that case check the names in the stripped APK library.
    data = library.read_bytes()
    return {name for name in SYMBOLS if name.encode() + b"\0" in data}


def package_android(destination, core):
    for abi, (elf_class, machine, target) in ABIS.items():
        source = BUILD / f"app/outputs/flutter-apk/app-{abi}-release.apk"
        apk = destination / f"chronovault-android-{abi}-release-debug-signed.apk"
        shutil.copyfile(source, apk)
        member = f"lib/{abi}/libchronovault.so"
        check_archive(apk, [member, f"lib/{abi}/libflutter.so", f"lib/{abi}/libapp.so"])
        with zipfile.ZipFile(apk) as archive:
            data = archive.read(member)
            manifest = json.loads(archive.read("assets/flutter_assets/NativeAssetsManifest.json"))
            mapping = manifest["native-assets"][target].get(ASSET_ID)
            if mapping != ["absolute", "libchronovault.so"]:
                raise ValueError(f"{apk}: invalid Flutter native asset mapping for {target}")
        if (data[:6] != b"\x7fELF" + bytes([elf_class, 1])
                or int.from_bytes(data[18:20], "little") != machine):
            raise ValueError(f"{apk}: invalid ChronoVault library for {abi}")
        library = core / member
        library.parent.mkdir(parents=True)
        library.write_bytes(data)
        missing = SYMBOLS - android_exports(library)
        if missing:
            raise ValueError(f"{apk}: missing ABI names {sorted(missing)}")
    return [f"lib/{abi}/libchronovault.so" for abi in ABIS]


def package_apple(target, destination, core):
    ios = target.startswith("ios")
    bundle = (BUILD / "ios/iphoneos/Runner.app" if ios else
              BUILD / "macos/Build/Products/Release/chronovault.app")
    contents = bundle if ios else bundle / "Contents"
    executable = contents / ("Runner" if ios else "MacOS/chronovault")
    framework = contents / "Frameworks/chronovault.framework"
    library = framework / ("chronovault" if ios else "Versions/A/chronovault")
    required = {"arm64"} if ios else {"arm64", "x86_64"}
    for binary in (executable, library):
        slices = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
        if not required.issubset(slices):
            raise ValueError(f"{binary}: expected {required}, got {slices}")
    for arch in required:
        symbols = subprocess.check_output(["nm", "-arch", arch, "-gUj", library], text=True)
        missing = SYMBOLS - {name.removeprefix("_") for name in symbols.splitlines()}
        if missing:
            raise ValueError(f"{library} ({arch}): missing exports {sorted(missing)}")
    if not ios:
        check_desktop_library(framework / "chronovault")
    archive = destination / f"chronovault-{target}.zip"
    run("ditto", "-c", "-k", "--keepParent", bundle, archive)
    check_archive(archive, [p.relative_to(bundle.parent).as_posix() for p in (executable, library)])
    shutil.copytree(framework, core / framework.name, symlinks=True)
    return [library.relative_to(framework.parent).as_posix()]


def package_desktop(target, destination, core):
    if target == "linux-x64":
        bundle = BUILD / "linux/x64/release/bundle"
        library = bundle / "lib/libchronovault.so"
        check_desktop_library(library)
        archive = destination / f"chronovault-{target}.tar.gz"
        with tarfile.open(archive, "w:gz") as output:
            output.add(bundle, arcname="chronovault")
        check_archive(archive, ["chronovault/chronovault", "chronovault/lib/libchronovault.so"])
    else:
        bundle = BUILD / "windows/x64/runner/Release"
        library = bundle / "chronovault.dll"
        check_desktop_library(library)
        archive = Path(shutil.make_archive(str(destination / f"chronovault-{target}"), "zip", bundle))
        check_archive(archive, ["chronovault.exe", library.name])
    shutil.copyfile(library, core / library.name)
    return [library.name]


def package(target):
    destination = DIST / target
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        core = Path(temp)
        shutil.copyfile(HEADER, core / HEADER.name)
        archive = destination / f"chronovault-core-{target}.zip"
        apple = target.startswith(("macos", "ios"))
        if apple:
            required = package_apple(target, destination, core)
            # Preserve macOS framework symlinks.
            run("ditto", "-c", "-k", core, archive)
        else:
            if target.startswith("android"):
                required = package_android(destination, core)
            else:
                required = package_desktop(target, destination, core)
            shutil.make_archive(str(archive.with_suffix("")), "zip", core)
        check_archive(archive, [HEADER.name, *required])
    print(f"Verified {destination}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=TARGETS)
    parser.add_argument("--package-only", action="store_true", help="Use an existing Flutter build")
    args = parser.parse_args()
    if not args.package_only:
        flutter = shutil.which("flutter")
        if not flutter:
            parser.error("Flutter must be on PATH")
        run(flutter, "pub", "get", cwd=APP)
        run(flutter, "build", *TARGETS[args.target], "--release", "--no-pub", cwd=APP)
    package(args.target)


if __name__ == "__main__":
    main()
