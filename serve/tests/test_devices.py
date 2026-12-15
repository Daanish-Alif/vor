"""Tests for serve/devices.py: Devices, Lockout, and TLS helpers."""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import stat
import tempfile
import time
import unittest
from pathlib import Path

from serve.devices import (Devices, Lockout, ensure_certificate, fingerprint,
                           short_fingerprint)

_HAS_OPENSSL = shutil.which("openssl") is not None


class DevicesAddMatchRemove(unittest.TestCase):
    """add / match / remove lifecycle."""

    def setUp(self):
        self._folder = Path(tempfile.mkdtemp())
        self.devices = Devices(self._folder)

    def test_add_returns_entry_and_key(self):
        entry, key = self.devices.add("laptop", "device")
        self.assertIn("id", entry)
        self.assertEqual(entry["name"], "laptop")
        self.assertEqual(entry["kind"], "device")
        self.assertTrue(key.startswith("vor-"))
        # public entry must not contain the hash
        self.assertNotIn("key_sha256", entry)

    def test_match_correct_key(self):
        entry, key = self.devices.add("phone", "device")
        matched = self.devices.match(key)
        self.assertIsNotNone(matched)
        self.assertEqual(matched["id"], entry["id"])

    def test_match_wrong_key(self):
        self.devices.add("phone", "device")
        self.assertIsNone(self.devices.match("vor-totally-wrong-key"))

    def test_removed_key_no_longer_matches(self):
        entry, key = self.devices.add("tablet", "device")
        self.assertTrue(self.devices.remove(entry["id"]))
        self.assertIsNone(self.devices.match(key))

    def test_remove_nonexistent_returns_false(self):
        self.assertFalse(self.devices.remove("deadbeef"))

    def test_stored_file_has_no_key_only_hash(self):
        entry, key = self.devices.add("dev1", "device")
        raw = json.loads((self._folder / "devices.json").read_text())
        stored = raw["devices"][0]
        self.assertNotIn(key, json.dumps(stored))
        self.assertIn("key_sha256", stored)
        self.assertEqual(stored["key_sha256"], hashlib.sha256(key.encode()).hexdigest())

    def test_file_mode_600(self):
        self.devices.add("dev2", "device")
        mode = os.stat(self._folder / "devices.json").st_mode
        self.assertEqual(stat.S_IMODE(mode), 0o600)

    def test_folder_mode_700(self):
        mode = os.stat(self._folder).st_mode
        self.assertEqual(stat.S_IMODE(mode), 0o700)

    def test_count_and_list(self):
        self.devices.add("a", "device")
        self.devices.add("b", "app")
        self.assertEqual(self.devices.count(), 2)
        listing = self.devices.list()
        self.assertEqual(len(listing), 2)
        for item in listing:
            self.assertNotIn("key_sha256", item)


class DevicesNames(unittest.TestCase):
    """Name validation rules."""

    def setUp(self):
        self._folder = Path(tempfile.mkdtemp())
        self.devices = Devices(self._folder)

    def test_non_ascii_allowed(self):
        entry, _ = self.devices.add("VÖR-laptop", "device")
        self.assertEqual(entry["name"], "VÖR-laptop")

    def test_empty_name_refused(self):
        with self.assertRaises(ValueError):
            self.devices.add("", "device")

    def test_65_chars_refused(self):
        with self.assertRaises(ValueError):
            self.devices.add("A" * 65, "device")

    def test_64_chars_accepted(self):
        entry, _ = self.devices.add("A" * 64, "device")
        self.assertEqual(len(entry["name"]), 64)

    def test_kind_must_be_device_or_app(self):
        with self.assertRaises(ValueError):
            self.devices.add("x", "printer")


class DevicesPairing(unittest.TestCase):
    """Pairing code generation and consumption."""

    def setUp(self):
        self._folder = Path(tempfile.mkdtemp())
        self.devices = Devices(self._folder)

    def test_code_format(self):
        code, _ = self.devices.new_code()
        self.assertRegex(code, re.compile(r"^[A-Z2-9]{4}-[A-Z2-9]{4}$"))

    def test_pair_accepts_lowercase_and_spaces(self):
        code, _ = self.devices.new_code()
        # replace dash with space, lowercase
        variant = code.replace("-", "  ").lower()
        entry, key = self.devices.pair(variant, "paired-dev", "127.0.0.1")
        self.assertEqual(entry["name"], "paired-dev")
        self.assertTrue(key.startswith("vor-"))

    def test_code_works_once(self):
        code, _ = self.devices.new_code()
        self.devices.pair(code, "first", "peer")
        with self.assertRaises(ValueError):
            self.devices.pair(code, "second", "peer")

    def test_expired_code_refused(self):
        self.devices.new_code(ttl=-1)
        with self.assertRaises(ValueError) as ctx:
            self.devices.pair("AAAA-2222", "late", "peer")
        self.assertIn("expired", str(ctx.exception))

    def test_five_wrong_codes_cancel(self):
        self.devices.new_code()
        for _ in range(4):
            with self.assertRaises(ValueError) as ctx:
                self.devices.pair("ZZZZ-2222", "x", "peer")
            self.assertIn("wrong", str(ctx.exception))
        with self.assertRaises(ValueError) as ctx:
            self.devices.pair("ZZZZ-2222", "x", "peer")
        self.assertIn("too many", str(ctx.exception))

    def test_code_status_never_contains_code(self):
        self.devices.new_code()
        status = self.devices.code_status()
        self.assertTrue(status["active"])
        self.assertIn("expires", status)
        self.assertNotIn("code", status)

    def test_code_status_inactive_after_use(self):
        code, _ = self.devices.new_code()
        self.devices.pair(code, "dev", "peer")
        status = self.devices.code_status()
        self.assertFalse(status["active"])


class LockoutTests(unittest.TestCase):
    """Sliding-window failure tracker."""

    def test_blocked_after_limit(self):
        lo = Lockout(limit=3, window=600, block=900)
        lo.failure("1.2.3.4")
        lo.failure("1.2.3.4")
        self.assertEqual(lo.blocked("1.2.3.4"), 0.0)
        lo.failure("1.2.3.4")
        self.assertGreater(lo.blocked("1.2.3.4"), 0.0)

    def test_other_peers_unaffected(self):
        lo = Lockout(limit=2, window=600, block=900)
        lo.failure("a")
        lo.failure("a")
        self.assertGreater(lo.blocked("a"), 0.0)
        self.assertEqual(lo.blocked("b"), 0.0)

    def test_success_clears(self):
        lo = Lockout(limit=2, window=600, block=900)
        lo.failure("x")
        lo.failure("x")
        self.assertGreater(lo.blocked("x"), 0.0)
        lo.success("x")
        self.assertEqual(lo.blocked("x"), 0.0)


@unittest.skipUnless(_HAS_OPENSSL, "openssl not available")
class TLSCertificate(unittest.TestCase):
    """ensure_certificate, fingerprint, short_fingerprint."""

    def setUp(self):
        self._folder = Path(tempfile.mkdtemp())

    def test_creates_cert_and_key(self):
        cert, key, fp = ensure_certificate(self._folder, ["localhost"])
        self.assertTrue(cert.exists())
        self.assertTrue(key.exists())
        key_mode = os.stat(key).st_mode
        self.assertEqual(stat.S_IMODE(key_mode), 0o600)

    def test_second_call_same_fingerprint(self):
        _, _, fp1 = ensure_certificate(self._folder, ["localhost"])
        _, _, fp2 = ensure_certificate(self._folder, ["localhost"])
        self.assertEqual(fp1, fp2)

    def test_fingerprint_format(self):
        _, _, fp = ensure_certificate(self._folder, ["localhost"])
        self.assertTrue(fp.startswith("sha256:"))
        hex_part = fp.split(":", 1)[1]
        self.assertEqual(len(hex_part), 64)
        self.assertRegex(hex_part, re.compile(r"^[0-9a-f]{64}$"))

    def test_short_fingerprint_format(self):
        _, _, fp = ensure_certificate(self._folder, ["localhost"])
        short = short_fingerprint(fp)
        self.assertRegex(short, re.compile(r"^[0-9a-f]{4}:[0-9a-f]{4}:[0-9a-f]{4}:[0-9a-f]{4}$"))


if __name__ == "__main__":
    unittest.main()
