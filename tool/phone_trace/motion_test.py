"""動畫間隔與前後兩張畫面重疊處理的回歸測試。"""
import unittest
from types import SimpleNamespace as Row

from trace_common import Trace
from hitches import find


class Capture:
    main = 1
    raster = 2
    t0 = 0
    ms = Trace.ms
    frame_map = Trace.frame_map

    def __init__(self, intervals):
        self.times = [100_000_000]
        for gap in intervals:
            self.times.append(self.times[-1] + gap * 1_000_000)
        self.begins = [Row(ts=t-5_000_000, dur=4_000_000) for t in self.times]
        self.submits = [Row(ts=t-3_000_000) for t in self.times]

    def slices(self, utid, name):
        return self.submits

    def begin_frames(self):
        return self.begins

    def draws(self):
        return [Row(ts=t-2_000_000, dur=1_000_000) for t in self.times]

    def _latches(self):
        return [t-500_000 for t in self.times]

    def _pending(self):
        return [Row(ts=t-delta, track_id=1, value=v) for t in self.times
                for delta, v in [(900_000, 1), (500_000, 0)]]

    def shown(self):
        return [Row(at=t, latch=l) for t, l in zip(self.times, self._latches())]

    def q(self, sql):
        if 'queueBuffer' in sql:
            return [Row(ts=t-1_000_000) for t in self.times]
        if 'sum(min' in sql:
            return [Row(d=50_000_000)]
        return []


class MotionTest(unittest.TestCase):
    def test_queued_frame(self):
        t = Capture([16])
        t.begins[1].ts = t.times[0]-2_500_000
        t.begins[1].dur = 17_000_000
        paired = t.frame_map(t.shown(), t.begins, t.draws())
        self.assertIs(paired[t.times[0]][0], t.begins[0])
        self.assertIs(paired[t.times[1]][0], t.begins[1])

    def test_no_submit(self):
        t = Capture([16])
        t.submits.pop(0)
        self.assertIsNone(t.frame_map(t.shown(), t.begins, t.draws())[t.times[0]][0])

    def test_slow_motion_and_idle(self):
        for gaps, expected in [([16, 16, 16, 16], '持續偏慢'),
                               ([16, 32, 16, 25], '忽快忽慢')]:
            hits = find(Capture(gaps))[1]
            self.assertTrue(hits)
            self.assertEqual({h.pattern for h in hits}, {expected})
        self.assertFalse(find(Capture([250, 250, 250]))[1])

    def test_single_hitch(self):
        hits = find(Capture([8, 8, 24, 8, 8]))[1]
        self.assertEqual([h.gap for h in hits], [24])


if __name__ == '__main__':
    unittest.main()
