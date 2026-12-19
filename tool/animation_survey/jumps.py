"""從逐幀數值找出收尾跳變與過程跳變（GLOSSARY.md）。不讀畫面像素。

    python3 jumps.py <步驟資料夾或 samples.json> [...]     印出每段的跳變

數值是 `test/animation_survey/survey_samples.dart` 在固定時鐘（每幀 8333 微秒）
下、每一幀推完之後讀的：畫面上每個有畫東西的元件這一幀實際合成上去的外框、
看得到的範圍（裁切後）、透明度、內容（字、圖片）與顏色，以及有沒有被後畫的
不透明元件蓋住。第 -1 幀是做動作之前。

每個元件各自成一條逐幀序列，規則同 `tool/reader_stress/smooth.py` 的思路：

- **一幀冒出／一幀消失**：元件不經淡入、移入，在一幀內以不透明（透明度
  [POP_ALPHA] 以上）出現且下一幀不再變；或不經淡出、移出，一幀內從不透明
  消失（消失前看得到的面積比它前幾幀每幀縮小的量大 [RATIO] 倍以上）。重建
  換了物件、位置與內容都沒變的不算；拿掉的底下露出原本被蓋住、一模一樣的
  元件（長按選單關掉時浮起來的那列）也不算。定格換場拍的圖蓋著的範圍裡，
  底下的出現、消失、換掉都看不到，不算。
- **內容一幀換掉、顏色一幀換掉**：元件不動，字或圖片一幀換成別的，或顏色
  一幀變了 [COLOR_STEP] 階以上（前後幀都沒在變色）。
- **靜止時一幀位移、透明度一幀切換**：元件前後都靜止，只有一幀移動
  [INSTANT_PX] 實體像素以上，或透明度一幀變了 [INSTANT_ALPHA] 以上。
- **開頭跳上去、中途跳一格、收尾跳變**：一段變化的第一步、中間某一步或最後
  一步，比相鄰的步（中間比前後各 [WINDOW] 步、收尾比前 [TAIL] 步）大
  [RATIO] 倍又多 [FLOOR_PX] 實體像素（透明度多 [FLOOR_ALPHA]）。第一步比的
  是第二步，一路減速的照後兩步的減速比例往回推；出現那一幀就在原地淡入的，
  出現那一下算從透明度 0 起的第一步；從裁切邊緣移進來的（滑上來的面板），
  出現那一幀沿移動方向露出的長度算從完全看不到起的第一步。
- **中途停一幀**：一段變化中間有一幀不動，前後兩幀都動了 [STALL_PX] 實體像素
  （透明度 [STALL_ALPHA]）以上。
- **減速中步距回升**：同一方向的移動開始減速以後，某一步比上一步多走
  [DECEL_PX] 實體像素以上（同 smooth.py 的「減速步距忽增」）。
- **閃一格**：外框、透明度、內容或有沒有出現，只有一幀和前後不同、前後兩幀
  幾乎一樣。

手指按著的幀（`touch`，拖動、慢慢滑）畫面跟著手指走，那幾步不套步距的規則
（開頭、中途、收尾、停一幀、減速、一幀位移），被裁掉一截或被蓋住的元件也不算
一幀冒出、消失（清單照手指一次走好幾列，邊上一列直接出現、不見）；整個看得到
的元件一幀出現、不見，以及換掉與閃一格照算（手指做不到跳過去又跳回來）。
手指按下去（`input`，點、連點）的那一幀與下一幀是新的動作開始，可以突然
變快（不算開頭、中途、收尾跳與減速中回升），停一幀照算。

同一幀同一種跳變合併成一筆，面積是牽涉的元件看得到（沒被蓋住）的範圍
聯集佔整個畫面的比例。一幀冒出、消失、換掉與一幀位移要 [INSTANT_AREA]
以上，其餘要 [MIN_AREA] 以上；按下去的水波、開關這類小範圍的變化不算。

自己在 paint 裡畫的元件只有骨架條（[SKELETON_BARS]）照外框判出現與消失。
看不到的：其餘自己畫的內容（CustomPaint、骨架的呼吸、開關的圓鈕）、閱讀器正文
區塊的字色與內容、定格換場貼的兩張圖如何混合、只差最後像素的差異。這些幀的
圖層有變、數值沒變，數在每步的「數值看不到的幀」裡（`collect.py` 每步印
`SAMPLES … 數值看不到的幀=幾幀/動畫中幾幀`）。
"""
import json
import os
import sys

# 一步要比用來比的那幾步大幾倍才算跳。
RATIO = 1.5
# 比例之外還要多出的量：實體像素（約一個邏輯像素）、透明度。
FLOOR_PX = 3.0
FLOOR_ALPHA = 0.02
# 不透明到什麼程度算「直接冒出、直接消失」。
POP_ALPHA = 0.5
# 比這更透明的元件看不見，怎麼動都不算。
VISIBLE_ALPHA = 0.05
# 一幀切換的門檻。
INSTANT_PX = 3.0
INSTANT_ALPHA = 0.25
COLOR_STEP = 24
# 中途停一幀：前後兩步至少走了多少。
STALL_PX = 3.0
STALL_ALPHA = 0.03
# 減速中步距回升：比上一步多走多少實體像素。
DECEL_PX = 1.5
# 閃一格：前後兩幀的差，不到這一幀變化的這個比例。
FLASH = 0.25
# 比的是前後幾步、收尾前幾步；中間停不到這麼多幀的算同一段動作。
WINDOW = 2
TAIL = 3
GAP = 12
# 小於這個量算沒動（實體像素、透明度）。
STILL_PX = 0.05
STILL_ALPHA = 0.002
# 面積門檻（佔整個畫面）。
INSTANT_AREA = 0.01
MIN_AREA = 0.002
# 算面積聯集用的格子（邏輯像素）。
CELL = 4

KINDS = ('收尾跳變', '過程跳變')
INSTANT = {'一幀冒出', '一幀消失', '內容一幀換掉', '顏色一幀換掉', '靜止時一幀位移',
           '透明度一幀切換', '最後一幀消失'}

TYPE, SIG, RECT, BOUNDS, ALPHA, COLOR, OPAQUE, COVERED, INK = 0, 1, 2, 6, 10, 11, 12, 13, 14
# 字、正文區塊畫滿外框的程度（只畫筆畫）。
TEXT_INK = 0.25
# 畫滿外框不到這個程度的（只有框線、陰影、幾乎透明的底色）出現消失不算。
MIN_INK = 0.2
# 會出現、消失、換內容的元件；自己畫的（paint）不知道畫了多少，不算。
PRESENCE_TYPES = {'text', 'edit', 'block', 'image', 'box', 'fill', 'surface', 'veil'}
# 骨架條雖是自己畫的，整個外框都是骨架色，出現消失照外框算（報出的元件名稱
# 看得出是骨架條）。
SKELETON_BARS = {'_RenderSkeletonBox', '_RenderSkeletonShapes'}
# 移進來的元件出現那一幀就露出一段：夠不透明才算。
SLIDE_ALPHA = 0.95


def load(path):
    if os.path.isdir(path):
        path = os.path.join(path, 'samples.json')
    with open(path, encoding='utf-8') as f:
        data = json.load(f)
    frames = data['frames']
    if not frames or frames[0]['f'] != -1:
        raise ValueError(f'缺少動作前的取樣：{path}')
    if [fr['f'] for fr in frames] != list(range(-1, len(frames) - 1)):
        raise ValueError(f'幀序不完整：{path}')
    if len(data['phases']) != len(frames) - 1:
        raise ValueError(f'段落數和幀數不符：{path}')
    states, cur = [], {}
    for fr in frames:
        cur = dict(cur)
        for key in fr.get('del', []):
            cur.pop(str(key), None)
        for key, rec in fr.get('set', {}).items():
            if len(rec) != 15:
                raise ValueError(f'元件數值不完整：{path}')
            cur[key] = rec
        states.append(cur)
    return data, states


def _rect(rec, at):
    return rec[at:at + 4]


def _clip(rect, bounds):
    return (max(rect[0], bounds[0]), max(rect[1], bounds[1]),
            min(rect[2], bounds[2]), min(rect[3], bounds[3]))


def _visible(rec, rect=None):
    """看得到的範圍：外框（或指定的外框）和裁切範圍的交集。"""
    return _clip(_rect(rec, RECT) if rect is None else rect, _rect(rec, BOUNDS))


def _area(r):
    return max(0.0, r[2] - r[0]) * max(0.0, r[3] - r[1])


def _visible_area(rec):
    return _area(_visible(rec))


def _next_visible_area(before, rec):
    """照上一步的位移與大小變化再走一步，還看得到的面積（移出畫面的元件
    下一幀本來就該不見）。"""
    a, b = _rect(before, RECT), _rect(rec, RECT)
    return _area(_visible(rec, [2 * q - p for p, q in zip(a, b)]))


def _whole(rec):
    """外框整個看得到：沒被裁掉一截、沒被蓋住（不在清單邊上）。"""
    return (not rec[COVERED]
            and max(abs(p - q) for p, q in zip(_visible(rec), _rect(rec, RECT))) <= 0.5)


def _exposed(b, c):
    """出現那一幀沿著接下來移動的方向露出多長（邏輯像素）。"""
    dx, dy = _axis(b, c)
    x0, y0, x1, y1 = _visible(b)
    return max(0.0, x1 - x0) if abs(dx) >= abs(dy) else max(0.0, y1 - y0)


def _shown(rec):
    """看得到：在畫面上、沒被蓋住。"""
    return rec is not None and not rec[COVERED]


def _geo(a, b, dpr):
    """兩幀外框四邊移動最多的那一邊（實體像素）。"""
    return max(abs(p - q) for p, q in zip(_rect(a, RECT), _rect(b, RECT))) * dpr


def _visible_geo(a, b, dpr):
    """兩幀看得到的範圍四邊移動最多的那一邊（實體像素）。"""
    return max(abs(p - q) for p, q in zip(_visible(a), _visible(b))) * dpr


def _axis(a, b):
    """外框中心這一步的位移 (dx, dy)。"""
    ax0, ay0, ax1, ay1 = _rect(a, RECT)
    bx0, by0, bx1, by1 = _rect(b, RECT)
    return (bx0 + bx1 - ax0 - ax1) / 2, (by0 + by1 - ay0 - ay1) / 2


def _color_step(a, b):
    ca, cb = a[COLOR], b[COLOR]
    if ca is None or cb is None or ca == cb:
        return 0
    return max(abs(((ca >> s) & 255) - ((cb >> s) & 255)) for s in (0, 8, 16, 24))


def _ink(rec):
    """元件畫滿外框的程度；自己畫的不知道，當作畫滿。"""
    ink = rec[INK]
    return 1.0 if ink is None else ink


def _solid(rec):
    """出現、消失、換內容時看得出來的元件。拍下的畫面不算：它就是底下的樣子。"""
    if rec[TYPE] == 'paint':
        return rec[SIG] in SKELETON_BARS
    return (rec[TYPE] in PRESENCE_TYPES and rec[INK] is not None and rec[INK] >= MIN_INK
            and not _is_snapshot(rec))


def _is_snapshot(rec, size=None):
    """App 拍下的畫面：定格換場貼的圖（`snapshot`），或換分頁時蓋滿畫面的圖。"""
    if rec[TYPE] != 'image':
        return False
    if rec[SIG] == 'snapshot':
        return True
    return size is not None and _visible_area(rec) >= 0.9 * size[0] * size[1]


def _snapshot_rects(state, size):
    return [_visible(r) for r in state.values() if not r[COVERED] and _is_snapshot(r, size)]


def _under(rects, rec):
    """[rec] 看得到的範圍整個在其中一張拍下的畫面底下。"""
    x0, y0, x1, y1 = _visible(rec)
    return any(x0 >= r[0] - 1 and y0 >= r[1] - 1 and x1 <= r[2] + 1 and y1 <= r[3] + 1
               for r in rects)


class _Union:
    """格子聯集（每列一個整數當位元集合），算面積用。"""

    def __init__(self, size):
        self.cols = int(size[0] // CELL) + 2
        self.rows = {}

    def add(self, rect):
        x0, y0, x1, y1 = (round(v / CELL) for v in rect)
        if x1 <= x0 or y1 <= y0:
            return
        x0, x1 = max(0, x0), min(self.cols, x1)
        mask = ((1 << (x1 - x0)) - 1) << x0
        for y in range(max(0, y0), y1):
            self.rows[y] = self.rows.get(y, 0) | mask

    def area(self):
        return sum(bin(m).count('1') for m in self.rows.values()) * CELL * CELL


def segments(steps, still, gap=GAP):
    """有在變的步（> still）分成一段段，每段是那些步的序號；中間停不到
    [gap] 步的算同一段。"""
    out, cur, last = [], [], None
    for k, s in steps:
        if s <= still:
            continue
        if last is not None and k - last > gap:
            out.append(cur)
            cur = []
        cur.append(k)
        last = k
    if cur:
        out.append(cur)
    return out


def _series_rules(step, ks, still, floor, stall, instant, last):
    """一條序列（某元件的外框或透明度）的步距規則。[step] 是 k -> 這一步。"""
    found = []
    for k in ks:
        # 前後都有取樣而且都沒動：一幀就到位。動作之前畫面是停著的。後面
        # 還有零星的小動作也一樣，那些不是這一步的過渡。前兩步還在動的是
        # 停一幀，交給下面。
        before = step.get(k - 1, 0.0 if k == 1 else None)
        after = step.get(k + 1)
        if (before is not None and after is not None and step[k] >= instant
                and before <= still and after <= still
                and step.get(k - 2, 0.0) <= still):
            found.append((k, 'instant', step[k], 0.0))
    instants = {k for k, *_ in found}
    for seg in segments([(k, step[k]) for k in ks], still):
        if len(seg) == 1:
            continue
        first, second = seg[0], seg[1]
        if first not in instants and second == first + 1:
            # 對照第二步；一路減速的曲線照後兩步的減速比例往回推第一步。
            ref = step[second]
            third = step.get(second + 1)
            if third is not None and 0 < third < ref:
                ref = ref * ref / third
            if step[first] > RATIO * ref + floor:
                found.append((first, '開頭跳上去', step[first], ref))
        for k in range(first + 1, seg[-1]):
            if k not in step or k in instants:
                continue
            window = [step[j] for j in range(k - WINDOW, k + WINDOW + 1)
                      if j != k and j in step and first <= j <= seg[-1]]
            ref = max(window, default=0.0)
            if step[k] > RATIO * ref + floor:
                found.append((k, '中途跳一格', step[k], ref))
            elif (step[k] <= still and step.get(k - 1, 0) >= stall
                  and step.get(k + 1, 0) >= stall):
                found.append((k, '中途停一幀', step[k], min(step[k - 1], step[k + 1])))
        end = seg[-1]
        if end < last and end not in instants:
            prior = [step[j] for j in seg[-1 - TAIL:-1]]
            ref = max(prior, default=0.0)
            if prior and step[end] > RATIO * ref + floor:
                found.append((end, '最後一步突然切過去', step[end], ref))
    return found


def _decel(states, id_, ks, dpr):
    """同一方向減速以後，步距回升 [DECEL_PX] 以上。"""
    found = []
    peak = prev = None
    direction = None
    decelerating = False
    for k in ks:
        a, b = states[k - 1].get(id_), states[k].get(id_)
        dx, dy = _axis(a, b)
        s = _geo(a, b, dpr)
        if s <= STILL_PX:
            peak = prev = direction = None
            decelerating = False
            continue
        d = (dx > 0, dy > 0) if abs(dx) + abs(dy) > 1e-9 else direction
        if direction is not None and d != direction:
            peak = prev = None
            decelerating = False
        direction = d
        if prev is not None:
            if s < prev - DECEL_PX:
                decelerating = True
            elif decelerating and s > prev + DECEL_PX:
                found.append((k, '減速中步距回升', s, prev))
        peak = s if peak is None else max(peak, s)
        prev = s
    return found


def find_jumps(data, states):
    """回傳跳變清單，每筆 {kind, what, frame, step, ref, area, sample}。"""
    dpr = data['dpr']
    size = data['size']
    screen = size[0] * size[1]
    last = len(states) - 1
    events = {}
    # 手指按著：這一步的前後任一幀按著（第 k 個狀態是第 k-1 幀）。
    touch = [bool(fr.get('touch')) for fr in data['frames']]
    held = {k for k in range(1, len(states)) if touch[k] or touch[k - 1]}
    # 拍下的畫面蓋著的範圍：底下換掉、出現、消失都看不到，蓋上、拿掉時
    # 畫面和拍下來的一樣（只差最後像素的不看）。
    snaps = [_snapshot_rects(s, size) for s in states]

    def solid(rec):
        return _solid(rec) and not _is_snapshot(rec, size)
    pressed = [bool(fr.get('input')) for fr in data['frames']]
    restart = {k for k in range(1, len(states)) if pressed[k] or pressed[k - 1]}
    speedup = {'開頭跳上去', '中途跳一格', '最後一步突然切過去', '減速中步距回升'}

    def add(k, kind, what, rec, step, ref):
        key = (k, kind, what)
        e = events.setdefault(key, {'full': _Union(size), 'thin': _Union(size), 'best': None})
        if not _shown(rec) or _ink(rec) < MIN_INK or rec[ALPHA] < VISIBLE_ALPHA:
            return
        # 字只畫筆畫：和實心的元件分開算，面積打折。
        e['full' if _ink(rec) >= 0.5 else 'thin'].add(_visible(rec))
        # 一樣大的照種類與名稱挑，不照元件代號或集合的順序：同一份取樣每次報
        # 同一個元件。
        rank = (_visible_area(rec), str(rec[TYPE]), str(rec[SIG]))
        if e['best'] is None or rank > e['best'][0]:
            e['best'] = (rank, rec, step, ref)

    ids = set()
    for s in states:
        ids.update(s)
    for id_ in sorted(ids, key=str):
        recs = [s.get(id_) for s in states]
        ks = [k for k in range(1, len(states)) if recs[k] is not None and recs[k - 1] is not None]
        geo = {k: _geo(recs[k - 1], recs[k], dpr) for k in ks}
        alpha = {k: abs(recs[k][ALPHA] - recs[k - 1][ALPHA]) for k in ks}
        # 出現那一幀就在原地淡入（下一幀沒動、透明度還在變）：出現那一下是從 0
        # 起的第一步。跟著移動進來的（換頁的陰影、捲進來的列）出現是移動帶的。
        fade_in = [k for k in range(1, len(states) - 1)
                   if recs[k - 1] is None and recs[k] is not None and recs[k + 1] is not None
                   and abs(recs[k + 1][ALPHA] - recs[k][ALPHA]) > STILL_ALPHA
                   and _geo(recs[k], recs[k + 1], dpr) <= STILL_PX]
        alpha.update({k: recs[k][ALPHA] for k in fade_in})
        alpha_ks = sorted(set(ks) | set(fade_in))
        # 從裁切邊緣移進來的（滑上來的面板）：出現那一幀露出的長度算從完全看不到
        # 起的第一步。手指帶的、剛按下去的、紙不算。
        slide_in = [k for k in range(1, len(states) - 1)
                    if recs[k - 1] is None and recs[k] is not None and recs[k + 1] is not None
                    and k not in held and k not in restart
                    and recs[k][ALPHA] >= SLIDE_ALPHA and solid(recs[k])
                    and recs[k][TYPE] != 'veil' and not _whole(recs[k])
                    and _geo(recs[k], recs[k + 1], dpr) > STILL_PX]
        geo.update({k: _exposed(recs[k], recs[k + 1]) * dpr for k in slide_in})
        geo_ks = sorted(set(ks) | set(slide_in))
        for k, what, step, ref in _series_rules(geo, geo_ks, STILL_PX, FLOOR_PX, STALL_PX, INSTANT_PX, last):
            if k in held or k in restart and what in speedup:
                continue
            what = '靜止時一幀位移' if what == 'instant' else what
            kind = '收尾跳變' if what == '最後一步突然切過去' else '過程跳變'
            add(k, kind, what, recs[k], round(step, 2), round(ref, 2))
        for k, what, step, ref in _series_rules(alpha, alpha_ks, STILL_ALPHA, FLOOR_ALPHA, STALL_ALPHA, INSTANT_ALPHA, last):
            if k in held or k in restart and what in speedup:
                continue
            what = '透明度一幀切換' if what == 'instant' else '透明度' + what
            kind = '收尾跳變' if what.endswith('最後一步突然切過去') else '過程跳變'
            # 透明度變小時看的是變之前的樣子。
            before = recs[k - 1]
            rec = recs[k] if before is None or recs[k][ALPHA] >= before[ALPHA] else before
            add(k, kind, what, rec, round(step, 3), round(ref, 3))
        for k, what, step, ref in _decel(states, id_, ks, dpr):
            if k in held or k in restart:
                continue
            add(k, '過程跳變', what, recs[k], round(step, 2), round(ref, 2))
        for k in range(1, len(states)):
            a, b = recs[k - 1], recs[k]
            c = recs[k + 1] if k + 1 < len(states) else None
            # 手指按著時清單照手指一次走好幾列，邊上一列（被裁掉一截或被蓋住）直接
            # 出現、不見是手指帶的；整個看得到的一幀出現、不見，和跳過去又跳回來
            # （閃一格）手指做不到，照樣看。
            if (b is not None and a is None and b[ALPHA] >= POP_ALPHA and solid(b)
                    and (k not in held or _whole(b))):
                # 下一幀外框、看得到的範圍與透明度都沒變才算一幀冒出；裁切範圍
                # 還在長（選單往下展開）是在過渡。
                still = c is None and k == last or (
                    c is not None and _geo(b, c, dpr) <= STILL_PX
                    and _visible_geo(b, c, dpr) <= STILL_PX
                    and abs(c[ALPHA] - b[ALPHA]) <= STILL_ALPHA)
                if (still and not _under(snaps[k - 1], b)
                        and not _rebuilt(states, k, b, dpr, before=True)):
                    add(k, '過程跳變', '一幀冒出', b, round(b[ALPHA], 3), 0.0)
            if (a is not None and b is None and a[ALPHA] >= POP_ALPHA
                    and (k not in held or _whole(a))
                    and _shown(a) and solid(a) and not _under(snaps[k], a)):
                if not _rebuilt(states, k, a, dpr, before=False):
                    shrink = [_visible_area(recs[j - 1]) - _visible_area(recs[j])
                              for j in range(max(1, k - TAIL), k)
                              if recs[j] is not None and recs[j - 1] is not None]
                    gone = _visible_area(a)
                    ref = max(shrink, default=0.0)
                    p = recs[k - 2] if k >= 2 else None
                    left = _next_visible_area(p, a) if p is not None else gone
                    if gone > RATIO * ref + CELL * CELL and left > FLASH * gone:
                        moving = any(geo.get(j, 0) > STILL_PX for j in range(k - TAIL, k))
                        if moving:
                            add(k, '收尾跳變', '最後一幀消失', a, round(gone / screen, 4), round(ref / screen, 4))
                        else:
                            add(k, '過程跳變', '一幀消失', a, round(gone / screen, 4), 0.0)
            if (a is not None and b is not None and min(a[ALPHA], b[ALPHA]) >= POP_ALPHA
                    and solid(b)):
                if a[SIG] != b[SIG] and geo.get(k, 0) <= STILL_PX:
                    if c is None or c[SIG] == b[SIG]:
                        add(k, '過程跳變', '內容一幀換掉', b, 0.0, 0.0)
                step = _color_step(a, b)
                if step >= COLOR_STEP:
                    p = recs[k - 2] if k >= 2 else None
                    if ((p is None or _color_step(p, a) == 0)
                            and (c is None or _color_step(b, c) == 0)):
                        add(k, '過程跳變', '顏色一幀換掉', b, step, 0)
            # 閃一格：只有第 k 幀和前後不同，前後兩幀幾乎一樣。
            if c is not None and a is not None and b is not None:
                there, back, skip = _geo(a, b, dpr), _geo(b, c, dpr), _geo(a, c, dpr)
                if there > FLOOR_PX and back > FLOOR_PX and skip <= FLASH * min(there, back):
                    add(k, '過程跳變', '閃一格', b, round(there, 2), round(skip, 2))
                there = abs(b[ALPHA] - a[ALPHA])
                back = abs(c[ALPHA] - b[ALPHA])
                skip = abs(c[ALPHA] - a[ALPHA])
                if there > 0.1 and back > 0.1 and skip <= FLASH * min(there, back):
                    add(k, '過程跳變', '閃一格', b if b[ALPHA] > a[ALPHA] else a, round(there, 3), round(skip, 3))
                if a[SIG] == c[SIG] != b[SIG] and b[ALPHA] >= POP_ALPHA and solid(b):
                    add(k, '過程跳變', '閃一格', b, 0.0, 0.0)
            if c is not None and a is not None and b is None and a[ALPHA] >= POP_ALPHA \
                    and _geo(a, c, dpr) <= STILL_PX and _shown(a) and solid(a) \
                    and not _under(snaps[k], a):
                add(k, '過程跳變', '閃一格', a, 0.0, 0.0)
            if c is None and a is None and b is not None and b[ALPHA] >= POP_ALPHA \
                    and k + 1 < len(states) and solid(b) \
                    and not _under(snaps[k - 1], b) and not _under(snaps[k + 1], b):
                add(k, '過程跳變', '閃一格', b, 0.0, 0.0)

    found = []
    for (k, kind, what), e in sorted(events.items()):
        # 第 0 幀和動作前比：點擊、甩動由測試一次送完，那一下的變化不比
        # （手機上手勢分散在好幾幀）。
        if e['best'] is None or k < 2:
            continue
        full = e['full'].area()
        for y, m in e['full'].rows.items():
            e['thin'].rows[y] = e['thin'].rows.get(y, 0) | m
        area = (full + TEXT_INK * (e['thin'].area() - full)) / screen
        limit = INSTANT_AREA if what in INSTANT else MIN_AREA
        if area < limit:
            continue
        _, rec, step, ref = e['best']
        found.append({'kind': kind, 'what': what, 'frame': k - 1, 'step': step, 'ref': ref,
                      'area': round(area, 4), 'sample': f'{rec[TYPE]}:{rec[SIG]}'[:40]})
    return found


def _rebuilt(states, k, rec, dpr, before):
    """重建換了物件：另一個元件在同一幀反過來消失（或出現），或在同一幀被蓋住
    （或露出來），種類、內容、位置、透明度都一樣，看起來沒變。"""
    other = states[k - 1] if before else states[k]
    this = states[k] if before else states[k - 1]
    for key, o in other.items():
        # 早就在的只算原本被蓋住、這一幀露出來（出現時是反過來被新的蓋住）。
        if key in this and not (this[key][COVERED] and not o[COVERED]):
            continue
        # 換成另一張同位置的圖不算：App 拍的畫面（換分頁、定格換場）由另一張
        # 內容一樣的圖接手，數值看不出圖的內容。
        same = o[SIG] == rec[SIG] or rec[TYPE] == 'image'
        if (o[TYPE] == rec[TYPE] and same and o[COLOR] == rec[COLOR]
                and abs(o[ALPHA] - rec[ALPHA]) <= 0.02 and _geo(o, rec, dpr) <= 1.0):
            return True
    return False


def blind_frames(data, states):
    """圖層有變、數值沒變的幀數（數值看不到的變化）。"""
    moving = data.get('moving')
    if not moving:
        return 0
    frames = data['frames']
    return sum(1 for i, m in enumerate(moving)
               if m and not frames[i + 1].get('set') and not frames[i + 1].get('del'))


def analyze(path):
    data, states = load(path)
    found = find_jumps(data, states)
    for j in found:
        f = j['frame']
        j['phase'] = data['phases'][f] if 0 <= f < len(data['phases']) else '動作前'
    moving = sum(1 for m in data.get('moving') or [] if m)
    return found, {'blind': blind_frames(data, states), 'moving': moving,
                   'mismatch': data.get('mismatch', {})}


def describe(name, j):
    return (f"JUMP {name} {j['kind']} {j['what']} 第 {j['frame']} 格（{j['phase']}）"
            f"一步 {j['step']}、對照 {j['ref']}、面積 {j['area'] * 100:.2f}%（{j['sample']}）")


def main():
    for path in sys.argv[1:]:
        name = os.path.basename(os.path.normpath(path))
        found, info = analyze(path)
        for j in found:
            print(describe(name, j))
        print(f"SAMPLES {name} 數值看不到的幀={info['blind']}/{info['moving']} 畫時位移改讀圖層={info['mismatch']}")


if __name__ == '__main__':
    main()
