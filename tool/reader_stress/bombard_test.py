import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bombard import change, check_illustration, change_events, common_shift, displacement, image_delta, reopen, reopen_issues, row_shifts, failures


class BombardTest(unittest.TestCase):
    def reopen_samples(self, indent, body, shift=0, changed=None, blank=False):
        # 兩組重開前後都沒移動。只看位移會把停在章名或錯行也算成通過。
        records = {}
        for case, (char, top) in [('indent', indent), ('body', body)]:
            location = dict(chapterIndex=3, charOffset=char)
            sample = dict(location=location, blocks=[[3, 0, 0, top], [3, 1, top, 900]],
                          alignment=0, tops=[10, 2], anchorY=315, firstLine=[0, 27],
                          paragraph=[7, 407], targetLine=[0, 27] if case == 'indent' else [81, 108])
            for action in ['before', 'exit', 'scalar', 'full', 'again']:
                records[f'{case}-{action}'] = sample
            records[f'{case}-saved'] = location
            if shift:
                records[f'{case}-full'] = dict(sample, blocks=[
                    [c, b, top + shift, bottom + shift] for c, b, top, bottom in sample['blocks']])
        def sample_image(folder, name, background):
            image = Image.new('RGB', (4, 4), 'white')
            if not blank:
                for y in range(4):
                    image.putpixel((0, y), (0, 0, 0))
            if name == changed:
                image.putpixel((2, 2), (254, 255, 255))
            return image

        with TemporaryDirectory() as temp, patch('bombard.frame_image', side_effect=sample_image):
            data = dict(cost=2, scale=2.625, width=4, height=4, samples=records)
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

    def test_reopen_requires_identifiable_text_rows(self):
        with self.assertRaisesRegex(ValueError, '可辨識'):
            self.reopen_samples((7, 300), (53, 90), blank=True)

    def test_reopen_detects_one_pixel_change_without_geometry_shift(self):
        result = self.reopen_samples((7, 300), (53, 90), changed='body-full')
        self.assertEqual(result['indent']['issues'], [])
        self.assertEqual(result['body']['issues'], ['full 重開像素不同'])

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

    def test_illustration_requires_color_inside_the_image_block(self):
        row = dict(blocks=[[0, 1, 20, 80]])
        page = Image.new('RGB', (60, 100), 'blue')
        for color in ['blue', (0, 0, 1)]:
            with self.assertRaisesRegex(ValueError, '明暗圖案'):
                check_illustration(row, Image.new('RGB', page.size, color))
        page.paste('yellow', (0, 20, 30, 80))
        check_illustration(row, page)
        page.paste('white', (0, 20, 60, 80))
        page.putpixel((30, 50), (255, 0, 0))
        with self.assertRaisesRegex(ValueError, '彩色插圖'):
            check_illustration(row, page)
        with self.assertRaisesRegex(ValueError, '插圖段落'):
            check_illustration(dict(blocks=[]), page)

    def test_page_turn(self):
        self.assertEqual(self.observe(phase='page', position=97), ['反向'])
        self.assertEqual(self.observe(phase='land', commands=[True]*3), [])
        self.assertEqual(self.observe(phase='land', commands=[False]), ['翻頁落點'])

    def test_jump_holds_old_page_and_finishes_at_requested_chapter(self):
        first = dict(phase='before', scale=2.625, tick=0, scrolling=True, cover='none', position=123)
        fade = dict(first, tick=1, cover='fade', scrolling=False)
        last = dict(fade, tick=3, phase='still', cover='none', location=[11, 0, 120])
        rows = [first, fade, dict(fade, tick=2, cover='covered'), last]
        self.assertEqual(change_events('jump', rows, 2.625), [])
        fade['position'] = 125
        last['location'][0] = 10
        self.assertEqual(change_events('jump', rows, 2.625), [[1, '蓋紙時移動'], [3, '跳錯章']])

    def test_style_uses_release_trajectory_until_the_stop(self):
        first = dict(phase='before', scale=2.625, tick=0, scrolling=True, done=False, generation=0,
                     target=123, position=123, color=0xff000000)
        last = dict(first, tick=3, phase='still', scrolling=False, target=150, color=0xff3e3422)
        self.assertEqual(change_events('style', [first, last], 2.625),
                         [[3, '切色偏離慣性'], [3, '慣性截斷']])
        self.assertEqual(change_events('style', [first, dict(last, position=150, done=True)], 2.625), [])

    def test_style_detects_transient_changes(self):
        before = dict(phase='before', scale=3, tick=0, scrolling=True, done=False,
                      generation=0, target=100, position=100, color=0xff000000)
        first = dict(before, tick=1, phase='first', color=0xff3e3422)
        last = dict(first, tick=3, phase='still', scrolling=False, done=True)
        for field, value, fault in [('color', before['color'], '切色後字色改變'),
                                    ('generation', 1, '切色觸發重排')]:
            with self.subTest(field=field):
                middle = dict(first, tick=2, phase='during', **{field: value})
                self.assertIn([2, fault], change_events('style', [before, first, middle, last], 3))

    def test_change_requires_continuous_samples(self):
        with TemporaryDirectory() as temp:
            folder = Path(temp)
            (folder / 'jump').mkdir()
            for ticks in ([1, 2, 4, 4, 4], [1, 2, 2, 2, 2], [1, 2, 3, 4, 4]):
                rows = [dict(tick=t, phase=p, scale=3) for t, p in zip(
                    ticks, ('before', 'first', 'during', 'end', 'still'))]
                (folder / 'jump/change.json').write_text(json.dumps(rows))
                with self.assertRaisesRegex(ValueError, '取樣'):
                    change(folder, 'jump')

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
        first = dict(phase='before', scale=2.625, tick=0, scrolling=True, cover='none',
                     position=123, location=[3, 123, 0], font=18, width=400, height=600)
        last = dict(first, phase='still', tick=2, scrolling=False)
        for name in ['font', 'resize']:
            rows = [first, dict(first, tick=1, cover='covered'), last]
            self.assertTrue(change_events(name, rows, 2.625))

    def test_reopen_requires_the_requested_line(self):
        before = dict(anchorY=85, blocks=[[3, 1, 0, 900]], firstLine=[0, 27],
                      paragraph=[7, 407], location=dict(chapterIndex=3, charOffset=53))
        with self.assertRaisesRegex(ValueError, '指定行'):
            reopen_issues('body', before, before['location'], 1)
        self.assertTrue(reopen_issues('body', dict(before, targetLine=[54, 81]),
                                      before['location'], 1))

    def test_missing_color_or_height_is_not_success(self):
        first = dict(phase='before', scale=2.625, tick=0, scrolling=True, cover='none', generation=0,
                     target=123, position=123, location=[3, 0, 0], width=400, height=600)
        last = dict(first, phase='still', tick=2, scrolling=False, done=True, width=320)
        del last['height']
        for name in ('resize', 'style'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                change_events(name, [first, dict(first, cover='covered'), last], 2.625)

    def test_wrong_color_with_identical_coverage_fails(self):
        with TemporaryDirectory() as temp:
            d = Path(temp)
            for i, color in enumerate(['black', 'red']):
                Image.new('RGBA', (2, 2), color).save(d / f'{i}.png')
            case = dict(issues=[['first', '切色首拍像素不同']], color=image_delta(d, 0, 1))
            self.assertEqual(failures(dict(reopen={}, motion={}, changes={'style': case})), ['style'])

    def test_style_rejects_shared_wrong_color_and_accepts_antialiasing(self):
        with TemporaryDirectory() as temp:
            d = Path(temp)
            for i, alpha in enumerate([100, 115]):
                Image.new('RGBA', (2, 2), (255, 0, 0, alpha)).save(d / f'{i}.png')
            self.assertTrue(image_delta(d, 0, 1, 0xffff0000)['same_ink'])
            self.assertFalse(image_delta(d, 0, 1, 0xff000000)['same_ink'])
            self.assertFalse(image_delta(d, 0, 0, 0xff000000)['same_ink'])

    def test_blank_strips_and_last_row(self):
        with TemporaryDirectory() as temp:
            d = Path(temp)
            im = Image.new('RGBA', (2, 257))
            im.save(d / 'blank.png')
            self.assertFalse(image_delta(d, 'blank', 'blank', 0xff000000)['same_ink'])
            im.putpixel((0, 128), (0, 0, 0, 200))
            im.save(d / 'a.png')
            self.assertIsNone(image_delta(d, 'a', 'a', 0xff000000))
            im.putpixel((0, 128), (0, 0, 0, 210))
            im.putpixel((0, 256), (255, 0, 0, 255))
            im.save(d / 'b.png')
            self.assertEqual(image_delta(d, 'a', 'b', 0xff000000), dict(alpha=255, same_ink=False))

    def test_opaque_ink_cannot_become_translucent(self):
        with TemporaryDirectory() as temp:
            d = Path(temp)
            for i, alpha in enumerate([255, 1]):
                Image.new('RGBA', (2, 2), (0, 0, 0, alpha)).save(d / f'{i}.png')
            self.assertFalse(image_delta(d, 0, 1, 0xff000000)['same_ink'])

    def test_invalid_scale_cannot_conceal_motion(self):
        for scale in [0, -1, float('nan'), float('inf')]:
            with self.subTest(scale=scale), self.assertRaisesRegex(ValueError, '倍率'):
                change_events('style', [dict(scale=scale), dict(scale=scale)], scale)
        with self.assertRaisesRegex(ValueError, '倍率'):
            change_events('style', [dict(scale=2.625), dict(scale=3)], 2.625)
