"""First-boot root expansion: completion marker and retry behavior."""

import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "files/usr/local/bin/zeropoint-resize-rootfs.sh"
COMMON = REPO / "files/usr/local/bin/zeropoint-common.sh"


class ResizeRootfsTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.markers = self.root / "markers"
        self.calls = self.root / "calls"
        sysfs = self.root / "sys"
        disk = sysfs / "devices/virtual/block/sda"
        (disk / "sda1").mkdir(parents=True)
        (disk / "sda1/partition").write_text("1\n")
        (sysfs / "class/block").mkdir(parents=True)
        (sysfs / "class/block/sda1").symlink_to(disk / "sda1")
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "ZEROPOINT_COMMON": str(COMMON),
            "MARKER_DIR": str(self.markers),
            "SYSFS_ROOT": str(sysfs),
            "CALLS": str(self.calls),
        }
        self.stub("findmnt", """
            case "$*" in
              *SOURCE*) echo /dev/sda1 ;;
              *FSTYPE*) echo ext4 ;;
            esac""")
        self.stub("logger", "true")
        self.stub("udevadm", "true")
        self.stub("df", "printf 'Size\\n 32G\\n'")

    def tearDown(self):
        self._tmp.cleanup()

    def stub(self, name, body):
        path = self.bin / name
        path.write_text("#!/bin/bash\necho \"%s $*\" >> \"$CALLS\"\n%s\n"
                        % (name, textwrap.dedent(body)))
        path.chmod(0o755)

    def run_script(self):
        return subprocess.run(["bash", SCRIPT], env=self.env,
                              capture_output=True, text=True)

    def calls_to(self, name):
        if not self.calls.exists():
            return []
        return [c for c in self.calls.read_text().splitlines()
                if c.split()[0] == name]

    def done(self):
        return (self.markers / ".zeropoint-resize-rootfs").exists()

    def test_full_disk_completes_and_still_grows_filesystem(self):
        self.stub("growpart", "echo 'NOCHANGE: partition 1 is size 100. it cannot be grown'; exit 1")
        self.stub("resize2fs", "true")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.done())
        self.assertEqual(self.calls_to("resize2fs"), ["resize2fs /dev/sda1"])

    def test_grown_partition_resizes_filesystem(self):
        self.stub("growpart", "echo 'CHANGED: partition=1 start=2048'")
        self.stub("resize2fs", "true")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls_to("growpart"), ["growpart /dev/sda 1"])
        self.assertEqual(self.calls_to("resize2fs"), ["resize2fs /dev/sda1"])
        self.assertTrue(self.done())

    def test_resize2fs_failure_fails_unit_and_retries_next_boot(self):
        self.stub("growpart", "echo 'CHANGED: partition=1'")
        self.stub("resize2fs", "exit 1")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.done())

    def test_growpart_error_fails_without_touching_filesystem(self):
        self.stub("growpart", "echo 'FAILED: sfdisk error'; exit 2")
        self.stub("resize2fs", "true")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.done())
        self.assertEqual(self.calls_to("resize2fs"), [])

    def test_completed_marker_skips_rerun(self):
        self.markers.mkdir()
        (self.markers / ".zeropoint-resize-rootfs").touch()
        self.stub("growpart", "exit 99")
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls_to("growpart"), [])


if __name__ == "__main__":
    unittest.main()
