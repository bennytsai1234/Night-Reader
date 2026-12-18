from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bombard import common_shift


class BombardTest(unittest.TestCase):
    def test_absolute_shift_uses_common_blocks_and_exposes_local_drift(self):
        before = [[3, 1, 10, 20], [3, 2, 20, 30]]
        after = [[3, 2, 38, 48], [3, 1, 27, 37], [4, 1, 48, 58]]
        self.assertEqual(common_shift(before, after), (17, 18))
        with self.assertRaises(ValueError):
            common_shift(before, after[2:])
