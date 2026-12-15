"""正文快滑的停頓與系統更新訊號用同一段時間比對。"""
from contextlib import redirect_stdout, redirect_stderr
from io import StringIO
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from hitches import Hitch
from reader_scroll_report import breakdown, check_motion, main


def hitch(at, extra=2, **kwargs):
    return Hitch(at=at, gap=24, extra=extra, this_ui=2, ui=10, ra=10, other=0,
                 line='', **kwargs)


class ScrollReportTest(unittest.TestCase):
    def test_count_each_delay_once_even_when_reasons_overlap(self):
        self.assertEqual(breakdown([hitch(47)], [0, 8, 25, 45, 52]), (1, 1, 1, 0))

    def test_touching_endpoints_and_mild_hitches_do_not_count(self):
        self.assertEqual(breakdown([hitch(44), hitch(68, 1)],
                                   [0, 20, 28, 36, 44, 70]), (1, 1, 0, 0))

    def test_unmatched_frame_still_has_a_display_interval(self):
        self.assertEqual(breakdown([hitch(36, matched=False)],
                                   [0, 8, 32, 40]), (0, 0, 1, 1))

    def test_first_observed_gap_can_overlap_an_earlier_start(self):
        self.assertEqual(breakdown([hitch(25)], [4, 24, 32]), (1, 1, 1, 0))

    def test_mild_breakdown_keeps_unmatched_hitches(self):
        self.assertEqual(
            breakdown([hitch(25, 1), hitch(25), hitch(25, 1, matched=False)],
                      [4, 24, 32], mild=True),
            (1, 1, 2, 1),
        )

    def test_no_motion_or_unfinished_gesture_cannot_pass(self):
        events = [SimpleNamespace(ts=t, name=name) for t in (0, 2_000_000_000, 4_000_000_000)
                  for name in ('ACTION_DOWN', 'ACTION_UP')]
        frames = [SimpleNamespace(at=t) for t in range(0, 6_000_000_000, 8_333_333)]
        check_motion(events, frames, 1_300_000_000)
        with self.assertRaises(ValueError):
            check_motion(events[:-1], frames, 1_300_000_000)
        with self.assertRaises(ValueError):
            check_motion(events, frames[:300], 1_300_000_000)

    def test_strict_checks_every_round_and_rejects_a_single_mild_hitch(self):
        with TemporaryDirectory() as folder, redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            files = [Path(folder, f'scene-r-forward-{i}.pftrace') for i in range(1, 4)]
            args = ['report', '--strict', '--scene', 'r-forward', folder]
            for file in files[:2]:
                file.touch()
            with patch.object(sys, 'argv', args), patch('reader_scroll_report.summarize') as summary:
                with self.assertRaises(SystemExit) as error:
                    main()
                self.assertEqual(error.exception.code, 2)
                files[2].touch()
                clean = (590, 0, 0, 0)
                for dirty in [(589, 1, 0, 0), (588, 0, 1, 0), (585, 0, 0, 1)]:
                    summary.side_effect = [clean, dirty, clean]
                    with self.assertRaises(SystemExit) as error:
                        main()
                    self.assertIn('未通過', error.exception.code)
                summary.side_effect = [clean] * 3
                main()


if __name__ == '__main__':
    unittest.main()
