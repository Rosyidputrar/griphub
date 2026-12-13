"""Unit tests for the pure integrity helpers in bundle_runtime.py.

No network and no `lief`: the production module imports lief at module scope for
the ELF pass, so stub it when the toolchain is not installed.
"""

import hashlib
import importlib.util
import sys
import types
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).with_name("bundle_runtime.py")


def _load_module():
    if "lief" not in sys.modules:
        try:
            import lief  # noqa: F401
        except ImportError:
            sys.modules["lief"] = types.ModuleType("lief")
    spec = importlib.util.spec_from_file_location("bundle_runtime_under_test", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


bundle_runtime = _load_module()
PAYLOAD = b"!<arch>\nfake deb payload for tests\n"


def metadata(package="demo", sha="default", size="default"):
    fields = {"Package": package, "Version": "1.0"}
    if sha == "default":
        sha = hashlib.sha256(PAYLOAD).hexdigest()
    if sha is not None:
        fields["SHA256"] = sha
    if size == "default":
        size = len(PAYLOAD)
    if size is not None:
        fields["Size"] = str(size)
    return fields


class VerifyDebTest(unittest.TestCase):
    def test_matching_hash_and_size(self):
        digest = bundle_runtime.verify_deb(PAYLOAD, metadata())
        self.assertEqual(digest, hashlib.sha256(PAYLOAD).hexdigest())

    def test_hash_is_case_insensitive_and_trimmed(self):
        sha = "  {}  ".format(hashlib.sha256(PAYLOAD).hexdigest().upper())
        bundle_runtime.verify_deb(PAYLOAD, metadata(sha=sha))

    def test_size_is_optional(self):
        bundle_runtime.verify_deb(PAYLOAD, metadata(size=None))

    def test_hash_mismatch_is_rejected(self):
        with self.assertRaises(bundle_runtime.IntegrityError) as ctx:
            bundle_runtime.verify_deb(PAYLOAD, metadata(sha="0" * 64))
        self.assertIn("SHA256 mismatch", str(ctx.exception))

    def test_missing_hash_is_rejected(self):
        for sha in (None, "", "   "):
            with self.subTest(sha=sha):
                with self.assertRaises(bundle_runtime.IntegrityError) as ctx:
                    bundle_runtime.verify_deb(PAYLOAD, metadata(sha=sha))
                self.assertIn("no SHA256", str(ctx.exception))

    def test_size_mismatch_is_rejected(self):
        with self.assertRaises(bundle_runtime.IntegrityError) as ctx:
            bundle_runtime.verify_deb(PAYLOAD, metadata(size=len(PAYLOAD) + 1))
        self.assertIn("Size mismatch", str(ctx.exception))

    def test_unparsable_size_is_rejected(self):
        with self.assertRaises(bundle_runtime.IntegrityError):
            bundle_runtime.verify_deb(PAYLOAD, metadata(size="12kB"))

    def test_matches_cached_bytes_too(self):
        # Cached and freshly downloaded payloads go through the same check.
        cached = bytes(PAYLOAD)
        self.assertEqual(
            bundle_runtime.verify_deb(cached, metadata()),
            hashlib.sha256(PAYLOAD).hexdigest(),
        )


if __name__ == "__main__":
    unittest.main()
