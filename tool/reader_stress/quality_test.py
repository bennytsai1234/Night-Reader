"""已知路徑的自動驗證。正常變速、反向和停穩都要通過，單幀異常不可放過。"""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import math
from pathlib import Path
from shutil import copytree
from tempfile import TemporaryDirectory
import unittest
import zlib

from PIL import Image, ImageDraw

from quality import against_ideal, compare, inspect, inspect_blocks, judge, main, movement, snap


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
                 environment='fixture', visible=[0, 3], saved=[0, 3])))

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

    def test_block_order_even_when_pixels_match(self):
        ink = Image.new('L', (10, 20), 255)
        for key in [(0, 3), (0, 0), (2, 0), (1, 1)]:
            errors = inspect_blocks([[0, 1, 0, 10], [*key, 10, 20]], ink)
            self.assertEqual(errors[0]['kind'], '段落順序錯誤')
        mixed = [[0, 0, 0, 5], [0, 2, 5, 10], [0, 2, 10, 20]]
        self.assertEqual([e['kind'] for e in inspect_blocks(mixed, ink)], ['段落順序錯誤', '段落重複'])
        with self.assertRaises(ValueError):
            inspect_blocks(mixed + [[0, 3, 20, float('nan')]], ink)
        self.assertFalse(inspect_blocks([[1, 0, 10, 20], [0, 1, 0, 10]], ink))
        ideal = self.ideal()
        self.rows[9]['blocks'].reverse()
        for i, block in enumerate(self.rows[9]['blocks']):
            block[2:] = [32*i, 32*(i+1)]
        self.write_records()
        self.assertIn(9, against_ideal(self.folder, ideal)['failed'])

    def test_full_row_gap_at_either_edge_is_a_defect(self):
        ink = Image.new('L', (10, 20), 255)
        self.assertFalse(inspect_blocks([[0, 1, .026, 19.55]], ink))
        for top, bottom in [(1, 20), (0, 19)]:
            self.assertEqual(inspect_blocks([[0, 1, top, bottom]], ink)[0]['kind'], '段落缺口')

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

    def test_identical_files_must_still_decode(self):
        path = self.folder / '0.png'
        data = bytearray(path.read_bytes())
        start = data.index(b'IDAT')
        end = start + 4 + int.from_bytes(data[start - 4:start], 'big')
        data[start + 4] = 0  # 破壞壓縮資料，保留正確的 PNG 區塊校驗碼。
        data[end:end + 4] = zlib.crc32(data[start:end]).to_bytes(4, 'big')
        path.write_bytes(data)
        ref = copytree(self.folder, self.folder / 'original')
        with redirect_stderr(StringIO()), redirect_stdout(StringIO()):
            self.assertEqual(main([str(self.folder), '--reference', str(ref)]), 2)

    def test_compare_requires_matching_replays(self):
        ref = copytree(self.folder, self.folder / 'original')
        with self.assertRaises(ValueError):
            compare(self.folder, self.folder)
        self.rows[3]['target'] += .25
        self.write_records()
        with self.assertRaisesRegex(ValueError, '第 3 幀手勢不同'):
            compare(self.folder, ref)

    def test_two_absent_or_empty_environments_are_not_a_match(self):
        ref = copytree(self.folder, self.folder / 'reference')
        meta = json.loads((self.folder / 'complete.json').read_text())
        del meta['environment']
        for fields in [{}, *({'environment': v} for v in [None, '', '   ', False])]:
            meta.update(fields)
            for folder in (self.folder, ref):
                (folder / 'complete.json').write_text(json.dumps(meta))
            with self.assertRaisesRegex(ValueError, '環境'):
                compare(self.folder, ref)
            report = dict(frames=24, failed=[], conditions=meta)
            with self.assertRaisesRegex(ValueError, '環境'):
                judge(report, report)

    def test_single_frame_movement_errors(self):
        for y, kind in [(12, '畫面停住'), (10, '違反手勢方向'), (39, '位移突跳')]:
            with self.subTest(kind):
                self.save(6, self.page(y))
                self.assertIn(kind, self.codes())
                self.assertEqual(self.status(), 1)

    def test_same_target_must_survive_rounding_and_negative_offsets(self):
        self.assertEqual(snap(-.5), -1)
        self.assertEqual(snap(math.nextafter(.5, 0)), 1)
        self.assertEqual(snap(math.nextafter(-.5, 0)), -1)
        self.rows[2].update(position=.5-1e-8, blocks=[[0, 0, 0, 96]])
        self.save(2, self.page(0))
        self.write_records()
        self.assertIn('同目標整頁位移', self.codes())

    def test_stationary_across_subpixel_threshold(self):
        self.rows[3].update(target=.5, position=.5)
        self.rows[18].update(target=.5, position=.5)
        self.rows[2].update(position=.5-1e-8, blocks=[[0, 0, 0, 96]])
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

    def move_to(self, i, y):
        """把第 i 幀改成停在 y 的正確畫面。"""
        offset = snap(y)
        self.rows[i].update(target=y, position=y, blocks=[
            [n, 0, n*96-offset, (n+1)*96-offset] for n in range(4)
            if n*96 < offset+96 and (n+1)*96 > offset])
        self.save(i, self.page(offset))
        self.write_records()

    def ideal(self):
        # 第 9 幀同時做全新開書對照，至少要有三個共同段落。
        blocks = self.rows[9]['blocks']
        if len(blocks) < 3:
            blocks[:] = [[0, n, n*32, (n+1)*32] for n in range(3)]
            self.write_records()
        ideal = copytree(self.folder, self.folder / 'ideal')
        meta = json.loads((ideal / 'complete.json').read_text())
        meta['ideal'] = True
        meta['fresh'] = [9]
        (ideal / 'fresh-9.json').write_text(json.dumps(blocks))
        (ideal / 'complete.json').write_text(json.dumps(meta))
        return ideal

    def test_jump_beyond_one_screen_is_left_to_ideal(self):
        self.move_to(9, 216)
        self.move_to(12, 216)
        self.assertEqual(self.codes(), {})

    def test_only_an_unchanged_ideal_tick_can_reuse_a_frame(self):
        for row in self.rows:
            row.update(tick=row['frame'], painted=row['position'],
                       extent=[0, 216], location=[0, 0, row['position']])
        self.write_records()
        ideal = self.ideal()
        path = ideal / 'frames.jsonl'
        original = inspect(ideal)
        self.rows[11].update(tick=10, image=10)
        def write():
            path.write_text(''.join(json.dumps(row) + '\n' for row in self.rows))
        write()
        with self.assertRaisesRegex(ValueError, '引用'):
            compare(self.folder, ideal)  # 同時有圖和引用，不可忽略其中之一。
        (ideal / '11.png').unlink()
        self.assertFalse(against_ideal(self.folder, ideal)['failed'])
        self.assertFalse(compare(self.folder, ideal)['errors'])
        self.assertFalse(compare(ideal, self.folder)['errors'])
        self.assertEqual(inspect(ideal), original)
        for key, value in [('tick', 11), ('image', 9), ('image', 10.0), ('position', 215),
                           ('painted', 215), ('blocks', []), ('location', []), ('extent', [])]:
            with self.subTest(key=key, value=value):
                previous = self.rows[11][key]
                self.rows[11][key] = value
                write()
                with self.assertRaisesRegex(ValueError, '引用'):
                    compare(self.folder, ideal)
                self.rows[11][key] = previous
        write()
        self.write_records()
        (self.folder / '11.png').unlink()
        with self.assertRaisesRegex(ValueError, '引用'):
            compare(self.folder, ideal)

    def test_ideal_matches_correct_replay(self):
        ideal = self.ideal()
        result = against_ideal(self.folder, ideal)
        self.assertEqual(result['failed'], [])
        with self.assertRaisesRegex(ValueError, '放反'):
            against_ideal(ideal, self.folder)

    def test_ideal_keeps_subpixel_block_differences_without_failing(self):
        self.rows[6]['blocks'] = [[0, 60, -96, .101], [1, 0, .101, 95.576],
                                  [1, 1, 95.576, 192]]
        self.write_records()
        ideal = self.ideal()
        self.rows[6]['blocks'] = self.rows[6]['blocks'][1:2]
        self.write_records()
        result = against_ideal(self.folder, ideal)
        self.assertEqual(result['failed'], [])
        self.assertEqual(result['raw_missing'], [dict(frame=6, missing=[[0, 60], [1, 1]])])

    def test_ideal_distinguishes_blank_margin_from_one_row_of_ink(self):
        self.move_to(8, 111)
        page = self.page(111)
        page.paste('white', (0, 81, 48, 96))
        self.save(8, page)
        ideal = self.ideal()
        # 第 8 步只露出段落留白，另把畫面中間的一行移動一像素。
        self.rows[8]['blocks'].pop()
        page.paste(self.page(112).crop((0, 20, 48, 31)), (0, 20))
        self.save(8, page)
        # 第 3 步剛好有一列筆畫，段落仍在清單上，卻整列漏畫。
        page = self.page(1)
        page.paste('white', (0, 95, 48, 96))
        self.save(3, page)
        self.write_records()
        result = against_ideal(self.folder, ideal)
        self.assertEqual(result['failed'], [3, 8])
        self.assertEqual(result['steps'][0]['issues'],
                         [dict(kind='缺段', missing=[], blank=[[1, 0]])])
        self.assertEqual(result['steps'][1]['issues'],
                         [dict(kind='像素不同', rect=[1, 20, 25, 31])])

    def test_ideal_flags_stuck_missing_and_one_pixel(self):
        ideal = self.ideal()
        # 第 6 步手勢要到 36，畫面卻停在上一步的 12。
        self.save(6, self.page(12))
        # 第 8 步理想畫面看得到第 2 段，實際沒畫出。
        page = self.page(110)
        page.paste('white', (0, 192-110, 48, 96))
        self.save(8, page)
        self.rows[8]['blocks'] = [b for b in self.rows[8]['blocks'] if b[0] != 2]
        self.write_records()
        # 第 10 步只差 1 像素。
        page = self.page(216)
        page.putpixel((30, 40), (9, 9, 9))
        self.save(10, page)
        result = against_ideal(self.folder, ideal)
        kinds = {s['frame']: [i['kind'] for i in s['issues']] for s in result['steps']}
        self.assertEqual(kinds, {6: ['畫面位移不符'], 8: ['缺段'], 10: ['像素不同']})
        self.assertEqual(result['steps'][2]['issues'][0]['rect'], [30, 40, 31, 41])
        with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            self.assertEqual(main([str(self.folder), '--ideal', str(ideal)]), 1)

    def move_at(self, i, y):
        """第 i 幀手勢目標不變，畫面卻停在 y。"""
        target = self.rows[i]['target']
        self.move_to(i, y)
        self.rows[i]['target'] = target
        self.write_records()

    def test_ideal_judges_each_step_once(self):
        # 第 6 步停住、第 7 步一次跳回：只有這兩步不合格。
        self.move_at(6, 12)
        result = against_ideal(self.folder, self.ideal())
        self.assertEqual(result['failed'], [6, 7])
        self.assertEqual(result['steps'][0]['issues'],
                         [dict(kind='畫面位移不符', requested=24, moved=0)])

    def test_lag_is_not_counted_again_on_later_steps(self):
        # 第 6 步少走 2，之後照手勢移動，到第 10 步才補回。
        for i in range(6, 10):
            self.move_at(i, self.rows[i]['target'] - 2)
        self.assertEqual(against_ideal(self.folder, self.ideal())['failed'], [6, 10])

    def test_reaching_book_start_is_not_a_stuck_step(self):
        for row in self.rows:
            row['extent'] = [0, 216]
        # 落後在第 6 步，回程因此提早到頂；到頂後捲不動的步只記下不算錯。
        for i in range(6, 10):
            self.move_at(i, self.rows[i]['target'] - 2)
        self.move_at(10, 214)
        for i in range(11, 24):
            self.move_at(i, max(0, self.rows[i]['target'] - 2))
        result = against_ideal(self.folder, self.ideal())
        self.assertEqual(result['failed'], [6])
        self.assertEqual(result['at_book_start'], [18, 19, 20, 21])

    def test_waiting_for_previous_chapter_is_a_stuck_step(self):
        # 停在已載入內容的上緣，但畫面上不是全書第一段：上一章還沒接上，算停住。
        for row in self.rows:
            row['extent'] = [96, 216]
        for i in range(14, 24):
            self.move_at(i, 96)
        result = against_ideal(self.folder, self.ideal())
        self.assertEqual(result['failed'], list(range(14, 22)))
        self.assertEqual(result['at_book_start'], [])

    def test_ideal_must_be_unique_per_position(self):
        ideal = self.ideal()
        self.page(215).save(ideal / '11.png')
        with self.assertRaisesRegex(ValueError, '同位置卻不同'):
            against_ideal(self.folder, ideal)

    def test_fresh_open_must_share_layout(self):
        self.move_to(9, 216)
        self.move_to(12, 216)
        self.rows[9]['blocks'] = [[0, n, n*40-7, n*40+33] for n in range(4)]
        self.write_records()
        ideal = self.ideal()
        fresh = [[0, n, n*40-2.5, n*40+37.5] for n in range(1, 5)]
        (ideal / 'fresh-9.json').write_text(json.dumps(fresh))
        self.assertEqual(against_ideal(self.folder, ideal)['fresh'],
                         [dict(frame=9, blocks=3, shift=4.5)])
        with redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            self.assertEqual(main([str(self.folder), '--ideal', str(ideal)]), 0)
        fresh[2][3] += 1
        (ideal / 'fresh-9.json').write_text(json.dumps(fresh))
        with self.assertRaisesRegex(ValueError, '排版不同'):
            against_ideal(self.folder, ideal)

    def test_judge_requires_same_path_and_conditions(self):
        ideal = self.ideal()
        before = against_ideal(self.folder, ideal)
        self.assertTrue(judge(before, against_ideal(self.folder, ideal))['passed'])
        self.rows[3]['target'] = 1.5
        self.write_records()
        (ideal / 'frames.jsonl').write_text((self.folder / 'frames.jsonl').read_text())
        with self.assertRaisesRegex(ValueError, '手勢路徑或重播條件不同'):
            judge(before, against_ideal(self.folder, ideal))

    def test_judge_never_accepts_new_failures(self):
        def report(frames, failed):
            return dict(frames=frames, failed=failed, conditions=dict(environment='fixture'))

        before = report(24, [3, 4])
        self.assertTrue(judge(before, report(frames=24, failed=[]))['passed'])
        self.assertTrue(judge(before, report(frames=24, failed=[4]))['passed'])
        self.assertFalse(judge(before, report(frames=24, failed=[3, 4]))['passed'])
        self.assertEqual(judge(before, report(frames=24, failed=[5]))['regressed'], [5])
        self.assertFalse(judge(before, report(frames=24, failed=[5]))['passed'])
        with self.assertRaises(ValueError):
            judge(before, report(frames=23, failed=[]))


    def test_ideal_requires_settling_and_all_requested_fresh_samples(self):
        ideal = self.ideal()
        path = ideal / 'complete.json'
        meta = json.loads(path.read_text())
        path.write_text(json.dumps(dict(meta, settled=False)))
        with self.assertRaisesRegex(ValueError, '停穩'):
            against_ideal(self.folder, ideal)
        path.write_text(json.dumps(dict(meta, fresh=[3])))
        with self.assertRaisesRegex(ValueError, '抽樣'):
            against_ideal(self.folder, ideal)

    def test_both_replays_missing_text_or_blocks_cannot_pass(self):
        self.save(6, Image.new('RGB', (48, 96), 'white'))
        ideal = self.ideal()
        with self.assertRaisesRegex(ValueError, '空白'):
            against_ideal(self.folder, ideal)
        self.save(6, self.page(36))
        self.rows[6]['blocks'] = []
        self.write_records()
        (ideal / 'frames.jsonl').write_bytes((self.folder / 'frames.jsonl').read_bytes())
        with self.assertRaisesRegex(ValueError, '段落'):
            against_ideal(self.folder, ideal)

if __name__ == '__main__':
    unittest.main()
