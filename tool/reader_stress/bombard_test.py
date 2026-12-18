from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bombard import common_shift, displacement


class BombardTest(unittest.TestCase):
    def test_absolute_shift_uses_common_blocks_and_exposes_local_drift(self):
        before = [[3, 1, 10, 20], [3, 2, 20, 30]]
        after = [[3, 2, 38, 48], [3, 1, 27, 37], [4, 1, 48, 58]]
        self.assertEqual(common_shift(before, after), (17, 18))
        with self.assertRaises(ValueError):
            common_shift(before, after[2:])

    def setUp(self):
        self.prev = dict(position=100, target=100, painted=100, finger=150, extent=[0, 100])
        self.row = dict(self.prev, phase='drag', step=20, finger=130,
                        blocks=[[1, 3, 0, 40]], scrolling=True)

    def observe(self, **changes):
        row = dict(self.row, **changes)
        return displacement(self.prev, row, row, 3)

    def test_true_edge_wait_and_temporary_extent_are_different(self):
        self.assertEqual(self.observe(), ['停住'])
        self.assertEqual(self.observe(waiting=True), ['待正文'])
        self.assertEqual(self.observe(blocks=[[2, 3, 0, 40]]), ['書界'])
        self.assertEqual(displacement(self.prev, self.row, dict(self.row, extent=[0, 170]), 3), ['停住'])

    def test_independent_step_and_physics(self):
        self.assertEqual(self.observe(position=110, painted=110), ['少走'])
        self.assertEqual(self.observe(position=130, painted=130), ['跳段'])
        self.assertEqual(self.observe(position=120, painted=121), [])
        self.assertEqual(self.observe(position=120, painted=122), ['跳段'])
        self.assertEqual(self.observe(phase='fling', scrolling=False), ['慣性截斷'])
        self.assertEqual(self.observe(phase='hold', step=0, position=100.25), ['位置修正'])
        with self.assertRaises(ValueError):
            self.observe(finger=200)

    def test_page_turn(self):
        self.assertEqual(self.observe(phase='page', position=97), ['反向'])
        self.assertEqual(self.observe(phase='land', commands=[True]*3), [])
        self.assertEqual(self.observe(phase='land', commands=[False]), ['翻頁落點'])
