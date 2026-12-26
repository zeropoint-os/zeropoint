"""Generated boot unit ordering for first-boot root expansion."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]


def unit_lines(unit_dir: Path, name: str) -> dict:
    lines = {}
    for line in (unit_dir / f"zeropoint-{name}.service").read_text().splitlines():
        key, sep, value = line.partition("=")
        if sep:
            lines.setdefault(key, []).append(value)
    return lines


class BootServiceOrderingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmp = tempfile.TemporaryDirectory()
        cls.unit_dir = Path(cls._tmp.name) / "units"
        subprocess.run(
            [sys.executable, REPO / "generate-unit-files.py",
             REPO / "boot-services.yaml", cls.unit_dir],
            cwd=cls._tmp.name, check=True, capture_output=True,
        )

    @classmethod
    def tearDownClass(cls):
        cls._tmp.cleanup()

    def test_resize_waits_for_writable_root_and_udev(self):
        after = unit_lines(self.unit_dir, "resize-rootfs")["After"][0].split()
        self.assertEqual(
            after,
            ["systemd-remount-fs.service", "systemd-udevd.service",
             "systemd-udev-trigger.service"],
        )

    def test_resize_finishes_before_local_mounts(self):
        unit = unit_lines(self.unit_dir, "resize-rootfs")
        self.assertEqual(unit["Before"], ["local-fs.target"])

    def test_only_bootstrap_services_are_generated(self):
        units = sorted(p.name for p in self.unit_dir.glob("zeropoint-*.service"))
        self.assertEqual(
            units,
            ["zeropoint-resize-rootfs.service",
             "zeropoint-set-memorable-hostname.service"],
        )


if __name__ == "__main__":
    unittest.main()
