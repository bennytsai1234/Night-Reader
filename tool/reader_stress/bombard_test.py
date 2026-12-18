import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bombard import change_events, common_shift, displacement, image_delta, reopen, row_shifts


class BombardTest(unittest.TestCase):
    def reopen_samples(self, indent, body, shift=0):
        # 兩組重開前後都沒移動。只看位移會把停在章名或錯行也算成通過。
        records = {}
        for case, (char, top) in [('indent', indent), ('body', body)]:
            location = dict(chapterIndex=3, charOffset=char)
            sample = dict(location=location, blocks=[[3, 0, 0, top], [3, 1, top, 900]],
                          alignment=0, tops=[10, 2], anchorY=315, firstLine=[0, 27],
                          paragraph=[7, 407])
            for action in ['before', 'exit', 'scalar', 'full', 'again']:
                records[f'{case}-{action}'] = sample
            records[f'{case}-saved'] = location
            if shift:
                records[f'{case}-full'] = dict(sample, blocks=[
                    [c, b, top + shift, bottom + shift] for c, b, top, bottom in sample['blocks']])
        with TemporaryDirectory() as temp, patch('bombard.frame_image', return_value=Image.new('RGB', (1, 1))):
            data = dict(cost=2, scale=2.625, samples=records)
            (Path(temp) / 'reopen.json').write_text(json.dumps(data), encoding='utf-8')
            return reopen(Path(temp))

    def test_reopen_rejects_chapter_title_in_both_samples(self):
        result = self.reopen_samples((0, 330), (0, 330))
        for case in ['indent', 'body']:
            self.assertTrue(result[case].get('issues'))

    def test_reopen_rejects_swapped_lines_and_mismatched_anchors(self):
        for indent, body in [((53, 90), (7, 300)), ((7, 90), (53, 300)), ((7, 300), (407, 90))]:
            with self.subTest(indent=indent, body=body):
                result = self.reopen_samples(indent, body)
                self.assertTrue(result['body'].get('issues'))
                self.assertEqual(bool(result['indent'].get('issues')), indent != (7, 300))

    def test_reopen_accepts_first_and_later_line_of_same_paragraph(self):
        result = self.reopen_samples((7, 300), (53, 90))
        self.assertEqual(result['indent']['issues'], [])
        self.assertEqual(result['body']['issues'], [])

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

    def test_jump_holds_old_page_and_finishes_at_requested_chapter(self):
        first = dict(phase='before', tick=0, scrolling=True, cover='none', position=123)
        fade = dict(first, tick=1, cover='fade', scrolling=False)
        last = dict(fade, tick=3, phase='still', cover='none', location=[11, 0, 120])
        rows = [first, fade, dict(fade, tick=2, cover='covered'), last]
        self.assertEqual(change_events('jump', rows, 2.625), [])
        fade['position'] = 125
        last['location'][0] = 10
        self.assertEqual(change_events('jump', rows, 2.625), [[1, '蓋紙時移動'], [3, '跳錯章']])

    def test_style_uses_release_trajectory_until_the_stop(self):
        first = dict(phase='before', tick=0, scrolling=True, done=False, generation=0,
                     target=123, position=123)
        last = dict(first, tick=3, phase='still', scrolling=False, target=150)
        self.assertEqual(change_events('style', [first, last], 2.625),
                         [[3, '切色偏離慣性'], [3, '慣性截斷']])
        self.assertEqual(change_events('style', [first, dict(last, position=150, done=True)], 2.625), [])

    def test_alpha_change_is_distinct_from_a_missing_stroke(self):
        with TemporaryDirectory() as temp:
            d = Path(temp)
            for i, alpha in enumerate([120, 120, 130, 0]):
                Image.new('RGBA', (2, 2), (5, 6, 7, alpha)).save(d / f'{i}.png')
            self.assertIsNone(image_delta(d, 0, 1))
            self.assertEqual(image_delta(d, 0, 2), dict(alpha=10, same_ink=True))
            self.assertFalse(image_delta(d, 0, 3)['same_ink'])

    def test_partial_pixel_shift_ignores_repeated_rows(self):
        before = Image.new('RGB', (1, 6), 'white')
        after = before.copy()
        for i, delta in [(0, 0), (1, 1), (3, 1)]:
            before.putpixel((0, i), (i, 0, 0))
            after.putpixel((0, i + delta), (i, 0, 0))
        self.assertEqual(row_shifts(before, after), {0: 1, 1: 2})

    def test_shift_after_correct_sampling_is_a_defect(self):
        for case in self.reopen_samples((7, 300), (53, 90), 21).values():
            self.assertTrue(case['issues'])

    def test_no_page_commands_cannot_pass(self):
        self.assertEqual(self.observe(phase='land', commands=[]), ['翻頁落點'])

    def test_change_requires_the_requested_layout(self):
        first = dict(phase='before', tick=0, scrolling=True, cover='none',
                     position=123, location=[3, 123, 0], font=18, width=400, height=600)
        last = dict(first, phase='still', tick=2, scrolling=False)
        for name in ['font', 'resize']:
            rows = [first, dict(first, tick=1, cover='covered'), last]
            self.assertTrue(change_events(name, rows, 2.625))
