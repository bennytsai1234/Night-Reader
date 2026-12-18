"""固定成本閱讀調查。0 通過、1 觀察以外的異常、2 證據不足。"""
import json
import math
from collections import Counter
from pathlib import Path
import sys

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))
from fling import book_edge
from quality import block_order, checked, compare_replays, frame_image, missing_blocks, movement, replay, snap, unique_rows, visible_keys


def common_shift(before, after):
    """文件原點會重設，改用同章同段的上緣。保留段落間相對位移。"""
    tops = {(c, b): y for c, b, y, _ in before}
    shifts = [y - tops[c, b] for c, b, y, _ in after if (c, b) in tops]
    checked(shifts, '兩次畫面沒有共同段落')
    return min(shifts), max(shifts)


def row_shifts(before, after):
    """補充 movement 的多數位移。只算兩圖中各出現一次、整列完全相同的筆畫。"""
    checked(before.size == after.size and before.mode == after.mode == 'RGB', '重開圖格式不符')

    old, new = unique_rows(before), unique_rows(after)
    shifts = Counter(new[row] - y for row, y in old.items() if row in new)
    return dict(sorted(shifts.items()))


def reopen_issues(case, before, saved, scale):
    checked({'anchorY', 'firstLine', 'paragraph', 'targetLine'} <= before.keys(),
            '缺少重開取樣指定行資訊')
    y = before['anchorY']
    block = next((b for b in before['blocks'] if b[2] <= y < b[3]), None)
    if not block or block[:2] != [3, 1]:
        return ['取樣未落在章 3 的第 1 段']
    offset = (y - block[2]) / scale
    top, bottom = before['firstLine']
    start, end = before['paragraph']
    low, high = before['targetLine']
    if not low <= offset < high:
        return ['取樣未落在指定行']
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
    checked(data['cost'] in (2, 20) and math.isfinite(scale) and scale > 0, '重開條件錯誤')
    background = Image.new('RGB', (data['width'], data['height']), 'white')
    result = {}
    for case in ['indent', 'body']:
        before = records[f'{case}-before']
        expected = frame_image(folder, f'{case}-before', background)
        saved = records[f'{case}-saved']
        issues = reopen_issues(case, before, saved, scale)
        checked(any(low != high for low, high in expected.getextrema()), '重開對照沒有可辨識的正文')
        count = len(unique_rows(expected))
        unchanged = {0: count} if count else {}
        items = {}
        for action in ['exit', 'scalar', 'full', 'again']:
            name = f'{case}-{action}'
            current = records[name]
            low, high = common_shift(before['blocks'], current['blocks'])
            image = frame_image(folder, name, background)
            defect = movement(expected, image, 0)
            if defect:
                issues.append(f'{action} 重開像素不同')
            # 繪製對齊已在段落座標裡。扣掉前後對齊量才是位置換算本身的差。
            delta = current['alignment'] - before['alignment']
            items[action] = dict(physical=[low, high],
                                 logical=[low/scale-delta, high/scale-delta],
                                 ink=defect and defect['observed'],
                                 rows_down=row_shifts(expected, image) if defect else unchanged,
                                 location=current['location'])
            del image

        for action, sample in items.items():
            if max(map(abs, sample['logical'])) > .5:
                issues.append(f'{action} 重開位置偏移')
            if any(sample['location'][k] != before['location'][k] for k in ('chapterIndex', 'charOffset')):
                issues.append(f'{action} 重開章字不同')
        result[case] = dict(anchor=saved, tops=before['tops'], issues=issues,
                            baseline=before['location'], samples=items)
    return result


def displacement(prev, row, best, chapters):
    """步長以手指為準，放手後另核對建好的絕對軌跡。"""
    phase = row['phase']
    step = row.get('step', row['target'] - prev['target'])
    if phase == 'drag':
        checked(abs(prev['finger'] - row['finger'] - step) < .001, '手勢記錄錯誤')
    if phase == 'land':
        return [] if row['commands'] == [True] * 3 and abs(row['position'] - row['target']) <= 1 else ['翻頁落點']
    moved = row['position'] - prev['position']
    if phase == 'page':
        return ['反向'] if moved < -.001 else []
    absolute = phase in ('release', 'fling', 'auto', 'pause')
    target = row['target'] if absolute else prev['position'] + step
    if step and book_edge(dict(row, target=target), best, chapters):
        return ['書界']
    if prev.get('waiting') and not row.get('waiting') and target > prev['extent'][1] and abs(
            row['position'] - prev['extent'][1]) < .001:
        return ['送達當拍']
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


def check_illustration(row, image):
    # 這本測試書的章名後是彩色 App 圖示。只看圖塊中央，避開留白與圓角。
    block = next((b for b in row['blocks'] if b[:2] == [0, 1]), None)
    checked(block is not None, '首拍缺少插圖段落')
    top, bottom = block[2:]
    center = (top + bottom) / 2
    radius = int(min(image.width, bottom - top) / 4)
    checked(radius > 0 and radius <= center <= image.height - radius, '插圖範圍無效')
    x, y = image.width // 2, int(center)
    crop = image.crop((x-radius, y-radius, x+radius, y+radius))
    chroma = crop.convert('HSV').getchannel('S').histogram()
    pixels = crop.width * crop.height
    checked(sum(chroma[32:]) > pixels / 2, '首拍沒有測試書的彩色插圖')
    # 圖示中央的亮、暗部各約兩成。純色占位圖即使飽和度高也不能通過。
    light = crop.convert('L').histogram()
    checked(min(sum(light[:80]), sum(light[181:])) >= pixels * .05, '插圖缺少明暗圖案')


def motion(folder, name):
    actual, ideal = folder / name, folder / (name + '-ideal')
    meta, rows = replay(actual)
    ref, stills = replay(ideal)
    checked(not meta['ideal'] and ref['ideal'] and ref['settled'] and not meta['dark']
            and meta['cost'] == ref['cost'] in (2, 20), '重播條件不符')
    comparison = compare_replays(actual, ideal, (meta, rows), (ref, stills),
                                 check_first=check_illustration if name == 'image' else None)
    different = {e['frame']: e['bounds'] for e in comparison['errors']}
    height = meta['height']
    background = Image.new('RGB', (meta['width'], height), 'white')
    events = []
    phases = Counter(r['phase'] for r in rows)
    if name == 'auto':
        checked(phases['pause'] > 0 and rows[0]['phase'] == rows[-1]['phase'] == 'auto',
                '缺少自動捲動、暫停或恢復')
    elif name == 'page':
        checked(phases['page'] and rows[-1]['phase'] == 'land', '缺少翻頁或落點')
    else:
        checked(phases['drag'] and phases['hold'] and phases['catch'], '手勢缺漏')
        if name == 'catch':
            checked(phases['catch'] == phases['release'] == 3 and phases['fling'] > 0, '缺少連甩接住')
        if name == 'reverse':
            checked(any(r.get('step', 0) < 0 for r in rows) and any(r.get('step', 0) > 0 for r in rows),
                    '沒有反向')
        if name == 'late':
            checked(any(r.get('waiting') for r in rows) and
                    rows[-1]['position'] > rows[0]['extent'][1], '沒有等到下一章並繼續捲動')
    for i, (row, best) in enumerate(zip(rows, stills, strict=True)):
        checked(abs(best['position'] - row['position']) < .001, f'{name} 第 {i} 幀位置不符')
        issues = displacement(rows[i-1], row, best, meta['chapters']) if i else []
        issues.extend(e['kind'] for e in block_order(row['blocks']))
        missing = visible_keys(best['blocks'], height) - visible_keys(row['blocks'], height)
        shift = None
        if i in different or missing:
            got, want = frame_image(actual, i, background), frame_image(ideal, best.get('image', i), background)
            missing = missing_blocks(row, best, got, want, background, missing)
            defect = movement(want, got, 0)
            shift = defect and defect['observed']
            if missing:
                issues.append('缺段')
            if i in different and not missing:
                issues.append('像素不同')
        if issues:
            events.append(dict(frame=i, phase=row['phase'], issues=issues, shift=shift,
                               missing=sorted(missing), bounds=different.get(i)))
    return dict(frames=len(rows), events=events,
                counts=dict(Counter(k for e in events for k in e['issues'])))


def change_events(name, rows, scale):
    checked(type(scale) in (int, float) and math.isfinite(scale) and scale > 0 and
            all(r.get('scale') == scale for r in rows), '缺少有效且一致的倍率')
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
        checked(all(type(r.get('color')) is int and 0 <= r['color'] <= 0xffffffff
                    for r in rows), '缺少切色記錄')
        if first['color'] == last['color']:
            issues.append([last['tick'], '顏色未變'])
        for row in rows[1:]:
            if row['color'] != last['color']:
                issues.append([row['tick'], '切色後字色改變'])
            if row['generation'] != first['generation']:
                issues.append([row['tick'], '切色觸發重排'])
    else:
        if 'covered' not in [r['cover'] for r in rows]:
            issues.append([first['tick'], '未蓋滿'])
        for row in rows:
            if row['cover'] == 'fade' and row['position'] != first['position']:
                issues.append([row['tick'], '蓋紙時移動'])
        if name == 'jump' and last['location'][:2] != [11, 0]:
            issues.append([last['tick'], '跳錯章'])
        if name == 'font' and (last['font'] != 24 or first['font'] == last['font']):
            issues.append([last['tick'], '字級未切換'])
        if name == 'resize':
            checked(all(r.get('height') and r.get('width') for r in (first, last)), '缺少尺寸記錄')
            if (last['width'], last['height']) != (320, 544) or first['width'] == last['width']:
                issues.append([last['tick'], '尺寸未切換'])
        if name != 'jump' and last['location'] != first['location']:
            issues.append([last['tick'], '重排時位置改變'])
    return issues


def matches_ink(image, argb):
    # 透明邊緣轉成 PNG 時會取整。以同一透明度重建應有的預乘色值，比較真正畫出的墨色。
    alpha = image.getchannel('A')
    expected = Image.new('RGBA', image.size, ((argb >> 16) & 255, (argb >> 8) & 255, argb & 255))
    expected.putalpha(alpha)
    return ImageChops.difference(image.convert('RGBa'), expected.convert('RGBa')).getbbox(alpha_only=False) is None


def image_delta(directory, a, b, expected_color=None):
    with Image.open(directory / f'{a}.png') as x, Image.open(directory / f'{b}.png') as y:
        checked(x.size == y.size, '畫面尺寸不同')
        # 分帶處理，避免為整頁同時保留預乘色、差異圖和多張遮罩。
        identical = same_ink = True
        visible = False
        alpha = 0
        for top in range(0, x.height, 128):
            box = (0, top, x.width, min(top + 128, x.height))
            left, right = (im.crop(box).convert('RGBA') for im in (x, y))
            delta = ImageChops.difference(left, right)
            if expected_color is not None:
                visible |= left.getchannel('A').getbbox() is not None
                same_ink &= matches_ink(left, expected_color)
            if delta.getbbox(alpha_only=False) is None:
                continue
            identical = False
            alpha = max(alpha, delta.getchannel('A').getextrema()[1])
            if same_ink and expected_color is not None:
                same_ink = matches_ink(right, expected_color)
            same_ink = same_ink and same_strokes(left, right, delta)
        if expected_color is not None and not visible:
            same_ink = False
        return None if identical and same_ink else dict(alpha=alpha, same_ink=same_ink)


def same_strokes(x, y, delta):
    # 只容許半透明邊緣的濃淡差，實心筆畫不能變成半透明。
    masks = [im.getchannel('A').point(lambda n: 255 if n == 255 else int(n > 0))
             for im in (x, y)]
    # 透明度相同的可見像素不能變色，否則相同範圍的錯色會被當成濃淡差。
    same_alpha = delta.getchannel('A').point(lambda n: 0 if n else 255)
    visible = ImageChops.multiply(masks[0].point(lambda n: 255 if n else 0), same_alpha)
    changed = ImageChops.multiply(delta.convert('RGB'), visible.convert('RGB'))
    return changed.getbbox() is None and ImageChops.difference(*masks).getbbox() is None


def change(folder, name):
    directory = folder / name
    rows = json.loads((directory / 'change.json').read_text(encoding='utf-8'))
    if name == 'style':
        reference = rows.pop()
        checked(reference['phase'] == 'reference', '缺少切色對照')
    # 每次 pump 遞增 tick。結尾與停穩重拍沿用最後一拍的編號。
    samples = rows[1:-2]
    checked(samples and rows[-2]['phase'] == 'end' and rows[-1]['phase'] == 'still'
            and all(type(r['tick']) is int for r in rows)
            and all(r['phase'] in ('during', 'first') and r['tick'] == rows[0]['tick'] + i
                    for i, r in enumerate(samples, 1))
            and rows[-1]['tick'] == rows[-2]['tick'] == samples[-1]['tick']
            and sum(r['phase'] == 'first' for r in samples) == 1, '變更取樣缺漏或重複')
    first = next(r for r in samples if r['phase'] == 'first')
    if name == 'style':
        checked(samples[0] is first, '缺少切色首拍取樣')
        checked(abs(reference['position'] - first['position']) < .001, '切色對照不同位置')
    before, last = rows[0], rows[-1]
    issues = change_events(name, rows, before['scale'])
    # 掀紙首拍仍是整張紙。記錄它的段落位置，僅在相同顯示狀態下判定像素。
    target = reference if name == 'style' else last
    shift = common_shift(first['blocks'], target['blocks'])
    if image_delta(directory, 'end', 'still'):
        issues.append(['end', '停穩後像素不同'])
    color = None
    if name == 'style':
        checked(reference.get('scale') == before['scale'], '切色對照倍率不符')
        checked(reference.get('color') == last['color'], '切色對照顏色不符')
        color = image_delta(directory, 'first', 'reference', last['color'])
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


def failures(report):
    failed = []
    for name, case in report['reopen'].items():
        if case['issues']:
            failed.append(name)
    for name, case in report['changes'].items():
        if any(issue != '切色首拍像素不同' or not case['color']['same_ink']
               for _, issue in case['issues']):
            failed.append(name)
    for name, case in report['motion'].items():
        for event in case['events']:
            # 正文送達當拍尚未擴大範圍，既有設計沒有承諾這一拍補捲。
            if set(event['issues']) - {'待正文', '書界', '送達當拍'}:
                failed.append(name)
                break
    return failed


if __name__ == '__main__':
    try:
        report = inspect(Path(sys.argv[1]))
        report['failed'] = failures(report)
    except (ValueError, KeyError, TypeError, OSError, IndexError, StopIteration) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        sys.exit(2)
    print(json.dumps(report, ensure_ascii=False, indent=2))
    sys.exit(int(bool(report['failed'])))
