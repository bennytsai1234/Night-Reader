"""錄影診斷的規則：每一格歸到哪一種原因、相鄰同原因的格子怎麼接成一段。

    python tool/frame_viewer/diagnose_test.py
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from diagnose import diagnose


def meta(frames, **extra):
    """frames：每格 (ms, 在動, {欄位: 值})。"""
    out = {'limitMs': 8.0, 'costs': [], 'moving': [], 'rebuilt': [], 'laidOut': [],
           'painted': [], 'before': [], 'syncIo': [], 'phases': []}
    for ms, moving, fields in frames:
        out['costs'].append(ms)
        out['moving'].append(moving)
        for key in ('rebuilt', 'laidOut', 'painted', 'before', 'syncIo'):
            out[key].append(fields.get(key, 0))
        out['phases'].append(fields.get('phase', ''))
    out.update(extra)
    return out


class CauseTest(unittest.TestCase):
    def causes(self, frames):
        return [r['cause'] for r in diagnose(meta([(1, True, {})] + frames))['runs']]

    def test_order_of_causes(self):
        # 書源管理實際錄到的幾種格子（2026-12-08）。
        self.assertEqual(self.causes([(143.5, True, {'before': 30.5, 'rebuilt': 456, 'laidOut': 197})]), ['data'])
        self.assertEqual(self.causes([(54.2, True, {'before': 0.5, 'rebuilt': 370, 'laidOut': 534})]), ['rebuild'])
        self.assertEqual(self.causes([(30.0, True, {'rebuilt': 12, 'laidOut': 610, 'painted': 715})]), ['layout'])
        self.assertEqual(self.causes([(9.0, True, {'rebuilt': 20, 'painted': 150})]), ['paint'])
        self.assertEqual(self.causes([(9.0, True, {'rebuilt': 3, 'painted': 10})]), ['other'])
        self.assertEqual(self.causes([(9.0, True, {'syncIo': 1, 'before': 8})]), ['io'])

    def test_gc_only_when_it_explains_the_overrun(self):
        frames = [(1, True, {}), (12.0, True, {}), (40.0, True, {'rebuilt': 300})]
        m = meta(frames, gcOld=[0, 9.0, 9.0])
        self.assertEqual([r['cause'] for r in diagnose(m)['runs']], ['gc', 'rebuild'])

    def test_small_before_is_not_data(self):
        self.assertEqual(self.causes([(9.0, True, {'before': 3.0, 'laidOut': 80})]), ['layout'])


class RunTest(unittest.TestCase):
    def test_joins_adjacent_frames_with_same_cause(self):
        frames = [(300, True, {'rebuilt': 400})]  # 第 0 格：點下去後第一格，不算進動畫中
        frames += [(9.0, True, {'painted': 150})] * 3
        frames += [(1.0, False, {})]  # 靜止
        frames += [(9.0, True, {'painted': 150})]
        frames += [(2.0, True, {})]  # 在動但在上限內
        frames += [(9.0, False, {'rebuilt': 500})]  # 靜止中再重都不算
        result = diagnose(meta(frames))
        self.assertEqual(result['over'], 4)
        self.assertEqual([(r['start'], r['end'], r['count']) for r in result['runs']], [(1, 3, 3), (5, 5, 1)])
        self.assertEqual(result['runs'][0]['minMs'], 9.0)

    def test_response_budget_even_when_still(self):
        for tap, first, over in [(4, 4, False), (4, 4.001, True), (0, 9, True), (None, 9, False)]:
            result = diagnose(meta([(first, False, {})], tapMs=tap))
            self.assertEqual(result['tap'] is not None, over)
            self.assertEqual(result['over'], 0)
        self.assertIsNone(diagnose(meta([], tapMs=10))['tap'])

    def test_tap_counts_tap_and_first_frame(self):
        self.assertIsNotNone(diagnose(meta([(346.7, True, {'rebuilt': 467})], tapMs=57.5))['tap'])
        self.assertIsNone(diagnose(meta([(2.0, True, {})], tapMs=1.0))['tap'])
        self.assertIsNone(diagnose(meta([(50.0, True, {})]))['tap'])  # 沒有點的段落


if __name__ == '__main__':
    unittest.main()
