"""Regression checks for the bounded AppMgr maintenance-script timeout."""

import importlib.util
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "startup_repair", Path(__file__).with_name("Repair-MB120AppStartup.py")
)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class StartupRepairTests(unittest.TestCase):
    def config(self, newline=b"\n"):
        return newline.join([
            b"[System]", b"auto_start_count=2", b"[AURORA]", b"timeout=0",
            b"[STARTUP_SERVICES]", b"argv1=/data/codex-ssh/start.sh",
            b"priority=", b"timeout=0", b"", b"[CheckTag]", b"path=CheckTagPath", b"",
        ])

    def test_changes_only_service_timeout(self):
        for newline in (b"\n", b"\r\n"):
            with self.subTest(newline=newline):
                source = self.config(newline)
                expected = source.replace(
                    b"priority=" + newline + b"timeout=0",
                    b"priority=" + newline + b"timeout=10",
                )
                self.assertEqual(module.repair_config(source), expected)

    def test_refuses_already_bounded_timeout(self):
        with self.assertRaises(ValueError):
            module.repair_config(module.repair_config(self.config()))

    def test_refuses_other_script(self):
        with self.assertRaises(ValueError):
            module.repair_config(self.config().replace(b"/data/codex-ssh/start.sh", b"/other"))

    def test_refuses_missing_section(self):
        with self.assertRaises(ValueError):
            module.repair_config(b"[AURORA]\ntimeout=0\n")


if __name__ == "__main__":
    unittest.main()
