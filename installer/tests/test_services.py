"""python3 -m unittest discover installer/tests"""

import importlib.util
import os
import sys
import tempfile
import time
import unittest
from types import SimpleNamespace

FILES = os.path.join(os.path.dirname(__file__), "..", "files")
sys.path.insert(0, FILES)


def load(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), f"{FILES}/{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


common, eject, shutdown = load("xdj_common"), load("xdj-eject"), load("xdj-shutdown")


def disk(path, tran, *points):
    return {"path": path, "tran": tran, "mountpoints": [None],
            "children": [{"path": f"{path}{i + 1}", "tran": None, "mountpoints": [p]}
                         for i, p in enumerate(points)]}


class Sticks(unittest.TestCase):
    def find(self, *disks):
        return eject.find_sticks({"blockdevices": list(disks)})

    def test_a_stick_with_every_partition(self):
        self.assertEqual(
            self.find(disk("/dev/mmcblk0", "mmc", "/boot/firmware", "/"),
                      disk("/dev/sda", "usb", "/media/usb0", "/media/usb1")),
            {"/dev/sda": ["/media/usb0", "/media/usb1"]})

    def test_never_the_usb_disk_the_system_runs_from(self):
        self.assertEqual(self.find(disk("/dev/sda", "usb", "/", "/media/usb0")), {})

    def test_a_stick_with_no_partition_table(self):
        self.assertEqual(
            self.find({"path": "/dev/sdb", "tran": "usb", "mountpoints": ["/run/media/dj/X"]}),
            {"/dev/sdb": ["/run/media/dj/X"]})

    def test_lsblk_as_a_list(self):
        # What lsblk 2.41 prints without the NAME column: no tree at all
        self.assertEqual(
            self.find({"name": "sda", "pkname": None, "path": "/dev/sda", "tran": "usb",
                       "mountpoints": []},
                      {"name": "sda1", "pkname": "sda", "path": "/dev/sda1", "tran": None,
                       "mountpoints": ["/media/usb0"]},
                      {"name": "mmcblk0", "pkname": None, "path": "/dev/mmcblk0",
                       "tran": "mmc", "mountpoints": []},
                      {"name": "mmcblk0p2", "pkname": "mmcblk0", "path": "/dev/mmcblk0p2",
                       "tran": "mmc", "mountpoints": ["/"]}),
            {"/dev/sda": ["/media/usb0"]})

    def test_unmounted_or_not_usb(self):
        self.assertEqual(self.find(disk("/dev/sda", "usb", None),
                                   disk("/dev/nvme0n1", "nvme", "/media/data")), {})


class Holding(unittest.TestCase):
    def setUp(self):
        self.count = 0
        self.hold = eject.Hold(63, 0.05, self.fired)

    def fired(self):
        self.count += 1

    def send(self, kind, velocity=127, note=63, channel=0):
        self.hold.message(SimpleNamespace(type=kind, note=note, velocity=velocity, channel=channel))

    def test_held_long_enough(self):
        self.send("note_on")
        time.sleep(0.15)
        self.assertEqual(self.count, 1)

    def test_released_before(self):
        for release in (("note_off", 0), ("note_on", 0)):
            self.send("note_on")
            self.send(*release)
        time.sleep(0.15)
        self.assertEqual(self.count, 0)

    def test_the_encoder_on_channel_3_is_not_the_button(self):
        self.send("note_on", channel=2)
        time.sleep(0.15)
        self.assertEqual(self.count, 0)


class Power(unittest.TestCase):
    def off_at(self, kind, states, seconds=2.0):
        """The second at which it powers off, given (second, closed) pairs."""
        power = shutdown.PowerSwitch(kind, seconds)
        for now, closed in states:
            if power.update(closed, now):
                return now
        return None

    def test_switch_opened(self):
        self.assertEqual(self.off_at("switch", [(0, True), (1, False), (1.2, False), (1.6, False)]), 1.6)

    def test_switch_bounce(self):
        self.assertIsNone(self.off_at("switch", [(0, True), (1, False), (1.1, True), (1.6, False)]))

    def test_nothing_wired_never_powers_off(self):
        self.assertIsNone(self.off_at("switch", [(t, False) for t in range(60)]))

    def test_button_held(self):
        self.assertEqual(self.off_at("button", [(0, False), (1, True), (2, True), (3, True)]), 3)

    def test_button_tapped(self):
        self.assertIsNone(self.off_at("button", [(0, False), (1, True), (2, False), (3, False)]))

    def test_button_set_for_what_is_a_closed_switch(self):
        self.assertIsNone(self.off_at("button", [(t, True) for t in range(60)]))


class Config(unittest.TestCase):
    def test_values_comments_and_nonsense(self):
        with tempfile.NamedTemporaryFile("w", suffix=".conf") as f:
            f.write("# EJECT_NOTE=1\nEJECT_NOTE = 72\nEJECT_SECONDS=x\n\n")
            f.flush()
            config = common.read_config(f.name)
        self.assertEqual(common.number(config, "EJECT_NOTE", 63), 72)
        self.assertEqual(common.number(config, "EJECT_SECONDS", 3.0), 3.0)
        self.assertEqual(common.number(config, "MENU_SECONDS", 3.0), 3.0)


if __name__ == "__main__":
    unittest.main()
