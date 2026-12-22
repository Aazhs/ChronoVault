"""Exercise the public release boundary without platform SDKs."""

import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import release_assets as assets


class ReleaseAssetsTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.output = self.root / "public"
        for name in assets.DESKTOP:
            (self.root / name).write_bytes(name.encode())

    def stage(self, tag="v1.2.3"):
        return assets.stage(self.root, self.output, tag, "Aazhs/ChronoVault")

    def test_desktop_only(self):
        for name in ("chronovault-android-arm64-v8a-release-debug-signed.apk",
                     "chronovault-ios-arm64-unsigned.zip", "chronovault-core-linux-x64.zip"):
            (self.root / name).write_bytes(b"internal")
        notes, preview = self.stage()
        self.assertFalse(preview)
        self.assertIn("No signed Android", notes)
        self.assertEqual({p.name for p in self.output.iterdir()}, {*assets.DESKTOP, "SHA256SUMS"})
        self.assertEqual((self.output / "SHA256SUMS").read_text().splitlines(), [
            f"{hashlib.sha256(name.encode()).hexdigest()}  {name}" for name in assets.DESKTOP
        ])

    def test_signed_preview(self):
        for name in assets.ANDROID:
            (self.root / name).write_bytes(b"apk")
        notes, preview = self.stage("v1.2.3-rc.1")
        self.assertTrue(preview)
        self.assertIn("arm64-v8a", notes)
        for name in assets.ANDROID:
            self.assertEqual((self.output / name).read_bytes(), b"apk")

    def test_partial_android_set(self):
        (self.root / assets.ANDROID[0]).write_bytes(b"apk")
        with self.assertRaises(ValueError):
            self.stage()

    def test_empty_desktop_bundle(self):
        (self.root / assets.DESKTOP[0]).write_bytes(b"")
        with self.assertRaises(ValueError):
            self.stage()

    def test_reject_invalid_tags(self):
        for tag in ("v1", "v1.2.3/", "v01.2.3", "v1.2.3-"):
            with self.subTest(tag=tag), self.assertRaises(ValueError):
                assets.version(tag)

    @patch("release_assets.release.package")
    @patch("release_assets.release.run")
    @patch("release_assets.shutil.which", return_value="flutter")
    def test_tagged_build(self, which, run, package):
        assets.build("android-debug-signed", "v1.2.3-rc.1", "42")
        args = run.call_args.args
        self.assertIn("--build-name=1.2.3", args)
        self.assertIn("--build-number=43", args)
        self.assertIn("--split-per-abi", args)
        self.assertIn("--dart-define=CV_VERSION=1.2.3-rc.1", args)
        package.assert_called_once_with("android-debug-signed")
