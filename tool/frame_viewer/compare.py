"""把 FRAME_RECORD 錄下的改前、改後做成並排頁（`tool/frame_budget_compare.sh` 的 FRAME_VIEW=1）。

    python tool/frame_viewer/compare.py <改前錄影資料夾> <改後錄影資料夾> <輸出.html> [對照表.md]

錄影資料夾裡一段一個子資料夾（`frames.rgba`、`meta.json`，`test/support/frame_budget.dart`
的 FRAME_RECORD）。兩邊照（測試名稱、這段名稱、第幾次出現）對起來，每一對接成一支
左右並排的影片（短的那邊停在最後一格補齊），整支嵌進頁面：T3 的 html_render 不載入
本機的影片檔，只認頁面裡的內容。只有一邊有的那段照樣放，另一邊留白。

頁面一次放一段：上面是判定、診斷（`diagnose.py`：哪幾格卡、為什麼、用哪一招，點格數跳過去）、
並排影片與兩邊每幀主執行緒時間、重建數的時間軸，下面是
每個情境一列的對照表，點一列換成那一段。時間軸與影片上可以按住拖。判定與表上的數字照不錄影那次（對照表，給了
才有）；沒有對照表的段落照錄影那次算，存畫面每幀多 0.3–0.5ms，頁面上標明。播放預設「每次刷新一格」：螢幕每刷新
一次換下一格，每一格都看得到；螢幕比錄影慢（100Hz 對 120Hz）時看起來比原速慢，頁面
寫出實際刷新率、放慢成幾倍與漏了幾格。

需要 ffmpeg。
"""
import base64
import math
import json
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from diagnose import diagnose, response_ms
from recording import checked_rgba

TEMPLATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'compare.html')


def segments(root):
    """[(鍵, 資料夾, meta)]，鍵是（測試、名稱、同名第幾次）。"""
    found, seen = [], {}
    if not root or not os.path.isdir(root):
        return found
    for name in sorted(os.listdir(root)):
        path = os.path.join(root, name)
        if name.endswith('.dart') and os.path.isdir(path):
            for key, folder, meta in segments(path):
                found.append(((*key, name), folder, meta))
            continue
        meta_path = os.path.join(path, 'meta.json')
        if not os.path.isfile(meta_path):
            continue
        with open(meta_path, encoding='utf-8') as f:
            meta = json.load(f)
        if not meta.get('costs'):
            continue
        label = meta.get('label') or f'未命名（{name}）'
        base = (meta.get('test', ''), label)
        seen[base] = seen.get(base, 0) + 1
        found.append(((*base, seen[base]), path, meta))
    return found


def pair(base, head):
    """照改後的順序排，改前才有的接在後面。"""
    by_key = {key: (path, meta) for key, path, meta in base}
    pairs, used = [], set()
    for key, path, meta in head:
        pairs.append((key, by_key.get(key), (path, meta)))
        used.add(key)
    for key, path, meta in base:
        if key not in used:
            pairs.append((key, (path, meta), None))
    return pairs


def encode(left, right, out):
    """兩段錄影接成一支左右並排的 H.264（一邊沒有時用同尺寸的底色補）。"""
    sides = [s for s in (left, right) if s]
    w, h = sides[0][1]['width'], sides[0][1]['height']
    fps = 1000 / sides[0][1]['frameMs']
    count = max(len(s[1]['costs']) for s in sides)
    args, filters, labels = ['ffmpeg', '-loglevel', 'error', '-y'], [], []
    for i, side in enumerate((left, right)):
        if side:
            path, meta = side
            args += ['-f', 'rawvideo', '-pix_fmt', 'rgba', '-s', f"{meta['width']}x{meta['height']}",
                     '-r', f'{fps}', '-i', checked_rgba(path, meta)]
            pad = count - len(meta['costs'])
            chain = f'[{len([a for a in args if a == "-i"]) - 1}:v]'
            chain += f'scale={w}:{h},' if (meta['width'], meta['height']) != (w, h) else ''
            chain += f'tpad=stop_mode=clone:stop={pad}' if pad else 'null'
        else:
            args += ['-f', 'lavfi', '-i', f'color=c=0x202020:s={w}x{h}:r={fps}:d={count / fps}']
            chain = f'[{len([a for a in args if a == "-i"]) - 1}:v]null'
        filters.append(f'{chain}[v{i}]')
        labels.append(f'[v{i}]')
    graph = ';'.join(filters) + f';{"".join(labels)}hstack=inputs=2,format=yuv420p[out]'
    args += ['-filter_complex', graph, '-map', '[out]', '-frames:v', str(count), '-r', f'{fps}',
             # 每 4 格一張完整畫面（-g 4）：拖到哪一格最多多解 3 格，畫質不變；每格都完整時整頁大 8 倍。
             '-c:v', 'libx264', '-preset', 'medium', '-crf', '16', '-tune', 'animation',
             '-g', '4', '-bf', '0', '-movflags', '+faststart', out]
    subprocess.run(args, check=True)
    return count, fps


def side_data(side):
    if not side:
        return None
    meta = side[1]
    data = {k: meta.get(k) for k in ('tapMs', 'costs', 'moving', 'rebuilt', 'phases', 'limitMs', 'frameMs')}
    # 手指按下的幀與位置（畫面寬高的比例），頁面在那幾格畫圈。
    data['responseMs'] = response_ms(meta)
    data['taps'] = meta.get('taps', [])
    # 舊的錄影沒有診斷要的欄位（before、laidOut…），不出診斷。
    data['diagnosis'] = diagnose(meta) if 'before' in meta else None
    return data


def parse_summary(path):
    """frame_budget_compare.sh 印的對照表：表上方的說明行與每個情境的那一列。

    回傳 {'notes': [...], 'header': [...], 'rows': [[情境, 格, …], …]}；沒有表時是 None。
    """
    if not path or not os.path.isfile(path):
        return None
    notes, rows = [], []
    with open(path, encoding='utf-8') as f:
        for line in f:
            line = line.rstrip('\n')
            if line.startswith('|'):
                cells = [c.strip() for c in line.strip('|').split('|')]
                if all(c and set(c) <= set('-') for c in cells):
                    continue
                rows.append(cells)
            elif line.strip():
                notes.append(line)
    if not rows:
        return None
    return {'notes': notes, 'header': rows[0], 'rows': rows[1:]}


# T3 的 html_preview、html_render 一頁最多 25MiB；留 1MiB 給版型與量測資料。
PAGE_BUDGET = 24 * 1024 * 1024


def _repeat_mean(text):
    try:
        values = [float(item.split('／')[-1]) for item in text.split('、')]
        return sum(values) / len(values)
    except ValueError:
        return None


def priority(scene, rows):
    """越大越先放影片：改前改後的單幀最多重建差越多、超過上限的幀數差越多越前面。"""
    row = rows.get(scene['label'])
    if not row:
        return 0
    score = 0
    for column, weight in ((4, 100), (1, 1)):
        if column >= len(row):
            continue
        before, _, after = row[column].partition(' → ')
        before, after = (_repeat_mean(v) for v in (before, after))
        if before is not None and after is not None:
            score += weight * abs(math.log((after + 1) / (before + 1)))
    return score


def drop_videos(scenes, table):
    """整頁超過 [PAGE_BUDGET] 時，照 [priority] 由低到高拿掉影片（數字與時間軸照留）。

    不降畫質：拿掉的段落要看時，只錄那幾段再做一頁。
    """
    rows = {row[0]: row for row in (table or {}).get('rows', [])}
    total = sum(len(s['video']) for s in scenes)
    for scene in sorted(scenes, key=lambda s: priority(s, rows)):
        if total <= PAGE_BUDGET:
            break
        total -= len(scene['video'])
        scene['video'] = None


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        sys.exit(2)
    base_dir, head_dir, out = sys.argv[1:4]
    summary = sys.argv[4] if len(sys.argv) > 4 else None
    pairs = pair(segments(base_dir), segments(head_dir))
    if not pairs:
        print('兩邊都沒有錄影', file=sys.stderr)
        sys.exit(1)
    table = parse_summary(summary)
    scenes = []
    with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(out))) as tmp:
        for n, (key, left, right) in enumerate(pairs):
            video = os.path.join(tmp, f'{n}.mp4')
            count, fps = encode(left, right, video)
            with open(video, 'rb') as f:
                data = base64.b64encode(f.read()).decode()
            scenes.append({
                'test': key[0], 'label': key[1] + (f'（第 {key[2]} 次）' if key[2] > 1 else ''),
                'count': count, 'fps': fps, 'video': 'data:video/mp4;base64,' + data,
                'base': side_data(left), 'head': side_data(right),
            })
    drop_videos(scenes, table)
    for scene in scenes:
        size = len(scene['video'] or '') * 3 / 4 / 1e6
        print(f"{scene['test']}／{scene['label']}：{scene['count']} 格，"
              + (f'影片 {size:.1f}MB' if scene['video'] else '沒放影片（頁面大小上限）'), file=sys.stderr)
    with open(TEMPLATE, encoding='utf-8') as f:
        page = f.read()
    page = page.replace('/*SCENES*/[]', json.dumps(scenes, ensure_ascii=False))
    page = page.replace('/*SUMMARY*/null', json.dumps(table, ensure_ascii=False))
    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        f.write(page)
    print(f'頁面：{out}（{os.path.getsize(out) / 1e6:.1f}MB）', file=sys.stderr)


if __name__ == '__main__':
    main()
