"""模擬器上幾輪錄下來的卡一下合併成一份（ADR 0096）。

同一個場景、同一次手指按下之後差不到 80ms 的算同一處；只算主執行緒造成的：晚到的那一幀、
前面排隊三幀的主執行緒，或同一段主執行緒上幀以外的工作有一件超過一拍。至少兩輪都出現的才算，
只出現一輪的列為偶發。只對得到繪製的列在另一區，留到手機上看（模擬器的繪製用電腦的顯示卡）。

用法：python tool/phone_trace/emu_report.py 追蹤資料夾 [JSON 輸出]
追蹤檔名照 emulator_round.sh：scene-場景-輪次.pftrace。
"""
import glob
import json
import os
import re
import sys

from hitches import find
from trace_common import BEAT_MS, Trace

folder = sys.argv[1]
runs = {}
for path in sorted(glob.glob(os.path.join(folder, 'scene-*-*.pftrace'))):
    m = re.match(r'scene-(.+)-(\d+)\.pftrace$', os.path.basename(path))
    if m:
        runs.setdefault(m.group(1), []).append((int(m.group(2)), path))

report = []
for name, items in sorted(runs.items()):
    seen = []  # 每一處：{key, rounds, hits}
    for rnd, path in sorted(items):
        t = Trace(path)
        inputs, found, _, _ = find(t)
        downs = [t.ms(i.ts) for i in inputs if 'ACTION_DOWN' in i.name]
        for h in found:
            k = sum(1 for d in downs if d <= h.at)
            off = h.at - (downs[k - 1] if k else 0)
            main = max(h.this_ui, h.ui, h.other) > BEAT_MS
            spot = next((s for s in seen if s['touch'] == k and abs(s['offset'] - off) < 80), None)
            if spot is None:
                spot = {'touch': k, 'offset': off, 'rounds': set(), 'hits': []}
                seen.append(spot)
            spot['rounds'].add(rnd)
            spot['hits'].append({'round': rnd, 'at': round(h.at), 'extra': h.extra, 'gap': round(h.gap, 1),
                                 'this_ui': round(h.this_ui, 1), 'ui': round(h.ui, 1), 'ra': round(h.ra, 1),
                                 'other': round(h.other, 1), 'main': main, 'notes': h.notes})
    for s in sorted(seen, key=lambda s: (s['touch'], s['offset'])):
        hits = s['hits']
        main_runs = {h['round'] for h in hits if h['main']}
        kind = ('主執行緒' if len(main_runs) >= 2 else
                '偶發' if main_runs else '只有繪製')
        report.append({'scene': name, 'touch': s['touch'], 'offset': round(s['offset']),
                       'rounds': sorted(s['rounds']), 'of': len(items), 'kind': kind,
                       'extra': max(h['extra'] for h in hits), 'hits': hits})

order = {'主執行緒': 0, '偶發': 1, '只有繪製': 2}
report.sort(key=lambda r: (order[r['kind']], -r['extra'], r['scene'], r['offset']))
for kind in order:
    rows = [r for r in report if r['kind'] == kind]
    print(f'== {kind}：{len(rows)} 處')
    for r in rows:
        worst = max(r['hits'], key=lambda h: h['gap'])
        print(f"  {r['scene']:<17} 第{r['touch']}下後 {r['offset']:5d}ms  {len(r['rounds'])}/{r['of']} 輪  "
              f"多停 {r['extra']} 拍  最長間隔 {worst['gap']}  這幀主 {worst['this_ui']}  前三幀主 {worst['ui']}  "
              f"繪 {worst['ra']}  其他 {worst['other']}  {'; '.join(worst['notes'])[:90]}")
if len(sys.argv) > 2:
    with open(sys.argv[2], 'w') as f:
        json.dump(report, f, ensure_ascii=False, indent=1)
