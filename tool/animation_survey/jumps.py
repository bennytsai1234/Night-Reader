"""從逐幀錄影找出收尾跳變與過程跳變（GLOSSARY.md）。

    python jumps.py <錄影資料夾> [<錄影資料夾> ...]     印出每段的跳變

錄影是 `test/support/frame_recording.dart` 寫的 `frames.rgba` 加 `meta.json`。
每格固定推進 8.3ms、像素沒有壓縮，畫面一樣就逐像素一樣，所以「畫面在變」
就是和上一格有任何一個像素不同。看的是每一格變了多少：

- **一步**：這一格和上一格的平均色差（0–255，整個畫面平均）。動畫照曲線走，
  一步和相鄰的一步差不多大，減速時一路變小、加速時一路變大。
- **收尾跳變**：一段變化的最後一步比前幾步大很多，結束那一下突然切過去。
- **過程跳變**：一段變化中間某一步比前後各兩步都大很多（中途修正、跳了一格），
  或只有某一格和前後都不同、前後兩格卻幾乎一樣（閃一格），或一段的第一步比
  第二步大很多（開頭跳上去），或只有一格在變（瞬間切換，沒有淡入）。

只算夠大的：那一步變了的像素佔整個畫面 [MIN_AREA] 以上，平均色差 [MIN_STEP]
以上；按下去的水波、開關這類小範圍的變化不算。只有邊上的深淺變了的一步
（動畫快停下時照整數實體像素走，好幾格才挪一個像素，見 [_nudge]）也不算，
它和前後的步不比。

量不到的：錄影從點下去之後那一格開始，點下去那一刻就換掉的畫面（例如換排序
時書卡在第 0 格就消失）沒有上一格可比；整片平移時平均色差跟位移不成比例，
最後一步多挪幾個像素不一定看得出來。
"""
import json
import os
import sys

# 一步要比用來比的那幾步大幾倍才算跳。
RATIO = 3.0
# 變了的像素至少佔整個畫面多少；差超過 [AREA_LEVEL] 階的像素才算變了（骨架呼吸
# 這類每格只差一兩階的不算）。
MIN_AREA = 0.002
AREA_LEVEL = 2
# 只有一格在變（瞬間切換）的，變的範圍至少佔整個畫面多少。
INSTANT_AREA = 0.01
# 平均色差至少多少（0–255，整個畫面平均）。
MIN_STEP = 0.05
# 閃一格：前一格和後一格的差，不到這一格變化的這個比例。
FLASH = 0.25
# 中途跳一格比的是前後各幾步。
WINDOW = 2
# 收尾跳變比的是最後一步之前有變的幾步。
TAIL = 3
# 慢慢停下的一步：變了的像素不在「前後兩格都有邊」的地方的，不超過這個比例。
NUDGE_MISS = 0.25
# 相鄰像素亮度差超過這個值算邊。
EDGE = 8
# 中間停不到這麼多格的算同一段動作（12 格約 0.1 秒）。
GAP = 12

KINDS = ('收尾跳變', '過程跳變')


def _edges(gray):
    """每個像素周圍 1 像素內有沒有邊（相鄰像素亮度差超過 [EDGE]）。"""
    import numpy as np
    g = np.zeros(gray.shape, bool)
    dx = np.abs(np.diff(gray, axis=1)) > EDGE
    dy = np.abs(np.diff(gray, axis=0)) > EDGE
    g[:, 1:] |= dx
    g[:, :-1] |= dx
    g[1:, :] |= dy
    g[:-1, :] |= dy
    out = g.copy()
    out[1:, :] |= g[:-1, :]
    out[:-1, :] |= g[1:, :]
    out[:, 1:] |= out[:, :-1].copy()
    out[:, :-1] |= out[:, 1:].copy()
    return out


def _nudge(changed, edges_cur, edges_prev, rgb, prev):
    """這一格是不是上一格的東西挪了不到一兩個像素（動畫快停下時照整數實體像素
    走的一步）：變了的像素幾乎都在上一格和這一格都有邊的地方。

    錄影縮成邏輯尺寸，挪一個實體像素在錄影裡是邊上的深淺變了，不是整數平移。
    東西突然出現時，它在上一格的位置沒有邊，不算。
    """
    total = int(changed.sum())
    miss = int((changed & ~(edges_cur & edges_prev)).sum())
    allowed = NUDGE_MISS * total
    if miss <= allowed:
        return True

    # 邊緣移出畫布時，最外一列在當格已沒有邊。要求它精確換成前一格的
    # 內鄰，且內部的變化也朝同方向插值，避免把邊線消失誤認成平移。
    import numpy as np
    for axis in (0, 1):
        if changed.shape[axis] < 3:
            continue
        for side, direction in ((0, 1), (-1, -1)):
            border = (side, slice(None)) if axis == 0 else (slice(None), side)
            lost = changed[border] & edges_prev[border] & ~edges_cur[border]
            if miss - lost.sum() > allowed:
                continue
            adjacent = prev.take(side + direction, axis=axis)
            matched = lost & (rgb[border] == adjacent).all(axis=1)
            if miss - matched.sum() > allowed:
                continue
            y, x = np.nonzero(changed[1:-1, 1:-1])
            if len(y) < matched.sum():
                continue
            y += 1
            x += 1
            start = prev[y, x]
            end = prev[y + direction, x] if axis == 0 else prev[y, x + direction]
            current = rgb[y, x]
            between = (np.minimum(start, end) <= current) & (current <= np.maximum(start, end))
            if between.all(axis=1).mean() >= 1 - NUDGE_MISS:
                return True
    return False


def metrics(frames, changes=None):
    """每格：和上一格的平均色差、變了的像素比例、前一格和後一格的平均色差，
    以及是不是只有邊上的深淺變了（[_nudge]）。

    [frames] 依序提供 (h, w, 4) 的 uint8 畫面，None 表示沿用上一格。第 0 格沒有
    上一格，數值都是 0；最後一格沒有後一格，`skip` 是 0。
    """
    import numpy as np
    step, area, skip, nudge = [], [], [], []
    weights = np.array([0.299, 0.587, 0.114], np.float32)
    prev2 = prev = prev_edges = None
    for i, frame in enumerate(frames):
        step.append(0.0)
        area.append(0.0)
        skip.append(0.0)
        nudge.append(False)
        if changes is not None:
            changes.append([0])
        rgb = prev if frame is None else frame[:, :, :3].astype(np.int16)
        if rgb is None:
            raise ValueError('首格沒有完整畫面')
        edges = None
        if prev is not None:
            # 沿用標記已由傳送端逐位元組核對，不必再轉換與相減。
            if frame is not None:
                d = np.abs(rgb - prev)
                step[i] = float(d.mean())
            # RGB 完全相同，保留這格的時間位置與前一格的邊緣。
            # A、B、B 的跨格差就是 A 到 B，不能當成 A、B、A 閃回。
            if step[i] == 0:
                if prev2 is not None:
                    skip[i - 1] = step[i - 1]
                prev2 = prev
                continue
            delta = d.max(axis=2)
            if changes is not None:
                # 播放頁連一階色差也要列，跳變仍只看超過 AREA_LEVEL 的像素。
                changes[i][0] = int(np.count_nonzero(delta))
            big = delta > AREA_LEVEL
            area[i] = float(big.mean())
            if area[i] >= MIN_AREA and step[i] >= MIN_STEP:
                edges = _edges(rgb @ weights)
                if prev_edges is None:
                    prev_edges = _edges(prev @ weights)
                # 只算真的看得出來的差（同 [AREA_LEVEL]）：整頁挪不到一個實體
                # 像素時，平滑的封面與背景會整片差一階，只算這種差會把邊上的
                # 對齊誤判成內容變了。
                nudge[i] = _nudge(big, edges, prev_edges, rgb, prev)
        if prev2 is not None:
            skip[i - 1] = step[i] if prev2 is prev else float(np.abs(rgb - prev2).mean())
            # 一格就回到原畫面時，去、回兩步都要交給閃爍判讀。
            if step[i - 1] > 0 and step[i] > 0 and skip[i - 1] <= FLASH * min(step[i - 1], step[i]):
                nudge[i - 1] = nudge[i] = False
        prev2, prev, prev_edges = prev, rgb, edges
    return {'step': step, 'area': area, 'skip': skip, 'nudge': nudge}


def motions(step, gap=None):
    """畫面在變的格（step > 0）分成一段段動作，每段是那些格的序號。

    中間停不到 [GAP] 格的算同一段：動畫快停下時照整數像素走，常常好幾格才
    挪一個像素，中間夾著沒變的格。
    """
    gap = GAP if gap is None else gap
    out, cur, last = [], [], None
    for i, s in enumerate(step):
        if s <= 0:
            continue
        if last is not None and i - last > gap:
            out.append(cur)
            cur = []
        cur.append(i)
        last = i
    if cur:
        out.append(cur)
    return out


def _big(m, i):
    return (m['area'][i] >= MIN_AREA and m['step'][i] >= MIN_STEP
            and not m.get('nudge', [False] * (i + 1))[i])


def find_jumps(m, last_frame=None):
    """回傳跳變清單，每筆 {kind, what, frame, step, ref, area}。

    每一步只和同一段動作裡前後有變的那幾步比，沒變的格不算。[last_frame] 是
    錄影最後一格的序號；一段動作一路變到錄影結束（還沒停下來）時不算收尾。
    """
    step, skip = m['step'], m['skip']
    last = len(step) - 1 if last_frame is None else last_frame
    found = []

    def back(i):
        """第 i 格的前一格和後一格幾乎一樣（第 i 格變了又變回去）。"""
        if i < 1 or i + 1 >= len(step):
            return False
        return step[i] > 0 and skip[i] <= FLASH * min(step[i], step[i + 1])

    def add(kind, what, i, ref):
        found.append({'kind': kind, 'what': what, 'frame': i,
                      'step': round(step[i], 3), 'ref': round(ref, 3),
                      'area': round(m['area'][i], 4)})

    # 只看夠大的步：同時還有小範圍的變化（分頁列的膠囊、按下去的回饋）時，
    # 它們夾在大的步中間，不拿來比。
    big = [step[i] if _big(m, i) else 0.0 for i in range(len(step))]
    for seg in motions(big):
        if len(seg) == 1:
            # 只有一格在變的，小範圍的多半是資料更新（數字、進度、游標），
            # 佔畫面 [INSTANT_AREA] 以上才算。
            if m['area'][seg[0]] >= INSTANT_AREA:
                add('過程跳變', '瞬間切換', seg[0], 0.0)
            continue
        first, second = seg[0], seg[1]
        # 靜止後閃一格只有跳出、回復兩步，第一步不在下方的中段迴圈。
        if second == first + 1 and back(first) and not back(first - 1) and not back(second):
            add('過程跳變', '閃一格', first, skip[first])
        elif step[first] >= RATIO * step[second]:
            add('過程跳變', '開頭跳上去', first, step[second])
        for k in range(1, len(seg) - 1):
            i = seg[k]
            # 和前後各兩步比：選單打開時裡面的字在三四格內快速交叉淡換，
            # 那幾步彼此差不多大，只是比旁邊慢慢變形的玻璃大。
            ref = max(step[j] for j in seg[max(0, k - WINDOW):k + WINDOW + 1] if j != i)
            if step[i] >= RATIO * ref:
                add('過程跳變', '中途跳一格', i, ref)
            elif (seg[k + 1] == i + 1 and back(i)
                  and not back(i - 1) and not back(i + 1)):
                # 只有這一格回得去：捲動一排排長得一樣的清單時，每一格都和
                # 隔一格幾乎一樣，那是畫面一直在動，不是閃。
                add('過程跳變', '閃一格', i, skip[i])
        end = seg[-1]
        if end < last:
            ref = max(step[j] for j in seg[-1 - TAIL:-1])
            if step[end] >= RATIO * ref:
                add('收尾跳變', '最後一步突然切過去', end, ref)
    return found


def read_pixels(source):
    """RGBA1 寬高之後每格 0 沿用上一格，1 後接完整像素。"""
    import numpy as np
    version, width, height = source.readline().split()
    if version != b'RGBA1':
        raise ValueError('不支援的像素串流')
    w, h = int(width), int(height)
    if w <= 0 or h <= 0:
        raise ValueError('畫面尺寸必須為正')
    size = w * h * 4
    started = False
    while flag := source.read(1):
        if flag == b'\0' and started:
            yield None
            continue
        if flag != b'\1':
            raise ValueError('未知的像素標記或首格沒有完整畫面')
        data = source.read(size)
        if len(data) != size:
            raise ValueError('缺少完整像素')
        started = True
        yield np.frombuffer(data, np.uint8).reshape(h, w, 4)


def analyze(rec_dir):
    """即時量測和播放用錄影共用同一套跳變判讀。"""
    with open(os.path.join(rec_dir, 'meta.json'), encoding='utf-8') as f:
        meta = json.load(f)
    if 'pixelMetrics' in meta:
        m = meta['pixelMetrics']
    else:
        import numpy as np
        w, h = meta['width'], meta['height']
        frames = np.memmap(os.path.join(rec_dir, 'frames.rgba'), np.uint8, 'r').reshape(-1, h, w, 4)
        m = metrics(frames)
    return analyze_metrics(rec_dir, meta, m)


def analyze_metrics(rec_dir, meta, m):
    n = len(meta['phases'])
    if not n or len(meta['costs']) != n or not isinstance(m, dict):
        raise ValueError(f'缺少完整幀資料：{rec_dir}')
    for key, limit in [('step', 255), ('skip', 255), ('area', 1), ('nudge', None)]:
        values = m.get(key)
        if not isinstance(values, list) or len(values) != n:
            raise ValueError(f'缺少完整幀資料：{rec_dir} {key}')
        for v in values:
            valid = (type(v) is bool if limit is None else
                     type(v) in (int, float) and 0 <= v <= limit)
            if not valid:
                raise ValueError(f'像素數值錯誤：{rec_dir} {key}')
    found = find_jumps(m)
    for j in found:
        j['phase'] = meta['phases'][j['frame']] if j['frame'] < len(meta['phases']) else ''
    return found


def describe(name, j):
    return (f"JUMP {name} {j['kind']} {j['what']} 第 {j['frame']} 格（{j['phase']}）"
            f"一步 {j['step']}、對照 {j['ref']}、面積 {j['area'] * 100:.2f}%")


def main():
    if sys.argv[1:] == ['--stream']:
        json.dump(metrics(read_pixels(sys.stdin.buffer)), sys.stdout, allow_nan=False)
        return
    for rec in sys.argv[1:]:
        name = os.path.basename(os.path.normpath(rec))
        for j in analyze(rec):
            print(describe(name, j))


if __name__ == '__main__':
    main()
