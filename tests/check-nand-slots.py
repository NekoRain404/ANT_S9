"""Offline tests for the only raw NAND write windows used by the installer."""
from pathlib import Path
from runpy import run_path
from unittest import TestCase, main

slot = run_path(str(Path(__file__).resolve().parents[1] / 'scripts/install-nand.py'))['slot']


class Slots(TestCase):
    def test_alignment(self):
        self.assertEqual(slot('dtb', 13001), (0x01020000, 0x20000, 0x3800))
        self.assertEqual(slot('kernel', 0x400001), (0x01100000, 0x420000, 0x400800))

    def test_no_out_of_slot_write(self):
        for name, size in [('dtb', 0), ('dtb', 0x20001), ('kernel', 0x800001), ('rootfs', 64), ('bootloader', 64)]:
            with self.subTest(name=name, size=size), self.assertRaises(ValueError):
                slot(name, size)


if __name__ == '__main__':
    main()
