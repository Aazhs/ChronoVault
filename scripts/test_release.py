"""Regression tests for the final archive checks, without platform SDKs."""

import json
from pathlib import Path
import tarfile
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import release


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.output = self.root / "release"
        # Fixtures simulate stripped symbol strings without a native toolchain.
        environment = patch.dict("os.environ", ANDROID_NDK_HOME="")
        environment.start()
        self.addCleanup(environment.stop)
        paths = patch.multiple(release, BUILD=self.root, DIST=self.output)
        paths.start()
        self.addCleanup(paths.stop)

    def test_missing_desktop_library(self):
        with self.assertRaises(FileNotFoundError):
            release.package("linux-x64")
        with self.assertRaises(FileNotFoundError):
            release.package("windows-x64")

    @patch("release.check_desktop_library")
    def test_desktop_archives_keep_the_flutter_bundle(self, load):
        for target, directory, exe, library in (
            ("linux-x64", "linux/x64/release/bundle", "chronovault", "lib/libchronovault.so"),
            ("windows-x64", "windows/x64/runner/Release", "chronovault.exe", "chronovault.dll"),
        ):
            with self.subTest(target=target):
                bundle = self.root / directory
                (bundle / library).parent.mkdir(parents=True)
                (bundle / library).write_bytes(b"core")
                (bundle / exe).write_bytes(b"app")
                (bundle / "data").mkdir()
                (bundle / "data/icudtl.dat").write_bytes(b"icu")
                release.package(target)
                load.assert_called_with(bundle / library)
                folder = self.output / target
                if target == "linux-x64":
                    release.check_archive(next(folder.glob("*.tar.gz")), ["chronovault/data/icudtl.dat"])
                else:
                    release.check_archive(folder / f"chronovault-{target}.zip", ["data/icudtl.dat"])
                with zipfile.ZipFile(next(folder.glob("chronovault-core-*.zip"))) as core:
                    self.assertEqual(core.read(Path(library).name), b"core")

    def test_missing_or_empty_archive_member(self):
        archive = self.root / "bundle.tar.gz"
        with tarfile.open(archive, "w:gz") as output:
            output.addfile(tarfile.TarInfo("chronovault"))
        with self.assertRaises(KeyError):
            release.check_archive(archive, ["lib/libchronovault.so"])
        archive = self.root / "app.zip"
        with zipfile.ZipFile(archive, "w") as output:
            output.writestr("Runner.app/Frameworks/chronovault.framework/chronovault", b"")
        with self.assertRaises(ValueError):
            release.check_archive(archive, ["Runner.app/Frameworks/chronovault.framework/chronovault"])

    def make_apks(self, *, missing=None, mismatched=None, omit_symbol=None, unmapped=None):
        directory = self.root / "app/outputs/flutter-apk"
        directory.mkdir(parents=True)
        for abi, (elf_class, machine, target) in release.ABIS.items():
            with zipfile.ZipFile(directory / f"app-{abi}-release.apk", "w") as output:
                output.writestr(f"lib/{abi}/libflutter.so", b"flutter")
                output.writestr(f"lib/{abi}/libapp.so", b"app")
                assets = {} if abi == unmapped else {release.ASSET_ID: ["absolute", "libchronovault.so"]}
                output.writestr("assets/flutter_assets/NativeAssetsManifest.json",
                                json.dumps({"native-assets": {target: assets}}))
                if abi != missing:
                    data = bytearray(20)
                    data[:6] = b"\x7fELF" + bytes([elf_class, 1])
                    data[18] = 0 if abi == mismatched else machine
                    for name in release.SYMBOLS - {omit_symbol}:
                        data.extend(name.encode() + b"\0")
                    output.writestr(f"lib/{abi}/libchronovault.so", data)

    def test_missing_android_abi(self):
        self.make_apks(missing="arm64-v8a")
        with self.assertRaises(KeyError):
            release.package("android-debug-signed")

    def test_wrong_android_architecture(self):
        self.make_apks(mismatched="x86_64")
        with self.assertRaises(ValueError):
            release.package("android-debug-signed")

    def test_android_library_present_but_unmapped(self):
        self.make_apks(unmapped="arm64-v8a")
        with self.assertRaisesRegex(ValueError, "native asset mapping"):
            release.package("android-debug-signed")

    def test_stale_android_core(self):
        self.make_apks(omit_symbol="cv_engine_open_workspace_encrypted")
        with self.assertRaisesRegex(ValueError, "cv_engine_open_workspace_encrypted"):
            release.package("android-debug-signed")

    def test_android_core_matches_apks(self):
        self.make_apks()
        release.package("android-debug-signed")
        folder = self.output / "android-debug-signed"
        with zipfile.ZipFile(next(folder.glob("chronovault-core-*.zip"))) as core:
            self.assertEqual(core.read(release.HEADER.name), release.HEADER.read_bytes())
            for abi in release.ABIS:
                member = f"lib/{abi}/libchronovault.so"
                with zipfile.ZipFile(next(folder.glob(f"*-{abi}-*.apk"))) as apk:
                    self.assertEqual(core.read(member), apk.read(member))
