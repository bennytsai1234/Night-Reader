import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from bombard import change, change_events, common_shift, displacement, failures, motion, reopen, reopen_issues


class BombardTest(unittest.TestCase):
    def reopen_samples(self, indent, body, shift=0, changed=None, blank=False):
        # 兩組重開前後都沒移動。只看位移會把停在章名或錯行也算成通過。
        records = {}
        for case, (char, top) in [('indent', indent), ('body', body)]:
            location = dict(chapterIndex=3, charOffset=char)
            sample = dict(location=location, blocks=[] if blank else [[3, 0, 0, top], [3, 1, top, 900]],
                          alignment=0, tops=[10, 2], anchorY=315, firstLine=[0, 27],
                          paragraph=[7, 407], targetLine=[0, 27] if case == 'indent' else [81, 108])
            for action in ['before', 'exit', 'scalar', 'full', 'again']:
                records[f'{case}-{action}'] = sample
            records[f'{case}-saved'] = location
            if shift:
                records[f'{case}-full'] = dict(sample, blocks=[
                    [c, b, top + shift, bottom + shift] for c, b, top, bottom in sample['blocks']])
        if changed:
            # 只有一個實體像素：換算回邏輯像素不到半個，只看邏輯位置會放過。
            records[changed] = dict(records[changed], blocks=[
                [c, b, top + 1, bottom + 1] for c, b, top, bottom in records[changed]['blocks']])
        with TemporaryDirectory() as temp:
            data = dict(cost=2, scale=2.625, width=4, height=800, samples=records)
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

    def test_reopen_requires_complete_blocks(self):
        with self.assertRaisesRegex(ValueError, '完整段落'):
            self.reopen_samples((7, 300), (53, 90), blank=True)

    def test_reopen_detects_one_physical_pixel_shift(self):
        result = self.reopen_samples((7, 300), (53, 90), changed='body-full')
        self.assertEqual(result['indent']['issues'], [])
        self.assertEqual(result['body']['issues'], ['full 重開實體位置不同'])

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

    def change_rows(self, name, before_blocks, end_blocks, still_blocks, reference_blocks=None):
        kraft = name == 'style'
        base = dict(scale=2.625, scrolling=False, cover='none', generation=0, location=[3, 0, 0],
                    font=18, width=400, height=600, position=100, color=0xff000000)
        if kraft:
            base.update(target=100, done=True)
        rows = [dict(base, tick=0, phase='before', scrolling=True, blocks=before_blocks),
                dict(base, tick=1, phase='first', blocks=before_blocks,
                     color=0xff3e3422 if kraft else base['color'], cover='none' if kraft else 'covered'),
                dict(base, tick=2, phase='during', blocks=end_blocks,
                     color=0xff3e3422 if kraft else base['color']),
                dict(base, tick=2, phase='end', blocks=end_blocks,
                     color=0xff3e3422 if kraft else base['color']),
                dict(base, tick=2, phase='still', blocks=still_blocks,
                     color=0xff3e3422 if kraft else base['color'])]
        if name == 'jump':
            for row in rows[1:]:
                row['location'] = [11, 0, 0]
        if kraft:
            rows.append(dict(rows[-1], phase='reference', blocks=reference_blocks))
        return rows

    def run_change(self, name, rows):
        with TemporaryDirectory() as temp:
            folder = Path(temp)
            (folder / name).mkdir()
            (folder / name / 'change.json').write_text(json.dumps(rows))
            return change(folder, name)

    def test_change_end_and_still_must_match(self):
        page = [[11, 0, 0, 300], [11, 1, 300, 900]]
        self.assertEqual(self.run_change('jump', self.change_rows('jump', page, page, page))['issues'], [])
        moved = [[11, 0, 1, 301], [11, 1, 301, 900]]
        result = self.run_change('jump', self.change_rows('jump', page, page, moved))
        self.assertEqual(result['issues'], [['end', '停穩後段落變動']])
        self.assertEqual(failures(dict(reopen={}, motion={}, changes={'jump': result})), ['jump'])

    def test_style_first_frame_matches_the_settled_reference(self):
        page = [[3, 0, 0, 300], [3, 1, 300, 900]]
        rows = self.change_rows('style', page, page, page, page)
        self.assertEqual(self.run_change('style', rows)['issues'], [])
        shifted = [[3, 0, 1, 301], [3, 1, 301, 900]]
        rows = self.change_rows('style', page, page, page, shifted)
        self.assertEqual(self.run_change('style', rows)['issues'], [['first', '切色首拍段落位置不同']])

    def test_motion_requires_matching_replays(self):
        def write(folder, ideal, **changes):
            folder.mkdir(exist_ok=True)
            rows = [dict(frame=i, tick=i, phase='pause' if i == 2 else 'auto', target=0, position=0,
                         painted=0, extent=[0, 500], blocks=[[3, 0, 0, 100]], scrolling=False)
                    for i in range(5)]
            meta = dict(environment='fixture', frames=5, dark=False, scale=1, ideal=ideal, cost=2,
                        width=10, height=100, chapters=12, settled=True)
            meta.update(changes.get('meta', {}))
            for i, row in changes.get('rows', {}).items():
                rows[i].update(row)
            (folder / 'frames.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in rows))
            (folder / 'complete.json').write_text(json.dumps(meta))

        with TemporaryDirectory() as temp:
            folder = Path(temp)
            write(folder / 'auto', False)
            write(folder / 'auto-ideal', True)
            self.assertEqual(motion(folder, 'auto')['events'], [])
            write(folder / 'auto-ideal', True, rows={3: dict(blocks=[[3, 0, -1, 101]])})
            self.assertEqual(motion(folder, 'auto')['events'][0]['issues'], ['段落位置不符'])
            for changes, message in [(dict(meta=dict(environment='other')), '環境'),
                                     (dict(meta=dict(environment='')), '環境'),
                                     (dict(meta=dict(height=90)), 'height'),
                                     (dict(rows={3: dict(target=5)}), '手勢不同')]:
                with self.subTest(message=message):
                    write(folder / 'auto-ideal', True, **changes)
                    with self.assertRaisesRegex(ValueError, message):
                        motion(folder, 'auto')

    def test_invalid_scale_cannot_conceal_motion(self):
        for scale in [0, -1, float('nan'), float('inf')]:
            with self.subTest(scale=scale), self.assertRaisesRegex(ValueError, '倍率'):
                change_events('style', [dict(scale=scale), dict(scale=scale)], scale)
        with self.assertRaisesRegex(ValueError, '倍率'):
            change_events('style', [dict(scale=2.625), dict(scale=3)], 2.625)
