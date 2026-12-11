"""設計語言盤點：讀拍畫面時輸出的元件數據（每張截圖旁的 .json），對規範量一次。

    python -I check_rules.py <shots 資料夾> <輸出 .json>

只用數據判斷，不看圖。規則與依據：
- tap44：可點範圍（語意樹）短邊小於 44（docs/design/components.md：觸控範圍 44、列高至少 44）
- type：字級與字重的組合不在 AppTextStyles 字階表裡（docs/design/appearance.md「App 介面字階」）
- small_outside：11 號以下的字不在任何卡片底色裡（ADR 0076 卡片外不放小字）
- radius：圓角不在 AppRadius 各階與分組卡片的值裡
- border：畫了框線的底色或裁切（「卡片與玻璃不畫框線」，否決過的方向）
- header：頁首標題不是 18、w600、置中（ADR 0011）
- icon：圖示大小分佈（沒有集中設定，列出各值）
- colors：文字與底色用了哪些顏色（看色彩層次）
"""
import json
import os
import sys
from collections import Counter, defaultdict

TYPE_SCALE = {
    (88, 700), (64, 700), (44, 700), (32, 700),
    (24, 600), (20, 600), (17, 600), (18, 700), (18, 600),
    (20, 400), (17, 400), (15, 400), (13, 400), (11, 400),
    (15, 500), (13, 500), (11, 500), (12, 400), (10, 400),
}
RADII = {4, 6, 7, 10, 14, 20}
READER_PREFIX = ('r', 'c05', 'c06', 'c07', 'c10', 'c12')


def inside(a, b, slack=0.5):
    ax, ay, aw, ah = a
    bx, by, bw, bh = b
    return ax >= bx - slack and ay >= by - slack and ax + aw <= bx + bw + slack and ay + ah <= by + bh + slack


def main(folder, out):
    findings = defaultdict(list)
    stats = {'icon': Counter(), 'type': Counter(), 'radius': Counter(),
             'text_color': Counter(), 'box_color': Counter()}
    files = sorted(f for f in os.listdir(folder) if f.endswith('.json'))
    for i, f in enumerate(files, 1):
        print(f'[{i}/{len(files)}] {f}', flush=True)
        d = json.load(open(os.path.join(folder, f), encoding='utf-8'))
        meta, nodes = d['meta'], d['nodes']
        scene = meta['scenario']
        width = meta['size'][0]
        top = meta['padding']['top']
        is_reader = scene.startswith(READER_PREFIX)
        cards = [n['rect'] for n in nodes if n['kind'] in ('box', 'material') and n.get('color')
                 and n['rect'][2] < width - 1 and not n['color'].startswith('#00')]
        for n in nodes:
            k, r = n['kind'], n['rect']
            src = n.get('src') or '/'.join(n.get('via', [])[:3])
            c = n.get('clip')
            if c is not None:
                vw = min(r[0] + r[2], c[0] + c[2]) - max(r[0], c[0])
                vh = min(r[1] + r[3], c[1] + c[3]) - max(r[1], c[1])
                if vw <= 1 or vh <= 1:
                    continue
            if n.get('opacity') == 0:
                continue
            if k == 'tappable':
                short = min(r[2], r[3])
                if short < 44 - 0.5:
                    findings['tap44'].append({'scene': scene, 'label': n.get('label', ''), 'size': [round(r[2], 1), round(r[3], 1)], 'src': src})
            elif k == 'text':
                fs, fw = n.get('fontSize'), n.get('fontWeight')
                if fs is None:
                    continue
                key = (round(fs), fw or 400)
                stats['type'][key] += 1
                stats['text_color'][n.get('color')] += 1
                if not is_reader and key not in TYPE_SCALE:
                    findings['type'].append({'scene': scene, 'text': n.get('text', '')[:20], 'fontSize': fs, 'fontWeight': fw, 'src': src})
                if not is_reader and fs <= 11 and not any(inside(r, c) for c in cards):
                    findings['small_outside'].append({'scene': scene, 'text': n.get('text', '')[:20], 'fontSize': fs, 'rect': r, 'src': src})
                if r[1] < top + 58 and r[1] > top - 2 and fs >= 16 and n.get('fontFamily') != 'MaterialIcons':
                    cx = r[0] + r[2] / 2
                    if round(fs) != 18 or fw != 600 or abs(cx - width / 2) > 2:
                        findings['header'].append({'scene': scene, 'text': n.get('text', '')[:20], 'fontSize': fs, 'fontWeight': fw, 'centerOffset': round(cx - width / 2, 1), 'src': src})
            elif k == 'icon':
                stats['icon'][n.get('size')] += 1
            elif k in ('box', 'clip', 'material'):
                rad = n.get('radius')
                if isinstance(rad, list):
                    rad = max(rad) if rad else None
                if isinstance(rad, (int, float)) and rad > 0:
                    rr = round(rad, 1)
                    stats['radius'][rr] += 1
                    if rr not in RADII and rr < 900 and abs(rr - min(r[2], r[3]) / 2) > 0.6:
                        findings['radius'].append({'scene': scene, 'radius': rr, 'size': [round(r[2], 1), round(r[3], 1)], 'src': src})
                if n.get('border'):
                    findings['border'].append({'scene': scene, 'border': n['border'], 'size': [round(r[2], 1), round(r[3], 1)], 'src': src})
                if k == 'box' and n.get('color'):
                    stats['box_color'][n['color']] += 1
    # 同一個程式位置只留一筆代表，附出現的畫面
    grouped = {}
    for rule, items in findings.items():
        by = defaultdict(list)
        for it in items:
            sig = (it['src'], json.dumps({k: v for k, v in it.items() if k not in ('scene', 'rect', 'text', 'label', 'centerOffset')}, sort_keys=True))
            by[sig].append(it)
        grouped[rule] = [dict(v[0], scenes=sorted({x['scene'] for x in v}), count=len(v)) for v in by.values()]
        grouped[rule].sort(key=lambda x: -x['count'])
    result = {
        'files': len(files),
        'findings': grouped,
        'stats': {k: sorted(([str(a), b] for a, b in c.items()), key=lambda x: -x[1]) for k, c in stats.items()},
    }
    json.dump(result, open(out, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    for rule, items in grouped.items():
        print(f'{rule}: {len(items)} 處（{sum(x["count"] for x in items)} 次）')


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
