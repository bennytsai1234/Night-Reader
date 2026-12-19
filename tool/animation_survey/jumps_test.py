"""`jumps.py` 的測試：python3 -m pytest -q tool/animation_survey

合成的逐幀數值：照曲線走、淡入淡出、慢慢移出的都沒有跳變；每一條規則各埋
一個會被抓到的反例。
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import jumps  # noqa: E402

SIZE = (400.0, 800.0)


def rec(x0, y0, x1, y1, alpha=1.0, sig='底', type_='fill', color=None,
        opaque=False, covered=False, ink=1.0):
    return [type_, sig, x0, y0, x1, y1, 0.0, 0.0, SIZE[0], SIZE[1], alpha, color, opaque,
            covered, ink]


def data(states, dpr=3.0, touch=(), pressed=()):
    """每一幀的 {id: 數值} 做成取樣檔；第一個是動作前（第 -1 幀）。[touch] 是
    手指按著的幀序號，[pressed] 是這一幀之前手指按下去的幀序號。"""
    frames, prev = [], {}
    for i, cur in enumerate(states):
        cur = {str(k): v for k, v in cur.items()}
        fr = {'f': i - 1}
        if i - 1 in touch:
            fr['touch'] = True
        if i - 1 in pressed:
            fr['input'] = True
        changed = {k: v for k, v in cur.items() if prev.get(k) != v}
        gone = [int(k) for k in prev if k not in cur]
        if changed:
            fr['set'] = changed
        if gone:
            fr['del'] = gone
        frames.append(fr)
        prev = cur
    d = {'dpr': dpr, 'size': list(SIZE), 'phases': ['動畫'] * (len(states) - 1),
         'frames': frames}
    built = []
    cur = {}
    for fr in frames:
        cur = dict(cur)
        for k in fr.get('del', []):
            cur.pop(str(k))
        cur.update(fr.get('set', {}))
        built.append(cur)
    return d, built


def found(states, dpr=3.0, touch=(), pressed=()):
    d, s = data(states, dpr, touch, pressed)
    return [(j['kind'], j['what']) for j in jumps.find_jumps(d, s)]


def still(n, **items):
    return [dict(items) for _ in range(n)]


def moving(xs, w=200, h=300, **kw):
    """一個大元件照 [xs] 逐幀橫移，前後各停 5 幀。"""
    xs = [xs[0]] * 5 + list(xs) + [xs[-1]] * 5
    return [{1: rec(x, 100, x + w, 100 + h, **kw)} for x in xs]


def ease_out(n=30, travel=300.0):
    return [travel * (1 - (1 - i / n) ** 3) for i in range(n + 1)]


BIG = rec(0, 100, 400, 500)


class SmoothTest(unittest.TestCase):
    def test_ease_out_slide_has_no_jump(self):
        self.assertEqual(found(moving(ease_out())), [])

    def test_ease_in_out_has_no_jump(self):
        n = 40
        xs = [300 * (3 * (i / n) ** 2 - 2 * (i / n) ** 3) for i in range(n + 1)]
        self.assertEqual(found(moving(xs)), [])

    def test_snapped_slow_end_has_no_jump(self):
        # 照實體像素取整，快停下時好幾幀才挪一個像素。
        xs = [round(x * 3) / 3 for x in ease_out(60, 120)]
        self.assertEqual(found(moving(xs)), [])

    def test_spring_overshoot_turning_back_is_fine(self):
        xs = [0, 60, 110, 150, 175, 190, 198, 201, 202, 202.3, 202, 201.3, 200.7, 200.3, 200]
        self.assertEqual(found(moving(xs)), [])

    def test_fade_in_is_fine(self):
        states = [{}] + [{1: rec(0, 100, 400, 500, alpha=a / 30)} for a in range(1, 31)] \
            + [{1: BIG}] * 5
        self.assertEqual(found(states), [])

    def test_slide_out_of_screen_is_fine(self):
        xs = [0] * 3 + [x for x in range(0, 420, 30)]
        states = []
        for x in xs:
            r = rec(x, 100, x + 400, 500)
            states.append({1: r} if x < SIZE[0] else {})
        states += [{}] * 5
        self.assertEqual(found(states), [])

    def test_rebuilt_in_place_is_not_a_pop(self):
        states = still(5, **{'1': BIG}) + still(5, **{'2': BIG})
        self.assertEqual(found([{int(k): v for k, v in s.items()} for s in states]), [])

    def test_lifted_copy_removed_over_same_row(self):
        # 長按選單關掉：浮起來的那列拿掉，底下原本被蓋住的同一列露出來，畫面沒變。
        row = rec(16, 143, 377, 187, type_='surface', opaque=True)
        under = rec(16, 143, 377, 187, type_='surface', opaque=True, covered=True)
        states = [{1: under, 2: row}] * 5 + [{1: row}] * 5
        self.assertEqual(found(states), [])
        other = rec(16, 143, 377, 187, type_='surface', opaque=True, color=1)
        states = [{1: under, 2: other}] * 5 + [{1: row}] * 5
        self.assertNotEqual(found(states), [])

    def test_quick_fade_in_starting_as_it_appears(self):
        # 輸入框的提示字三幀淡入：出現那一幀就是第一步，後兩步一大一小是在收尾。
        alphas = [None] * 5 + [0.643, 0.984, 1.0] + [1.0] * 5
        states = [{} if a is None else {1: rec(32, 100, 300, 140, alpha=a, type_='text', ink=0.25)}
                  for a in alphas]
        self.assertEqual(found(states), [])

    def test_appears_mid_fade_then_creeps(self):
        # 一出現就到 0.64，之後每幀只多一點點：出現那一下就是開頭跳上去。
        alphas = [None] * 5 + [0.64 + 0.01 * i for i in range(20)] + [0.83] * 5
        states = [{} if a is None else {1: rec(0, 100, 400, 500, alpha=a)} for a in alphas]
        self.assertIn(('過程跳變', '透明度開頭跳上去'), found(states))

    def test_shadow_slides_in_already_dark(self):
        # 換頁時新頁邊緣的陰影跟著頁面滑進來，一出現就是最深、之後慢慢變淡。
        xs = [393 - 30 * i for i in range(12)]
        alphas = [0.9 - 0.02 * i for i in range(12)]
        states = [{}] * 5 + [{1: rec(x - 16, 0, x, 852, alpha=a, type_='box')} for x, a in zip(xs, alphas)]
        states += [states[-1]] * 5
        self.assertEqual(found(states), [])

    def test_identical_row_covered_while_copy_vanishes(self):
        # 底下那列反而在同一幀被蓋住：浮起來的拿掉之後畫面上沒有那一列。
        row = rec(16, 143, 377, 187, type_='surface', opaque=True)
        under = rec(16, 143, 377, 187, type_='surface', opaque=True, covered=True)
        states = [{1: row, 2: row}] * 5 + [{1: under}] * 5
        self.assertIn(('過程跳變', '一幀消失'), found(states))

    def test_pop_under_opaque_cover_is_hidden(self):
        hidden = rec(0, 100, 400, 500, covered=True)
        states = [{}] * 3 + [{1: hidden}] * 5
        self.assertEqual(found(states), [])

    def test_drag_follows_finger_in_whole_rows(self):
        # 拖目錄快速捲軸：清單照章節一次走一列或兩列，跟著手指，不照曲線。
        xs = [0]
        for i in range(12):
            xs.append(xs[-1] + (56 if i % 2 else 112))
        states = moving(xs)
        self.assertNotEqual(found(states), [])
        self.assertEqual(found(states, touch=range(4, 4 + len(xs) + 1)), [])

    def test_rows_enter_and_leave_under_finger(self):
        # 拖得快一次跳好幾列：下緣一列直接出現、上緣一列直接不見，手指放開後停住。
        row = rec(16, 780, 377, 825, type_='surface', opaque=True)
        gone = rec(16, -20, 377, 25, type_='surface', opaque=True)
        states = [{1: gone}] * 4 + [{}] * 2 + [{2: row}] * 6
        self.assertNotEqual(found(states), [])
        self.assertEqual(found(states, touch=range(0, 6)), [])

    def test_list_steps_back_once_under_finger(self):
        # 手指一直往下拖，清單卻有一幀往回跳兩列又跳回來：手指做不到，照樣要抓。
        xs = [0] * 5 + [77, -10, -99, -188] + [-188] * 5
        states = [{1: rec(16, 100 + x, 377, 400 + x)} for x in xs]
        self.assertIn(('過程跳變', '閃一格'), found(states, touch=range(3, 10)))

    def test_second_tap_starts_a_new_turn(self):
        # 連點翻頁：第一頁快翻完時點第二下，第二頁從頭開始、一下子變快。
        steps = [73, 67, 61, 57, 53, 49, 45, 41, 38, 36, 32, 152, 120, 95, 75, 58, 45, 34, 25,
                 18, 12, 8, 5, 3, 2, 1]
        xs = [0.0]
        for st in steps:
            xs.append(xs[-1] + st / 3)
        states = moving(xs)
        # 152 那一步在第 5+12 個狀態（第 16 幀）；點在前一幀（第 15 幀）送出，
        # 同實測：第 24 幀點、第 25 幀變快。
        self.assertNotEqual(found(states), [])
        self.assertEqual(found(states, pressed={15}), [])

    def test_stall_at_second_tap_still_counts(self):
        xs = [0, 11.7, 11.7, 60.9, 108, 150, 185, 212, 230, 240, 244]
        # 停住那一步在第 5+2 個狀態（第 6 幀），點也在第 6 幀。
        self.assertIn(('過程跳變', '中途停一幀'), found(moving(xs), pressed={6}))

    def test_content_swapped_under_a_snapshot(self):
        # 定格換場：拍下的畫面蓋上一幀，底下的內容換掉又換回來，螢幕上沒變。
        shot = rec(0, 0, SIZE[0], SIZE[1], sig='snapshot', type_='image', opaque=True)
        card = rec(16, 100, 377, 200, type_='box')
        under = rec(16, 100, 377, 200, type_='box', sig='內容', covered=True)
        states = [{1: card}] * 4 + [{2: under, 3: shot}] + [{4: card}] * 4
        self.assertEqual(found(states), [])

    def test_press_nudge_under_one_pixel(self):
        # 按下去縮一點：第一步不到一個邏輯像素，之後幾乎不動。
        xs = [0, 0.75, 0.74, 0.73, 0.72, 0.72]
        self.assertEqual(found(moving(xs)), [])

    def test_invisible_element_moves(self):
        xs = [0] * 5 + [300] * 5
        states = [{1: rec(x, 100, x + 200, 400, alpha=0.02)} for x in xs]
        self.assertEqual(found(states), [])

    def test_strong_ease_out_start(self):
        # 返回（推進）一路減速，每步約是下一步的 1.5 倍。
        xs = [0, 0]
        for st in (70, 44, 30, 21, 16, 14, 11, 9, 8, 7, 6, 5, 4, 3, 2, 1):
            xs.append(xs[-1] + st / 3)
        self.assertEqual(found(moving(xs)), [])

    def test_menu_revealed_by_growing_clip(self):
        # 選單一出現就是整個外框，裁切範圍往下長出來：在過渡，不是一幀冒出。
        def menu(bottom):
            r = rec(0, 100, 400, 700)
            r[6:10] = [0.0, 100.0, 400.0, bottom]
            return r
        states = [{}] * 3 + [{1: menu(b)} for b in (160, 260, 380, 500, 620, 700)] + [{1: menu(700)}] * 4
        self.assertEqual(found(states), [])

    def test_outline_and_clear_fill_are_ignored(self):
        outline = rec(0, 100, 400, 500, type_='box', ink=0.0)
        clear = rec(0, 100, 400, 500, ink=0.004)
        self.assertEqual(found([{}] * 3 + [{1: outline, 2: clear}] * 5), [])

    def test_custom_paint_presence_is_unknown(self):
        paint = rec(0, 100, 400, 500, type_='paint', ink=None)
        self.assertEqual(found([{1: paint}] * 3 + [{}] * 5), [])

    def test_text_counts_a_quarter(self):
        # 字只畫筆畫：外框佔 3% 的一段字一幀冒出，只算 0.75%，不到門檻。
        line = rec(0, 100, 400, 124, type_='text', ink=0.25)
        self.assertEqual(found([{}] * 3 + [{1: line}] * 5), [])
        block = rec(0, 100, 400, 300, type_='text', ink=0.25)
        self.assertIn(('過程跳變', '一幀冒出'), found([{}] * 3 + [{1: block}] * 5))

    def test_snapshot_image_handed_over_is_fine(self):
        shot = rec(0, 0, 400, 800, type_='image', sig='snapshot', opaque=True)
        self.assertEqual(found([{1: shot}] * 3 + [{2: shot}] * 5), [])

    def test_image_size_does_not_define_a_snapshot(self):
        for width in (300, 360, 400):
            image = rec(0, 0, width, 800, type_='image', sig='a')
            self.assertIn(('過程跳變', '一幀消失'), found([{1: image}] * 4 + [{}] * 4))

    def test_rebuild_requires_same_visible_content(self):
        a = rec(10, 10, 220, 240, type_='image', sig='a')
        same = rec(10, 10, 220, 240, type_='image', sig='a')
        self.assertEqual(found([{1: a}] * 4 + [{2: same}] * 4), [])
        for b in (rec(10, 10, 220, 240, type_='image', sig='b'),
                  rec(10, 10, 220, 240, type_='image', sig='a', covered=True)):
            self.assertIn(('過程跳變', '一幀消失'), found([{1: a}] * 4 + [{2: b}] * 4))

    def test_first_frame_is_not_compared(self):
        # 點擊、甩動由測試一次送完，第 0 幀和動作前的差不比。
        self.assertEqual(found([{}] + [{1: BIG}] * 5), [])

    def test_small_change_is_ignored(self):
        dot = rec(10, 10, 20, 20)
        states = [{}] * 3 + [{1: dot}] * 5
        self.assertEqual(found(states), [])


class JumpTest(unittest.TestCase):
    def test_pop_in(self):
        states = [{}] * 3 + [{1: BIG}] * 5
        self.assertIn(('過程跳變', '一幀冒出'), found(states))

    def test_pop_out(self):
        states = [{1: BIG}] * 3 + [{}] * 5
        self.assertIn(('過程跳變', '一幀消失'), found(states))

    def test_shrink_then_vanish_at_full_opacity(self):
        # 展開返回縮到起點後整頁直接拿掉（#718）。
        states = []
        for i in range(31):
            s = 60 + 340 * (1 - i / 30) ** 3
            states.append({1: rec(0, 0, s, s * 2)})
        states += [{}] * 5
        self.assertIn(('收尾跳變', '最後一幀消失'), found(states))

    def test_content_swap(self):
        states = still(3, **{'1': BIG}) + still(5, **{'1': rec(0, 100, 400, 500, sig='別的')})
        self.assertIn(('過程跳變', '內容一幀換掉'), found([{1: s['1']} for s in states]))

    def test_color_swap(self):
        a = rec(0, 100, 400, 500, color=0xFFFFFFFF)
        b = rec(0, 100, 400, 500, color=0xFF000000)
        self.assertIn(('過程跳變', '顏色一幀換掉'), found([{1: a}] * 3 + [{1: b}] * 5))

    def test_gradual_color_is_fine(self):
        states = [{1: rec(0, 100, 400, 500, color=0xFF000000 + v * 0x010101)}
                  for v in [0] * 3 + list(range(0, 256, 8)) + [255] * 5]
        self.assertEqual(found(states), [])

    def test_whole_list_shifts_once_while_still(self):
        # 書單載完最後一頁，轉圈列拿掉後整片往下跳（#715）。
        xs = [0] * 5 + [64] * 5
        self.assertIn(('過程跳變', '靜止時一幀位移'),
                      found([{1: rec(0, 100 + x, 400, 500 + x)} for x in xs]))

    def test_shift_once_then_settles_slightly(self):
        # 整片跳下去以後，後面幾幀還有零點幾像素的小動作：仍是一幀位移。
        xs = [0] * 5 + [64] * 4 + [64.2, 64.3, 64.35, 64.4] + [64.4] * 3
        self.assertIn(('過程跳變', '靜止時一幀位移'),
                      found([{1: rec(0, 100 + x, 400, 500 + x)} for x in xs]))

    def test_alpha_switch_while_still(self):
        states = [{1: rec(0, 100, 400, 500, alpha=0.3)}] * 3 + [{1: BIG}] * 5
        self.assertIn(('過程跳變', '透明度一幀切換'), found(states))

    def test_start_jump(self):
        xs = [0, 80] + [80 + 10 * i for i in range(1, 15)]
        self.assertIn(('過程跳變', '開頭跳上去'), found(moving(xs)))

    def test_middle_jump(self):
        xs = ease_out()
        xs = xs[:10] + [x + 40 for x in xs[10:]]
        self.assertIn(('過程跳變', '中途跳一格'), found(moving(xs)))

    def test_end_jump(self):
        xs = ease_out()[:20]
        xs.append(300)
        self.assertIn(('收尾跳變', '最後一步突然切過去'), found(moving(xs)))

    def test_stall_one_frame(self):
        # 連點翻頁停一幀（#843）：11.7、0、49.2。
        xs = [0, 11.7, 11.7, 60.9, 108, 150, 185, 212, 230, 240, 244]
        self.assertIn(('過程跳變', '中途停一幀'), found(moving(xs)))

    def test_decel_step_rises(self):
        # 曲線只解到 0.001 時減速中途忽快忽慢（#843）。
        steps = [43.2, 47.4, 43.6, 42.4, 44.5, 37.5, 30, 22, 15, 9, 4, 1]
        xs = [0.0]
        for s in steps:
            xs.append(xs[-1] + s / 3)
        self.assertIn(('過程跳變', '減速中步距回升'), found(moving(xs)))

    def test_flash_position(self):
        xs = [0] * 5 + [30] + [0] * 5
        self.assertIn(('過程跳變', '閃一格'), found(moving(xs)))

    def test_flash_alpha(self):
        states = [{1: BIG}] * 3 + [{1: rec(0, 100, 400, 500, alpha=0.4)}] + [{1: BIG}] * 3
        self.assertIn(('過程跳變', '閃一格'), found(states))

    def test_flash_missing_one_frame(self):
        states = [{1: BIG}] * 3 + [{}] + [{1: BIG}] * 3
        self.assertIn(('過程跳變', '閃一格'), found(states))

    def test_flash_present_one_frame(self):
        states = [{}] * 3 + [{1: BIG}] + [{}] * 3
        self.assertIn(('過程跳變', '閃一格'), found(states))

    def test_single_frame_rebuild_keeps_the_same_content(self):
        states = [{1: BIG}] * 4 + [{2: BIG}] + [{1: BIG}] * 4
        self.assertEqual(found(states), [])
        states[4] = {2: rec(0, 100, 400, 500, sig='其他內容')}
        self.assertIn(('過程跳變', '閃一格'), found(states))

    def test_foreground_above_persistent_snapshot(self):
        shot = rec(0, 0, 400, 800, type_='image', sig='snapshot', opaque=True)
        states = [{1: shot, 2: BIG}] * 4 + [{1: shot}] * 4
        self.assertIn(('過程跳變', '一幀消失'), found(states))
        self.assertIn(('過程跳變', '一幀冒出'), found(states[::-1]))

    def test_translucent_snapshot_does_not_hide_removal(self):
        shot = rec(0, 0, 400, 800, type_='image', sig='snapshot', alpha=0.5)
        self.assertIn(('過程跳變', '一幀消失'), found([{1: BIG}] * 4 + [{2: shot}] * 4))

    def test_flash_content(self):
        other = rec(0, 100, 400, 500, sig='別的')
        states = [{1: BIG}] * 3 + [{1: other}] + [{1: BIG}] * 3
        self.assertIn(('過程跳變', '閃一格'), found(states))


class LoadTest(unittest.TestCase):
    def test_missing_frame_is_an_error(self):
        d, _ = data([{1: BIG}] * 3)
        d['frames'].pop(1)
        path = os.path.join(self._tmp(), 'samples.json')
        with open(path, 'w', encoding='utf-8') as f:
            import json
            json.dump(d, f)
        with self.assertRaises(ValueError):
            jumps.load(path)

    def _tmp(self):
        import tempfile
        return tempfile.mkdtemp()


class LabelTest(unittest.TestCase):
    def test_tied_elements_pick_the_same_label_every_run(self):
        # 兩個一樣大的元件一起跳（骨架換場的外框和換場層）：報的元件照種類與
        # 名稱挑，不照取樣代號或集合的順序，兩次一樣的巡檢比 JUMP 才不會換名字。
        xs = [0] * 5 + [64] * 5

        def label(first, second):
            states = [{1: rec(0, 100 + x, 400, 500 + x, type_='paint', sig=first),
                       2: rec(0, 100 + x, 400, 500 + x, type_='paint', sig=second)}
                      for x in xs]
            d, s = data(states)
            return [j['sample'] for j in jumps.find_jumps(d, s)]

        self.assertEqual(label('甲', '乙'), label('乙', '甲'))


class SkeletonBarTest(unittest.TestCase):
    def test_skeleton_bar_pops_in(self):
        # 骨架條是骨架自己畫的，一幀整條出現（骨架換場前後）也要抓。
        bar = rec(16, 300, 377, 345, type_='paint', sig='_RenderSkeletonBox', ink=None)
        self.assertIn(('過程跳變', '一幀冒出'), found([{}] * 4 + [{1: bar}] * 6))

    def test_skeleton_bars_vanish(self):
        bars = rec(16, 300, 377, 600, type_='paint', sig='_RenderSkeletonShapes', ink=None)
        self.assertIn(('過程跳變', '一幀消失'), found([{1: bars}] * 4 + [{}] * 6))

    def test_other_painters_still_not_judged(self):
        # 其他自己畫的元件不知道畫了多少，出現消失照舊不算。
        art = rec(16, 300, 377, 600, type_='paint', sig='_SomePainter', ink=None)
        self.assertEqual(found([{}] * 4 + [{1: art}] * 6), [])


class HeldPresenceTest(unittest.TestCase):
    def test_whole_block_vanishes_under_finger(self):
        # 手指按著時，整段看得到（沒被裁切、沒被蓋住）的正文區塊一幀不見，
        # 不是清單邊上被手指帶走的列，照樣要抓。
        block = rec(16, 200, 377, 500, type_='block', ink=0.25)
        self.assertIn(('過程跳變', '一幀消失'),
                      found([{1: block}] * 4 + [{}] * 6, touch=range(0, 10)))

    def test_whole_block_pops_in_under_finger(self):
        block = rec(16, 200, 377, 500, type_='block', ink=0.25)
        self.assertIn(('過程跳變', '一幀冒出'),
                      found([{}] * 4 + [{1: block}] * 6, touch=range(0, 10)))


class SlideInTest(unittest.TestCase):
    def panel(self, tops):
        # 面板從下緣滑上來，畫面高 800，看得到的是 800 以上那段。
        return [{1: rec(0, t, 400, t + 400, type_='surface', opaque=True)} if t < 800 else {}
                for t in tops]

    def test_panel_shows_up_half_way(self):
        # 前幾幀沒畫，第一次出現就已經露出 300 點，之後每幀只走二三十點。
        tops = [800] * 3 + [500, 470, 445, 425, 410, 402, 400] + [400] * 5
        self.assertIn(('過程跳變', '開頭跳上去'), found(self.panel(tops)))

    def test_panel_slides_in_from_the_edge(self):
        tops = [800] * 3 + [770, 700, 620, 545, 490, 450, 425, 410, 402, 400] + [400] * 5
        self.assertEqual(found(self.panel(tops)), [])

    def test_slide_in_under_finger_is_fine(self):
        # 手指拉出來的面板跟著手指，一次露出一大段不算。
        tops = [800] * 3 + [500, 470, 445, 425, 410, 402, 400] + [400] * 5
        self.assertEqual(found(self.panel(tops), touch=range(0, 15)), [])


if __name__ == '__main__':
    unittest.main()
