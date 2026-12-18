"""固定成本閱讀調查。結束碼只表示證據是否完整，發現留在 JSON。"""
import json
from collections import Counter
from pathlib import Path
import sys

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fling import book_edge
from quality import checked, compare, frame_image, missing_blocks, movement, replay, snap, visible_keys


def common_shift(before, after):
    """文件原點會重設，改用同章同段的上緣。保留段落間相對位移。"""
    tops = {(c, b): y for c, b, y, _ in before}
    shifts = [y - tops[c, b] for c, b, y, _ in after if (c, b) in tops]
    checked(shifts, '兩次畫面沒有共同段落')
    return min(shifts), max(shifts)


def row_shifts(before, after):
    """補充 movement 的多數位移。只算兩圖中各出現一次、整列完全相同的筆畫。"""
    checked(before.size == after.size and before.mode == after.mode == 'RGB', '重開圖格式不符')

    def unique(image):
        data = image.tobytes()
        stride = image.width * 3
        rows = [data[i:i + stride] for i in range(0, len(data), stride)]
        counts = Counter(rows)
        return {row: y for y, row in enumerate(rows) if counts[row] == 1}

    old, new = unique(before), unique(after)
    shifts = Counter(new[row] - y for row, y in old.items() if row in new)
    return dict(sorted(shifts.items()))


def reopen_issues(case, before, saved, scale):
    # 舊記錄沒有行界，仍可重算位移，但不能證明取樣正確。
    if not {'anchorY', 'firstLine', 'paragraph'} <= before.keys():
        return ['缺少重開取樣行資訊']
    y = before['anchorY']
    block = next((b for b in before['blocks'] if b[2] <= y < b[3]), None)
    if not block or block[:2] != [3, 1]:
        return ['取樣未落在章 3 的第 1 段']
    offset = (y - block[2]) / scale
    top, bottom = before['firstLine']
    start, end = before['paragraph']
    locations = (before['location'], saved)
    if case == 'indent':
        if not top <= offset < bottom or any(
                loc['chapterIndex'] != 3 or loc['charOffset'] != start for loc in locations):
            return ['段首取樣未落在縮排行']
    elif offset < bottom or any(
            loc['chapterIndex'] != 3 or not start < loc['charOffset'] < end for loc in locations):
        return ['段中取樣未落在同段第一行以下']
    return []


def reopen(folder):
    data = json.loads((folder / 'reopen.json').read_text(encoding='utf-8'))
    scale, records = data['scale'], data['samples']
    checked(data['cost'] in (2, 20) and scale == 2.625, '重開條件錯誤')
    background = Image.new('RGB', (1050, 1575), 'white')
    result = {}
    for case in ['indent', 'body']:
        before = records[f'{case}-before']
        expected = frame_image(folder, f'{case}-before', background)
        items = {}
        for action in ['exit', 'scalar', 'full', 'again']:
            name = f'{case}-{action}'
            current = records[name]
            low, high = common_shift(before['blocks'], current['blocks'])
            image = frame_image(folder, name, background)
            defect = movement(expected, image, 0)
            # 繪製對齊已在段落座標裡。扣掉前後對齊量才是位置換算本身的差。
            delta = current['alignment'] - before['alignment']
            items[action] = dict(physical=[low, high],
                                 logical=[low/scale-delta, high/scale-delta],
                                 ink=defect and defect['observed'],
                                 rows_down=row_shifts(expected, image),
                                 location=current['location'])
        saved = records[f'{case}-saved']
        result[case] = dict(anchor=saved, tops=before['tops'],
                            issues=reopen_issues(case, before, saved, scale),
                            baseline=before['location'], samples=items)
    return result


def displacement(prev, row, best, chapters):
    """步長以手指為準，放手後另核對建好的絕對軌跡。"""
    phase = row['phase']
    step = row.get('step', row['target'] - prev['target'])
    if phase == 'drag':
        checked(abs(prev['finger'] - row['finger'] - step) < .001, '手勢記錄錯誤')
    if phase == 'land':
        return [] if all(row['commands']) and abs(row['position'] - row['target']) <= 1 else ['翻頁落點']
    moved = row['position'] - prev['position']
    if phase == 'page':
        return ['反向'] if moved < -.001 else []
    absolute = phase in ('release', 'fling', 'auto', 'pause')
    target = row['target'] if absolute else prev['position'] + step
    if step and book_edge(dict(row, target=target), best, chapters):
        return ['書界']
    if row.get('waiting') and target > prev['extent'][1] and abs(
            row['position'] - prev['extent'][1]) < .001:
        return ['待正文']
    if phase in ('release', 'fling') and not row['scrolling']:
        return ['慣性截斷']
    if step == 0 and abs(moved) > 1e-6:
        return ['位置修正']
    if abs(moved - step) > 1 or abs(target - row['position']) > 1 or abs(
            snap(row['painted']) - snap(target)) > 1:
        if abs(moved) < .001:
            return ['停住']
        return ['少走' if abs(moved) < abs(step) else '跳段']
    return []


def motion(folder, name):
    actual, ideal = folder / name, folder / (name + '-ideal')
    meta, records = replay(actual)
    ref, stills = replay(ideal)
    checked(not meta['ideal'] and ref['ideal'] and ref['settled'] and not meta['dark']
            and meta['cost'] == ref['cost'] in (2, 20), '重播條件不符')
    different = {e['frame']: e['bounds'] for e in compare(actual, ideal)['errors']}
    height = meta['height']
    background = Image.new('RGB', (meta['width'], height), 'white')
    events = []
    rows = list(map(json.loads, records))
    for i, (row, raw) in enumerate(zip(rows, stills, strict=True)):
        best = json.loads(raw)
        checked(abs(best['position'] - row['position']) < .001, f'{name} 第 {i} 幀位置不符')
        issues = displacement(rows[i-1], row, best, meta['chapters']) if i else []
        missing = visible_keys(best['blocks'], height) - visible_keys(row['blocks'], height)
        shift = None
        if i in different:
            got, want = frame_image(actual, i, background), frame_image(ideal, i, background)
            missing = missing_blocks(row, best, got, want, background, missing)
            defect = movement(want, got, 0)
            shift = defect and defect['observed']
            issues.append('缺段' if missing else '像素不同')
        elif missing:
            issues.append('段落清單不同但同圖')
        if issues:
            events.append(dict(frame=i, phase=row['phase'], issues=issues, shift=shift,
                               missing=sorted(missing), bounds=different.get(i)))
    return dict(frames=len(rows), events=events,
                counts=dict(Counter(k for e in events for k in e['issues'])))


def change_events(name, rows, scale):
    first, last = rows[0], rows[-1]
    checked(first['phase'] == 'before' and first['scrolling'] and last['phase'] == 'still',
            '缺少慣性起點或停穩記錄')
    issues = []
    if name == 'style':
        for row in rows:
            if abs(row['position'] - row['target']) * scale > 1:
                issues.append([row['tick'], '切色偏離慣性'])
            if not row['scrolling'] and not row['done']:
                issues.append([row['tick'], '慣性截斷'])
        if first['generation'] != last['generation']:
            issues.append([last['tick'], '切色觸發重排'])
    else:
        if 'covered' not in [r['cover'] for r in rows]:
            issues.append([first['tick'], '未蓋滿'])
        for row in rows:
            if row['cover'] == 'fade' and row['position'] != first['position']:
                issues.append([row['tick'], '蓋紙時移動'])
        if name == 'jump' and last['location'][:2] != [11, 0]:
            issues.append([last['tick'], '跳錯章'])
        if name != 'jump' and last['location'] != first['location']:
            issues.append([last['tick'], '重排時位置改變'])
    return issues


def image_delta(directory, a, b):
    with Image.open(directory / f'{a}.png') as x, Image.open(directory / f'{b}.png') as y:
        checked(x.size == y.size, '畫面尺寸不同')
        x, y = x.convert('RGBA'), y.convert('RGBA')
        delta = ImageChops.difference(x, y)
        if delta.getbbox(alpha_only=False) is None:
            return None
        masks = [im.getchannel('A').point(lambda n: 255 if n else 0) for im in (x, y)]
        return dict(alpha=delta.getchannel('A').getextrema()[1],
                    same_ink=ImageChops.difference(*masks).getbbox() is None)


def change(folder, name):
    directory = folder / name
    rows = json.loads((directory / 'change.json').read_text(encoding='utf-8'))
    first = next(r for r in rows if r['phase'] == 'first')
    if name == 'style':
        reference = rows.pop()
        checked(abs(reference['position'] - first['position']) < .001, '切色對照不同位置')
    before, last = rows[0], rows[-1]
    issues = change_events(name, rows, 2.625)
    # 掀紙首拍仍是整張紙。記錄它的段落位置，僅在相同顯示狀態下判定像素。
    target = reference if name == 'style' else last
    shift = common_shift(first['blocks'], target['blocks'])
    if image_delta(directory, 'end', 'still'):
        issues.append(['end', '停穩後像素不同'])
    color = image_delta(directory, 'first', 'reference') if name == 'style' else None
    if color:
        issues.append(['first', '切色首拍像素不同'])
    return dict(frames=len(rows), before=before['location'], after=last['location'],
                cover=dict(Counter(r['cover'] for r in rows)), issues=issues,
                font=last['font'], width=last['width'], shift=shift, color=color)


def inspect(folder):
    names = ('catch', 'reverse', 'late', 'long', 'short', 'auto', 'page', 'image')
    return dict(reopen=reopen(folder),
                changes={k: change(folder, k) for k in ('jump', 'font', 'style', 'resize')},
                motion={name: motion(folder, name) for name in names})


if __name__ == '__main__':
    print(json.dumps(inspect(Path(sys.argv[1])), ensure_ascii=False, indent=2))
