"""已知路徑的自動驗證。正常變速、反向和停穩都要通過，單幀異常不可放過。"""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import math
from pathlib import Path
from shutil import copytree
from tempfile import TemporaryDirectory
import unittest

from PIL import Image, ImageDraw

from quality import compare, inspect, main, movement, snap


class QualityTest(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        self.book = Image.new('RGB', (48, 480), 'white')
        draw = ImageDraw.Draw(self.book)
        for i in range(480):
            draw.line((1, i, 2 + i % 40, i), fill=(i % 251, 0, i % 139))
        route = [0, .25, .5, 1, 4, 12, 36, 70, 110, 160, 216, 216, 160, 110, 70,
                 36, 12, 4, 1, .5, .25, 0, 0, 0]
        self.rows = []
        for i, y in enumerate(route):
            offset = snap(y)
            blocks = [[n, 0, n*96-offset, (n+1)*96-offset] for n in range(4)
                      if n*96 < offset+96 and (n+1)*96 > offset]
            self.rows.append(dict(frame=i, target=y, position=y, blocks=blocks))
            self.save(i, self.page(offset))
        self.write_records()
        (self.folder / 'complete.json').write_text(json.dumps(
            dict(frames=len(route), width=48, height=96, scale=1, dark=False, settled=True,
                 visible=[0, 3], saved=[0, 3])))

    def write_records(self):
        (self.folder / 'frames.jsonl').write_text(
            ''.join(json.dumps(r)+'\n' for r in self.rows))

    def page(self, y):
        return self.book.crop((0, y, 48, y+96))

    def save(self, i, page):
        page.save(self.folder / f'{i}.png')

    def codes(self):
        return inspect(self.folder)['counts']

    def status(self):
        with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            return main([str(self.folder)])

    def test_subpixel_acceleration_reverse_and_hold(self):
        self.assertEqual(self.codes(), {})
        self.assertEqual(self.status(), 0)

    def test_compare_pixels_including_alpha_across_encodings(self):
        ref = copytree(self.folder, self.folder / 'original')
        page = self.page(1).convert('RGBA')
        self.save(3, page)
        self.assertEqual(compare(self.folder, ref)['errors'], [])
        for pixel in [(10, 20, 30, 255), (255, 255, 255, 254)]:
            page.putpixel((43, 5), pixel)
            self.save(3, page)
            self.assertEqual(compare(self.folder, ref)['errors'],
                             [dict(frame=3, bounds=(43, 5, 44, 6))])

    def test_compare_requires_matching_replays(self):
        ref = copytree(self.folder, self.folder / 'original')
        with self.assertRaises(ValueError):
            compare(self.folder, self.folder)
        self.rows[3]['target'] += .25
        self.write_records()
        with self.assertRaisesRegex(ValueError, '第 3 幀手勢不同'):
            compare(self.folder, ref)

    def test_single_frame_movement_errors(self):
        for y, kind in [(12, '畫面停住'), (10, '違反手勢方向'), (39, '位移突跳')]:
            with self.subTest(kind):
                self.save(6, self.page(y))
                self.assertIn(kind, self.codes())
                self.assertEqual(self.status(), 1)

    def test_same_target_must_survive_rounding_and_negative_offsets(self):
        self.assertEqual(snap(-.5), -1)
        self.assertEqual(snap(math.nextafter(.5, 0)), 0)
        self.assertEqual(snap(math.nextafter(-.5, 0)), 0)
        self.rows[2].update(position=.5-1e-12, blocks=[[0, 0, 0, 96]])
        self.save(2, self.page(0))
        self.write_records()
        self.assertIn('同目標整頁位移', self.codes())

    def test_stationary_across_subpixel_threshold(self):
        self.rows[3].update(target=.5, position=.5)
        self.rows[18].update(target=.5, position=.5)
        self.rows[2].update(position=.5-1e-12, blocks=[[0, 0, 0, 96]])
        self.save(2, self.page(0))
        self.write_records()
        self.assertIn('停住時漂移', self.codes())

    def test_raw_position_is_not_the_painted_position(self):
        for row in self.rows:
            row['painted'] = snap(row['target']) - 1 / 1024
        self.rows[2]['position'] = math.nextafter(.5, 0)
        self.write_records()
        self.assertEqual(self.codes(), {})
        self.rows[2]['painted'] -= 1
        self.write_records()
        self.assertIn('繪製偏離手勢', self.codes())
        self.assertIn('段落位置改變', self.codes())

    def test_missing_line_in_newly_exposed_strip_at_turn(self):
        page = self.page(216)
        page.paste('white', (0, 84, 48, 92))
        self.save(10, page)
        self.assertIn('同位置畫面不一致', self.codes())

    def test_one_pixel_drift_at_rest(self):
        self.save(21, self.page(1))
        self.assertIn('停住時漂移', self.codes())

    def test_moved_line_and_flicker(self):
        a = self.page(12)
        b = self.page(36)
        b.paste(self.page(35).crop((0, 20, 48, 31)), (0, 20))
        self.assertEqual(movement(a, b, 24)['kind'], '局部錯位')
        b = self.page(36)
        b.putpixel((17, 12), (1, 2, 3))
        change = movement(a, b, 24)
        self.assertEqual(change['kind'], '筆畫或亮度變動')
        self.assertEqual(change['rect'], [17, 12, 18, 13])

    def test_blank_and_geometry(self):
        self.save(21, Image.new('RGB', (48, 96), 'white'))
        self.rows[5]['blocks'][1][2] += 2
        self.rows[6]['blocks'][1][2] -= 3
        self.rows[7]['position'] += 4
        self.write_records()
        self.assertTrue({'整頁空白', '整段空白', '同位置畫面不一致',
                         '段落缺口', '段落重疊', '捲動未跟手'} <= self.codes().keys())

    def test_saved_position_and_settling_are_independent(self):
        p = self.folder / 'complete.json'
        meta = json.loads(p.read_text())
        meta.update(saved=[0, 4], settled=False)
        p.write_text(json.dumps(meta))
        self.assertEqual(self.codes(), {'保存位置與畫面不一致': 1, '放手後未停穩': 1})

    def test_missing_frame_and_incomplete_run_are_not_passes(self):
        (self.folder / '3.png').unlink()
        self.assertEqual(self.status(), 2)
        self.save(3, self.page(1))
        self.rows.pop()
        self.write_records()
        self.assertEqual(self.status(), 2)


if __name__ == '__main__':
    unittest.main()
