"""同一時段不可重複計時，滑行越過固定窗後仍要檢查顯示間隔。"""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from reader_raster_report import (
    BEAT_NS, Intervals, during, gesture_rows, intervals, main, phase_summary, queue_summary, snapshots,
)


class RasterTest(unittest.TestCase):
    def test_counts_work_started_between_consecutive_draws(self):
        frames = [SimpleNamespace(ts=ts) for ts in [1, 10, 30, 48, 60]]
        work = Intervals([(2, 4), (8, 9), (12, 14), (16, 25), (30, 35), (58, 59), (60, 66)])
        full = [SimpleNamespace(ts=ts) for ts in [4, 8, 10, 35, 60]]
        self.assertEqual(queue_summary(frames, work, full, 8, 60), [3, 5, 2, 1, 11e-6, 3])
        self.assertEqual(queue_summary(frames, Intervals([]), [], 8, 60), [3, 0, 0, 0, 0, 0])

    def test_sync_and_async_snapshot_work_is_counted_once(self):
        rows = {
            'SnapshotDisplayList (impeller)': [(10, 20)],
            'DoMakeRasterSnapshot': [(11, 18), (36, 12), (55, -1)],
        }

        def slices(thread, name):
            self.assertEqual(thread, 4)
            return [SimpleNamespace(ts=ts, dur=dur) for ts, dur in rows[name]]

        spans = snapshots(SimpleNamespace(raster=4, slices=slices))
        self.assertEqual(spans.spans, [[10, 30], [36, 48]])
        self.assertEqual(spans.duration(20, 40), 14)

    def test_offscreen_glyphs_are_not_lost_or_added_twice(self):
        groups = [Intervals(rows) for rows in (
            [(12, 20)], [(2, 10), (4, 8)], [(4, 9), (13, 17)],
            [(4, 7)], [(1, 20)])]
        self.assertEqual(during(3, 18, *groups),
                         [7e-6, 9e-6, 5e-6, 3e-6, 15e-6, 9e-6])

    def test_gesture_extent_preserves_short_glide_and_long_tail(self):
        t = SimpleNamespace(ms=lambda ts: ts)
        events = [SimpleNamespace(ts=ts) for ts in [0, 2, 10, 12]]
        self.assertEqual(list(gesture_rows(t, events, [1, 3, 10, 18, 3000])),
                         [[1, 0, 2, 3, 2, 2e-6], [2, 10, 12, 3000, 3, 2982e-6]])
        with self.assertRaises(ValueError):
            list(gesture_rows(t, events, [1, 2, 10, 18]))

    def test_phase_summary_excludes_outside_and_incomplete_work(self):
        spans = [SimpleNamespace(ts=i, dur=d) for i, d in
                 enumerate([10**9, -1, 8333334, 8333335, 40000000, 10**9])]
        self.assertEqual(phase_summary(spans, 1, 4)[:6], [3, 2, 1, 8.333335, 40, 40])
        self.assertEqual(phase_summary([], 1, 2)[3:6], ['', '', ''])

    def test_clips_nested_and_disjoint_slices(self):
        spans = Intervals([(28, 34), (1, 8), (4, 7), (6, 20), (34, 43)])
        self.assertEqual(list(spans.overlap(7, 36)), [(7, 20), (28, 36)])
        self.assertEqual(spans.duration(7, 36), 21)
        self.assertEqual(spans.duration(20, 28), 0)

    def test_counts_only_scheduled_overlap(self):
        scheduled = Intervals([(1, 5), (10, 14), (25, 30)])
        atlas = Intervals([(2, 12), (3, 10), (20, 28)])
        self.assertEqual(scheduled.outside(0, 26, atlas), 3)
        with_swap = Intervals(atlas.spans + [(11, 14)])
        self.assertEqual(scheduled.outside(0, 26, with_swap), 1)

    def test_delayed_frame_across_threshold_or_next_touch_is_not_dropped(self):
        a, b = 1_299_000_000, 1_432_477_154
        c, d = 1_600_000_000, 1_616_666_667
        rows = list(intervals([a, b, c, d], [1, c+1000], [0, d]))
        self.assertEqual(rows[-3:], [(1, '畫面間隔', a, b),
                                     (1, '畫面間隔', b, c),
                                     (2, '畫面間隔', c, d)])
        self.assertEqual(rows[1], (2, '按下至下一張', c+1000, d))

    def test_single_beat_has_only_timestamp_rounding_allowance(self):
        self.assertEqual(BEAT_NS, 8333334)
        times = [0, 8333333, 16666667, 25000002, 35000002]
        gaps = list(intervals(times, [0], [0, 40000000]))[1:]
        self.assertEqual([b-a > BEAT_NS for _, _, a, b in gaps],
                         [False, False, True, True])

    def test_missing_truncated_or_reordered_frames(self):
        for times, starts, ticks in [
            ([1], [0], [0, 5]),
            ([1, 3], [0, 4], [0, 5]),
            ([1, 3], [0], [0, 2]),
            ([1, 3, 2], [0], [0, 5]),
        ]:
            with self.subTest(times=times, starts=starts, ticks=ticks), self.assertRaises(ValueError):
                list(intervals(times, starts, ticks))

    @patch('reader_raster_report.Trace')
    @patch('reader_raster_report.analyse')
    def test_pass_requires_both_directions_at_120_hz_with_no_delays(self, analyse, trace):
        with TemporaryDirectory() as directory, redirect_stderr(StringIO()), redirect_stdout(StringIO()):
            folder = Path(directory)

            def status(name, hz=120, late=0, multi=0):
                analyse.return_value = (['scene', hz, 30, late, multi, 30, 0, 0, 0],
                                        [6_000_000] * 29 + [7_000_000])
                return main([directory, str(folder / name)])

            for scene in ('r-forward', 'r-scroll'):
                for n in range(1, 4):
                    (folder / f'scene-{scene}-{n}.pftrace').touch()
            self.assertEqual(status('ok'), 0)
            report = (folder / 'ok' / 'phases.tsv').read_text(encoding='utf-8')
            for direction in ('r-forward', 'r-scroll'):
                self.assertIn(f'{direction}\t畫面間隔\t90\t0\t0\t6.0\t6.0\t7.0', report)
            self.assertEqual(status('time', late=1), 1)
            self.assertEqual(status('signal', multi=1), 1)
            self.assertEqual(status('hz', hz=60), 2)
            self.assertNotIn('畫面間隔', (folder / 'hz' / 'phases.tsv').read_text(encoding='utf-8'))
            trace.side_effect = SystemExit('追蹤資料缺漏')
            self.assertEqual(status('bad'), 2)
            trace.side_effect = None
            (folder / 'scene-r-forward-3.pftrace').unlink()
            self.assertEqual(status('short', late=1), 2)


if __name__ == '__main__':
    unittest.main()
