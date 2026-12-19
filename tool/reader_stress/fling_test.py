"""捲動位置、繪製位置與段落範圍各自出錯，避免只從捲動位置推斷畫面正常。"""
from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fling import book_edge, compare_before, inspect, main


class FlingTest(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.actual = Path(temp.name) / 'actual'
        self.ideal = Path(temp.name) / 'ideal'
        self.actual.mkdir()
        self.ideal.mkdir()
        self.phases = ['down', 'jitter', 'hold', 'medium', 'slow', 'micro', 'drag', 'release']
        self.targets = [0, 4, 4, 8, 8.4, 0, 12, 12, 24, 34, 42, 48, 52, 54, 54.4]
        self.positions = self.targets.copy()
        # 實際輪第幾幀畫在哪裡（捲動位置不變），或該幀的段落另外怎麼改。
        self.painted = {}
        self.edits = {}
        self.write()

    @staticmethod
    def page(y, chapter=2):
        return [[chapter, b, 32*b-y, 32*(b+1)-y] for b in range(6)
                if 32*b < y+64 and 32*(b+1) > y]

    def write(self, stop=None, chapter=2, limit=100, ideal_limit=None):
        last = len(self.targets) - 1
        for folder in (self.actual, self.ideal):
            ideal = folder == self.ideal
            meta = dict(frames=last + 1, width=32, height=64, scale=1, speed=8000, chapters=4,
                        dark=False, ideal=ideal, settled=True, releaseMax=32, environment='fixture',
                        conditions=dict(cost=2, long=True))
            (folder / 'complete.json').write_text(json.dumps(meta), encoding='utf-8')
            lines = []
            for i, position in enumerate(self.positions):
                y = round(position) if ideal else self.painted.get(i, round(position))
                blocks = self.page(y, chapter)
                if not ideal and i in self.edits:
                    blocks = self.edits[i](blocks)
                row = dict(frame=i, target=self.targets[i], position=position, painted=y,
                           phase=self.phases[i] if i < len(self.phases) else 'fling',
                           extent=[-100, ideal_limit if ideal and ideal_limit else limit],
                           blocks=blocks, scrolling=i < (last if stop is None else stop))
                if i < self.phases.index('release'):
                    row['finger'] = 60 - self.targets[i]
                lines.append(json.dumps(row))
            (folder / 'frames.jsonl').write_text('\n'.join(lines), encoding='utf-8', newline='\n')

    def both(self, i, edit):
        """兩輪同一幀一起改段落：理想輪也錯時，仍要從按住不動抓到。"""
        for folder in (self.actual, self.ideal):
            path = folder / 'frames.jsonl'
            rows = list(map(json.loads, path.read_text().splitlines()))
            rows[i]['blocks'] = edit(rows[i]['blocks'])
            path.write_text('\n'.join(map(json.dumps, rows)), encoding='utf-8', newline='\n')

    def check(self, status):
        output = StringIO()
        with redirect_stderr(StringIO()), redirect_stdout(output):
            self.assertEqual(main([str(self.actual), '--ideal', str(self.ideal)]), status)
        if status != 2:
            return json.loads(output.getvalue())['samples']

    def test_hold_at_book_end_catches_shared_flash(self):
        self.write(chapter=3, limit=4)
        self.check(0)
        self.both(2, shift_inner)
        row = self.check(1)[2]
        self.assertTrue(row['edge'])
        self.assertIn('按住時段落變動', row['issues'])

    def test_hold_after_reaching_edge_checks_the_new_position(self):
        self.phases.insert(3, 'hold')
        self.targets.insert(3, 4)
        self.positions[2:3] = [3, 3]
        self.write(chapter=3, limit=3)
        self.check(0)
        self.both(3, shift_inner)
        rows = self.check(1)
        self.assertFalse(rows[2]['issues'])
        self.assertIn('按住時段落變動', rows[3]['issues'])

    def test_subpixel_tail_and_one_pixel_tolerance(self):
        self.check(0)
        self.positions[9] -= 1
        self.write()
        self.check(0)

    def test_same_position_ideal_does_not_mask_stall_and_catchup(self):
        self.positions[9] = self.positions[8]
        self.write()
        rows = self.check(1)
        self.assertEqual(rows[9]['issues'], ['停住或少走'])
        self.assertEqual(rows[10]['issues'], ['突跳', '位移忽大忽小'])

    def test_painting_can_stall_or_jump_even_when_coordinates_are_right(self):
        self.painted = {9: 24, 11: 52}
        self.write()
        rows = self.check(1)
        self.assertIn('停住或少走', rows[9]['issues'])
        self.assertIn('突跳', rows[11]['issues'])

    def test_drag_and_handoff_have_separate_checks(self):
        for y, kind in [(0, '未跟上'), (10, '未跟上'), (15, '多跑')]:
            with self.subTest(y=y):
                self.painted = {6: y}
                self.write()
                self.assertIn(kind, self.check(1)[6]['issues'])
        self.painted = {}
        self.positions[7] += 3
        self.write()
        rows = self.check(1)
        self.assertEqual(rows[6]['issues'], [])
        self.assertEqual(rows[7]['issues'], ['突跳'])

    def test_hold_drift_restart_and_slow_pixel_boundary(self):
        self.positions[2] += 0.25
        self.positions[3] = self.positions[2]
        self.positions[4] = 9
        self.write()
        rows = self.check(1)
        self.assertIn('按住時漂移', rows[2]['issues'])
        self.assertIn('未跟上', rows[3]['issues'])
        self.assertIn('慢拖錯格', rows[4]['issues'])

    def test_hold_must_be_still_even_if_both_replays_flicker(self):
        self.both(2, shift_inner)
        self.assertIn('按住時段落變動', self.check(1)[2]['issues'])

    def test_reversing_while_pressed_cannot_lag_or_overshoot(self):
        self.painted = {1: 0, 5: 8}
        self.write()
        rows = self.check(1)
        self.assertIn('未跟上', rows[1]['issues'])
        self.assertIn('未跟上', rows[5]['issues'])
        self.painted = {}
        self.positions[4] = 11
        self.write()
        self.assertIn('多跑', self.check(1)[5]['issues'])

    def test_one_block_shifted_alone(self):
        self.edits = {6: shift_inner}
        self.write()
        self.assertEqual(self.check(1)[6]['issues'], ['段落位置不符'])

    def test_jitter_with_individual_steps_within_one_pixel(self):
        self.targets[8:11] = [22, 32, 41.9]
        self.positions = self.targets.copy()
        self.positions[9] -= 1
        self.write()
        rows = self.check(1)
        self.assertEqual(rows[10]['issues'], ['位移忽大忽小'])

    def test_entering_block_missing_from_the_list(self):
        self.edits = {6: lambda blocks: blocks[:-1]}
        self.write()
        rows = self.check(1)
        self.assertEqual(rows[6]['issues'], ['缺段'])
        self.assertEqual(rows[6]['missing'], [[2, 2]])

    def test_partial_block_without_full_row_does_not_mask_a_one_pixel_shift(self):
        def short(blocks):
            blocks[-1][3] = 63.576
            return blocks

        def extra(blocks):
            return short(blocks) + [[2, 3, 63.576, 96]]

        self.edits = {6: short}
        self.write()
        path = self.ideal / 'frames.jsonl'
        rows = list(map(json.loads, path.read_text().splitlines()))
        rows[6]['blocks'] = extra(rows[6]['blocks'])
        path.write_text('\n'.join(map(json.dumps, rows)), encoding='utf-8', newline='\n')
        self.assertEqual(self.check(0)[6]['raw_missing'], [[2, 3]])
        self.edits = {6: lambda blocks: shift_inner(short(blocks))}
        self.write()
        path.write_text('\n'.join(map(json.dumps, rows)), encoding='utf-8', newline='\n')
        self.assertEqual(self.check(1)[6]['issues'], ['段落位置不符'])

    def test_early_stop_even_before_a_subpixel_tail(self):
        self.write(stop=13)
        rows = self.check(1)
        self.assertTrue(rows[13]['early'])
        self.assertEqual(rows[13]['issues'], ['停住或少走'])

    def test_temporary_layout_limit_is_not_book_end(self):
        self.positions[10:] = [42] * 5
        self.write(stop=10, limit=42)
        self.assertTrue(self.check(1)[10]['early'])
        self.write(stop=10, limit=42, chapter=3, ideal_limit=90)
        self.assertTrue(self.check(1)[10]['early'])
        self.write(stop=10, limit=42, chapter=3)
        self.assertTrue(self.check(0)[10]['edge'])

    def test_book_start_requires_first_block_and_same_settled_limit(self):
        start = dict(target=-10, position=0, extent=[0, 100], blocks=[[0, 0, 0, 32]])
        self.assertTrue(book_edge(start, start, 4))
        self.assertFalse(book_edge(start, dict(start, extent=[-10, 100]), 4))
        self.assertFalse(book_edge(start, dict(start, blocks=[[0, 2, 0, 32]]), 4))

    def test_regression_on_last_drag_is_still_comparable_after_release(self):
        before = inspect(self.actual, self.ideal)
        self.positions[6:] = [y - 5 for y in self.positions[6:]]
        self.targets[7:] = self.positions[7:]
        self.write()
        after = inspect(self.actual, self.ideal)
        self.assertEqual(compare_before(before, after)['regressed'], [6])

    def test_different_environment_cannot_pass(self):
        path = self.ideal / 'complete.json'
        for environment in ['other', '', None]:
            with self.subTest(environment=environment):
                meta = json.loads(path.read_text())
                path.write_text(json.dumps(dict(meta, environment=environment)))
                self.check(2)

    def test_different_positions_cannot_pass(self):
        rows = self.ideal / 'frames.jsonl'
        rows.write_text(rows.read_text().replace('"position": 34', '"position": 33'),
                        encoding='utf-8', newline='\n')
        self.check(2)

    def test_fewer_failures_cannot_hide_a_worse_frame(self):
        self.positions[9] -= 3
        self.positions[12] -= 4
        self.write()
        before = inspect(self.actual, self.ideal)
        self.positions[9] -= 2
        self.positions[12] += 4
        self.write()
        verdict = compare_before(before, inspect(self.actual, self.ideal))
        self.assertLess(verdict['after'], verdict['before'])
        self.assertIn(9, verdict['worse'])
        self.assertFalse(verdict['passed'])
        self.positions = self.targets.copy()
        self.positions[8] -= 5
        self.write()
        self.assertIn(8, compare_before(before, inspect(self.actual, self.ideal))['regressed'])


    def test_real_book_edge_cannot_hide_blank_page(self):
        self.positions[10:] = [42] * 5
        self.edits = {10: lambda blocks: []}
        self.write(stop=10, limit=42, chapter=3)
        self.assertIn('缺段', self.check(1)[10]['issues'])

    def test_blank_reference_and_actual_cannot_pass(self):
        self.both(6, lambda blocks: [])
        self.check(2)


def shift_inner(blocks):
    """只把畫面上第一、二段的交界往下移一個像素，其餘不動。"""
    blocks[0][3] += 1
    blocks[1][2] += 1
    return blocks


if __name__ == '__main__':
    unittest.main()
