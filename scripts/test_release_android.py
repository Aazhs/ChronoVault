"""Check release signing policy without Android SDK credentials."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("release_android.sh").resolve()
CERTIFICATE = "eab4c1ead5665447060aa6c95e2005e52e0645d8331943542fd7ae5ff667723d"


@unittest.skipUnless(os.name == "posix", "The Android signing job uses bash")
class AndroidSigningTest(unittest.TestCase):
    def run_signer(self, output):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "build/release/android-debug-signed").mkdir(parents=True)
            signer = root / "build-tools/36.0.0/apksigner"
            signer.parent.mkdir(parents=True)
            signer.write_text(
                '#!/bin/sh\nif [ "$1" = verify ]; then printf "%s\\n" "$RESULT"; fi\n'
            )
            signer.chmod(0o700)
            return subprocess.run(
                ["bash", str(SCRIPT)], cwd=root, capture_output=True, text=True,
                env={
                    "PATH": os.environ["PATH"],
                    "ANDROID_HOME": str(root),
                    "ANDROID_KEYSTORE_BASE64": "dGVzdA==",
                    "ANDROID_KEY_ALIAS": "test",
                    "ANDROID_STORE_PASSWORD": "test",
                    "ANDROID_KEY_PASSWORD": "test",
                    "RESULT": output,
                },
            )

    def test_build_tools_certificate_labels(self):
        for label in ("Signer #1", "V3.0 Signer"):
            with self.subTest(label=label):
                result = self.run_signer(f"{label} certificate SHA-256 digest: {CERTIFICATE}")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.count(CERTIFICATE), 3)

    def test_reject_missing_unexpected_or_additional_certificates(self):
        expected = f"Signer #1 certificate SHA-256 digest: {CERTIFICATE}"
        unexpected = "Signer #2 certificate SHA-256 digest: " + "0" * 64
        for output in ("", unexpected, f"{expected}\n{unexpected}"):
            with self.subTest(output=output):
                self.assertNotEqual(self.run_signer(output).returncode, 0)
