"""正文快滑的停頓與系統更新訊號用同一段時間比對。"""
import unittest

from hitches import Hitch
from reader_scroll_report import breakdown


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


if __name__ == '__main__':
    unittest.main()
