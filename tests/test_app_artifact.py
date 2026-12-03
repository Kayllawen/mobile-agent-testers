"""The public build runner cannot decrypt app artifacts; tester runners can."""
import io
import os
import re
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path

from scripts.extract_ios_app import extract


ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "scripts" / "app_artifact.sh"


class AppArtifact(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)
        self.private = self.path / "private.pem"
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048",
                        "-out", str(self.private)], check=True, capture_output=True)
        subprocess.run(["openssl", "pkey", "-in", str(self.private), "-pubout",
                        "-out", str(self.path / "app_artifact_public.pem")], check=True, capture_output=True)

    def call(self, *args, private=None):
        env = os.environ.copy()
        env.pop("APP_ARTIFACT_PRIVATE_KEY", None)
        if private is not None:
            env["APP_ARTIFACT_PRIVATE_KEY"] = private
        return subprocess.run(["bash", str(SCRIPT), *map(str, args)], cwd=self.path, env=env,
                              capture_output=True, text=True)

    def test_public_key_encrypts_and_private_key_decrypts(self):
        payload = b"app bytes\x00\xff" * 100
        (self.path / "app.apk").write_bytes(payload)
        encrypted = self.call("encrypt", "app.apk", "out/app.apk")
        self.assertEqual(encrypted.returncode, 0, encrypted.stderr)
        self.assertTrue((self.path / "out/app.apk.enc").is_file())
        self.assertTrue((self.path / "out/app.apk.key.bin").is_file())
        self.assertNotIn(payload, (self.path / "out/app.apk.enc").read_bytes())

        no_key = self.call("decrypt", "out/app.apk", "copy.apk")
        self.assertNotEqual(no_key.returncode, 0)
        self.assertFalse((self.path / "copy.apk").exists())

        decrypted = self.call("decrypt", "out/app.apk", "copy.apk", private=self.private.read_text())
        self.assertEqual(decrypted.returncode, 0, decrypted.stderr)
        self.assertEqual((self.path / "copy.apk").read_bytes(), payload)

    def test_wrong_private_key_cannot_decrypt(self):
        (self.path / "app.apk").write_bytes(b"private build")
        self.assertEqual(self.call("encrypt", "app.apk", "out/app.apk").returncode, 0)
        other = self.path / "other.pem"
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048",
                        "-out", str(other)], check=True, capture_output=True)
        result = self.call("decrypt", "out/app.apk", "copy.apk", private=other.read_text())
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.path / "copy.apk").exists())


class IosArchive(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.path = Path(self.temp.name)

    def archive(self, name, kind=tarfile.REGTYPE, linkname="../../outside"):
        path = self.path / "app.tgz"
        with tarfile.open(path, "w:gz") as bundle:
            member = tarfile.TarInfo(name)
            member.type = kind
            member.size = 4 if kind == tarfile.REGTYPE else 0
            if kind == tarfile.SYMTYPE:
                member.linkname = linkname
            bundle.addfile(member, io.BytesIO(b"data") if kind == tarfile.REGTYPE else None)
        return path

    def test_extracts_normal_app(self):
        extract(self.archive("Demo.app/Info.plist"), self.path / "app")
        self.assertEqual((self.path / "app/Demo.app/Info.plist").read_bytes(), b"data")

    def test_keeps_internal_symlinks(self):
        extract(self.archive("Demo.app/link", tarfile.SYMTYPE, "Resources"), self.path / "app")
        self.assertEqual((self.path / "app/Demo.app/link").readlink(), Path("Resources"))

    def test_rejects_escaping_or_linked_members(self):
        for name, kind in (("../outside", tarfile.REGTYPE), ("/outside", tarfile.REGTYPE),
                           ("Demo.app/link", tarfile.SYMTYPE)):
            with self.subTest(name=name):
                with self.assertRaises(ValueError):
                    extract(self.archive(name, kind), self.path / "app")
                self.assertFalse((self.path / "app").exists())


class WorkflowIsolation(unittest.TestCase):
    def test_build_jobs_have_no_app_decryption_secret_or_persisted_token(self):
        workflow = (ROOT / ".github/workflows/agent-testers.yml").read_text()
        for name, next_name in (("build-android", "build-ios"), ("build-ios", "android")):
            with self.subTest(job=name):
                section = workflow.split(f"\n  {name}:\n", 1)[1].split(f"\n  {next_name}:\n", 1)[0]
                self.assertNotIn("APP_ARTIFACT_PRIVATE_KEY", section)
                self.assertNotIn("ARTIFACT_PASSPHRASE", section)
                self.assertRegex(section, re.compile(
                    r"(?m)^      - uses: actions/checkout@v4\n        with: \{ persist-credentials: false \}"
                ))
        self.assertNotIn("ARTIFACT_PASSPHRASE", workflow)
        self.assertIn("APP_ARTIFACT_PRIVATE_KEY", workflow)


if __name__ == "__main__":
    unittest.main()
