"""`jumps.py` 的測試：python tool/animation_survey/jumps_test.py

合成的動畫：照減速曲線走的一段沒有跳變；在最後一步、中間一步、閃一格、
開頭、瞬間切換各埋一個，都要抓到。量測（`metrics`）另用幾張小圖測。
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import jumps  # noqa: E402


def series(steps, area=0.05):
    """一串每步的平均色差做成量測；前後各補 5 格靜止。"""
    step = [0.0] * 5 + list(steps) + [0.0] * 5
    n = len(step)
    skip = [0.0] * n
    # 一般的動畫一路往同一個方向走：前一格到後一格的差是兩步加起來。
    for i in range(1, n - 1):
        skip[i] = step[i] + step[i + 1]
    return {'step': step, 'area': [area if s > 0 else 0.0 for s in step],
            'skip': skip, 'nudge': [False] * n}


def ease_out(n=30, top=8.0):
    return [top * (1 - i / n) ** 2 + 0.06 for i in range(n)]


def kinds(found):
    return [(j['kind'], j['what']) for j in found]


class FindJumpsTest(unittest.TestCase):
    def test_smooth_ease_out_has_no_jump(self):
        self.assertEqual(jumps.find_jumps(series(ease_out())), [])

    def test_ease_in_out_has_no_jump(self):
        up = [0.2 * (i + 1) for i in range(15)]
        self.assertEqual(jumps.find_jumps(series(up + up[::-1])), [])

    def test_last_step_jump(self):
        found = jumps.find_jumps(series(ease_out() + [2.0]))
        self.assertEqual(kinds(found), [('收尾跳變', '最後一步突然切過去')])
        self.assertEqual(found[0]['frame'], 5 + 30)

    def test_mid_spike(self):
        s = ease_out()
        s[15] = s[15] * 5
        self.assertEqual(kinds(jumps.find_jumps(series(s))), [('過程跳變', '中途跳一格')])

    def test_quick_cross_fade_inside_slow_morph_is_not_a_jump(self):
        # 玻璃選單慢慢變形，裡面的字在三格內快速交叉淡換。
        s = [0.3] * 5 + [1.0, 1.1, 1.0] + [0.3] * 15
        self.assertEqual(jumps.find_jumps(series(s)), [])

    def test_flash_from_rest(self):
        m = series([8.0, 8.0])
        m['skip'][5] = 0.0
        self.assertEqual(kinds(jumps.find_jumps(m)), [('過程跳變', '閃一格')])
        self.assertFalse(jumps.find_jumps(series([8.0, 8.0])))

    def test_one_frame_flash(self):
        m = series(ease_out())
        i = 5 + 12
        # 第 i 格和前後都不同，前一格和後一格卻一樣：這一格突然多一大塊、下一格收回。
        m['step'][i] = m['step'][i + 1] = 2.0
        m['skip'][i] = 0.0
        self.assertEqual(kinds(jumps.find_jumps(m)), [('過程跳變', '閃一格')])

    def test_scrolling_repeating_rows_is_not_a_flash(self):
        # 一排排長得一樣的清單捲動：隔一格幾乎一樣，但畫面一直在動。
        m = series([9.8] * 12)
        for i in range(5, 5 + 11):
            m['skip'][i] = 0.5
        self.assertEqual(jumps.find_jumps(m), [])

    def test_jump_at_start(self):
        s = [6.0] + [0.5] * 20
        self.assertEqual(kinds(jumps.find_jumps(series(s))), [('過程跳變', '開頭跳上去')])

    def test_instant_switch(self):
        self.assertEqual(kinds(jumps.find_jumps(series([1.0]))), [('過程跳變', '瞬間切換')])

    def test_small_changes_ignored(self):
        self.assertEqual(jumps.find_jumps(series([1.0], area=0.001)), [])
        # 只有一格在變、範圍小（數字更新、游標）不算瞬間切換。
        self.assertEqual(jumps.find_jumps(series([1.0], area=0.005)), [])
        self.assertEqual(jumps.find_jumps(series([0.01])), [])

    def test_sparse_tail_is_one_motion(self):
        # 快停下時好幾格才挪一個像素：中間夾著沒變的格，還是同一段，不算瞬間切換。
        tail = []
        for _ in range(6):
            tail += [0.6] + [0.0] * 4
        self.assertEqual(jumps.find_jumps(series(ease_out(top=1.5) + tail)), [])

    def test_nudge_is_not_compared(self):
        m = series([1.0])
        m['nudge'] = [s > 0 for s in m['step']]
        self.assertEqual(jumps.find_jumps(m), [])

    def test_motion_running_to_the_end_is_not_a_tail(self):
        m = series(ease_out() + [2.0])
        last = len(m['step']) - 1 - 5
        for key in ('step', 'area', 'skip', 'nudge'):
            m[key] = m[key][:last + 1]
        self.assertEqual(jumps.find_jumps(m), [])

class MetricsTest(unittest.TestCase):
    def setUp(self):
        try:
            import numpy  # noqa: F401
        except ImportError:
            self.skipTest('需要 numpy')

    def test_steps_and_flash(self):
        import numpy as np
        f = np.zeros((4, 8, 8, 4), np.uint8)
        f[1, :4] = 100
        f[3] = f[1]  # 第 3 格回到第 1 格：第 2 格閃一下
        m = jumps.metrics(f)
        self.assertEqual(m['step'][0], 0.0)
        self.assertAlmostEqual(m['area'][1], 0.5)
        self.assertGreater(m['step'][2], 0)
        self.assertEqual(m['skip'][2], 0.0)

    def test_repeated_frames_preserve_flash_and_hold_duration(self):
        import numpy as np
        a = np.zeros((8, 8, 4), np.uint8)
        b = a.copy()
        b[:, :, :3] = 100
        held = jumps.metrics([a, a, b, b, a, a])
        self.assertEqual(held['step'], [0, 0, 100, 0, 100, 0])
        self.assertEqual(held['skip'], [0, 100, 100, 100, 100, 0])
        flash = jumps.metrics([a, a, b, a, a])
        self.assertEqual(flash['skip'], [0, 100, 0, 100, 0])
        self.assertIn(('過程跳變', '閃一格'), kinds(jumps.find_jumps(flash)))
        self.assertNotIn(('過程跳變', '閃一格'), kinds(jumps.find_jumps(held)))
        b.fill(0)
        b[0, 0, 0] = 1
        self.assertEqual(jumps.metrics([a, a, b])['skip'][1], 1 / 192)

    def test_appearing_block_is_not_a_nudge(self):
        import numpy as np
        f = np.zeros((2, 32, 32, 4), np.uint8)
        f[1, 8:24, 8:24, :3] = 200
        self.assertFalse(jumps.metrics(f)['nudge'][1])

    def test_clipped_edge_requires_matching_interior_motion(self):
        import numpy as np
        f = np.zeros((2, 32, 32, 4), np.uint8)
        f[0, :, 0, :3] = 200
        f[:, :, 10:18, :3] = 200
        # 邊線突然消失或閃爍，內部沒跟著移動。
        self.assertFalse(jumps.metrics(f)['nudge'][1])
        self.assertIn(('過程跳變', '閃一格'),
                      kinds(jumps.find_jumps(jumps.metrics(f[[0, 1, 0]]))))
        f[1, :, 9, :3] = 80
        f[1, :, 17, :3] = 120
        for frames in (f, f[:, :, ::-1], f.transpose(0, 2, 1, 3)):
            self.assertTrue(jumps.metrics(frames)['nudge'][1])
        # 只有三欄變色，面積不到瞬間切換門檻，仍要抓到移動又閃回。
        wide = np.pad(f, ((0, 0), (0, 0), (0, 361), (0, 0)))
        for frames in (wide, wide[::-1]):
            found = jumps.find_jumps(jumps.metrics(frames[[0, 1, 0]]))
            self.assertEqual(kinds(found), [('過程跳變', '閃一格')])
            self.assertEqual(found[0]['frame'], 1)
        f[1, :, 0, :3] = 1
        self.assertFalse(jumps.metrics(f)['nudge'][1])

    def test_edge_shading_is_a_nudge(self):
        import numpy as np
        f = np.zeros((2, 32, 32, 4), np.uint8)
        f[:, 8:24, 8:24, :3] = 200
        # 方塊往右挪不到一個像素：左右兩條邊的深淺變了。
        f[1, 8:24, 8, :3] = 120
        f[1, 8:24, 24, :3] = 80
        self.assertTrue(jumps.metrics(f)['nudge'][1])

    def test_pixel_nudge_across_a_smooth_gradient_is_a_nudge(self):
        import numpy as np
        f = np.zeros((2, 64, 64, 4), np.uint8)
        # 整張圖是一條平滑的橫向漸層，只有中間一條實色帶有邊。
        f[:, :, :, 3] = 255
        for x in range(64):
            f[:, :, x, :3] = 100 + x
        f[:, 20:44, 28:36, :3] = 200
        # 整張往右挪 0.4 個像素：漸層整片只差一階（沒有邊），實色帶的邊
        # 深淺跟著變。這種對齊的一步不算跳。
        base = f[0, :, :, :3].astype(np.float32)
        nudged = base.copy()
        nudged[:, 1:] = 0.4 * base[:, :-1] + 0.6 * base[:, 1:]
        f[1, :, :, :3] = np.round(nudged).astype(np.uint8)
        self.assertTrue(jumps.metrics(f)['nudge'][1])


if __name__ == '__main__':
    unittest.main()
