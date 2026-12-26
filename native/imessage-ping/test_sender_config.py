import os
import tempfile
import unittest
from pathlib import Path

from bridge import read_configured_sender


class SenderConfigTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.runtime = self.home / "Library/AEGIS Ping Runtime"
        self.runtime.mkdir(parents=True, mode=0o700)
        self.config = self.runtime / "sender.conf"
        self.config.write_bytes(b"+16125550123\n")
        self.config.chmod(0o600)

    def test_valid_sender(self):
        self.assertEqual(
            read_configured_sender(self.home),
            "+16125550123"
        )

    def test_invalid_sender(self):
        self.config.write_bytes(b"invalid\n")
        with self.assertRaises(ValueError):
            read_configured_sender(self.home)

    def test_missing_configuration(self):
        self.config.unlink()
        with self.assertRaises(OSError):
            read_configured_sender(self.home)

    def test_insecure_permissions(self):
        self.config.chmod(0o644)
        with self.assertRaises(RuntimeError):
            read_configured_sender(self.home)

    def test_symbolic_link(self):
        target = self.runtime / "other.conf"
        self.config.rename(target)
        self.config.symlink_to(target)
        with self.assertRaises(OSError):
            read_configured_sender(self.home)

    def test_hard_link(self):
        os.link(self.config, self.runtime / "duplicate.conf")
        with self.assertRaises(RuntimeError):
            read_configured_sender(self.home)

    def test_insecure_directory(self):
        self.runtime.chmod(0o755)
        with self.assertRaises(RuntimeError):
            read_configured_sender(self.home)

    def test_oversized_configuration(self):
        self.config.write_bytes(b"x" * 1024)
        with self.assertRaises(ValueError):
            read_configured_sender(self.home)
