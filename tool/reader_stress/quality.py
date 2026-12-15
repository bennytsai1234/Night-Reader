"""用固定拖曳的原始畫面核對正文品質。需要 Pillow，搭配 quality.dart 使用。

python3 tool/reader_stress/quality.py <擷取目錄> [--reference <改前目錄>]
回傳 0 表示這條重播沒有異常，1 表示發現異常，2 表示證據不足。
"""
import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import sys

from PIL import Image, ImageChops


def checked(condition, reason):
    if not condition:
        raise ValueError(reason)


def snap(y):
    fraction, whole = math.modf(abs(y))
    rounded = int(whole) + int(fraction >= 0.5)
    return rounded if y >= 0 else -rounded


def frame_image(folder, index, background):
    frame = background.copy()
    with Image.open(folder / f'{index}.png') as source:
        checked(source.size == background.size, f'第 {index} 幀畫面尺寸錯誤')
        if source.mode == 'RGBA':
            frame.paste(source, mask=source)
        else:
            image = source.convert('RGBA')
            frame.paste(image, mask=image)
    return frame


def movement(before, after, dy):
    """比對兩幀內都應出現的像素。正向閱讀時，正文往上移。"""
    w, h = before.size
    checked(after.size == (w, h) and abs(dy) < h, '畫面尺寸變動或沒有重疊')
    top, bottom = max(0, -dy), h - max(0, dy)
    a = before.crop((0, top + dy, w, bottom + dy))
    b = after.crop((0, top, w, bottom))
    bounds = ImageChops.difference(a, b).getbbox()
    if bounds is None:
        return None

    # 只用可唯一識別的橫列估算實際位移，空白、重複的筆畫都不投票。
    def unique_rows(im):
        pixels = im.tobytes()
        stride = w * 3
        rows = {}
        for y in range(h):
            line = pixels[y*stride:(y+1)*stride]
            rows[line] = y if line not in rows else None
        return {line: y for line, y in rows.items() if y is not None}

    old = unique_rows(before)
    new = unique_rows(after)
    shifts = Counter(old[line] - new[line] for line in old.keys() & new.keys())
    actual, count = shifts.most_common(1)[0] if shifts else (None, 0)
    if count < 3:
        actual = None
    if actual is not None and actual != dy:
        if actual == 0:
            kind = '畫面停住'
        elif dy * actual < 0:
            kind = '違反手勢方向'
        elif dy == 0:
            kind = '停住時漂移'
        else:
            kind = '位移突跳'
    elif any(shift != dy and n >= 3 for shift, n in shifts.items()):
        kind = '局部錯位'
    else:
        kind = '筆畫或亮度變動'
    x0, y0, x1, y1 = bounds
    return dict(kind=kind, expected=dy, observed=actual,
                rect=[x0, y0+top, x1, y1+top])


def inspect_blocks(blocks, ink):
    """測試書只有實心文字段和章名。檢查整個可視區，含剛進入的新段落。"""
    errors = []
    edge = 0.0
    seen = set()
    for chapter, block, top, bottom in sorted(blocks, key=lambda b: b[2]):
        checked(math.isfinite(top) and math.isfinite(bottom) and bottom > top,
                '段落尺寸無效')
        if (chapter, block) in seen:
            errors.append(dict(kind='段落重複', block=[chapter, block]))
        seen.add((chapter, block))
        if top > edge + 0.01:
            errors.append(dict(kind='段落缺口', y=[edge, top]))
        if edge and top < edge - 0.01:
            errors.append(dict(kind='段落重疊', y=[top, edge]))
        if top >= 0 and bottom <= ink.height:
            area = (0, math.ceil(top), ink.width, math.floor(bottom))
            if not ink.crop(area).getbbox():
                errors.append(dict(kind='整段空白', block=[chapter, block]))
        edge = max(edge, bottom)
    if edge < ink.height - 0.01:
        errors.append(dict(kind='段落缺口', y=[edge, ink.height]))
    if not ink.getbbox():
        errors.append(dict(kind='整頁空白'))
    return errors


def replay(folder):
    meta = json.loads((folder / 'complete.json').read_text(encoding='utf-8'))
    records = (folder / 'frames.jsonl').read_text(encoding='utf-8').splitlines()
    checked(len(records) == meta['frames'] and len(records) > 2, '逐幀記錄不完整')
    checked(type(meta['dark']) is bool and type(meta['settled']) is bool, '缺少主題或停穩狀態')
    return meta, records


def compare(folder, reference):
    """固定手勢和顯示條件下，逐張核對原始像素（含透明度）。"""
    checked(folder.resolve() != reference.resolve(), '請使用兩次獨立擷取的畫面')
    meta, records = replay(folder)
    baseline, original = replay(reference)
    for key in ('frames', 'width', 'height', 'scale', 'dark'):
        checked(meta[key] == baseline[key], f'兩次重播條件不同：{key}')
    errors = []
    for index, (before, after) in enumerate(zip(original, records, strict=True)):
        first, second = json.loads(before), json.loads(after)
        checked(first['frame'] == second['frame'] == index and
                first['target'] == second['target'], f'第 {index} 幀手勢不同')
        old, new = reference / f'{index}.png', folder / f'{index}.png'
        with Image.open(old) as a, Image.open(new) as b:
            checked(a.size == b.size == (meta['width'], meta['height']),
                    f'第 {index} 幀畫面尺寸錯誤')
            if old.read_bytes() == new.read_bytes():
                a.verify()
                continue
            diff = ImageChops.difference(a.convert('RGBA'), b.convert('RGBA'))
            bounds = diff.getbbox(alpha_only=False)
            if bounds:
                errors.append(dict(frame=index, bounds=bounds))
    return dict(frames=len(records), errors=errors)


def inspect(folder):
    meta, records = replay(folder)
    width, height = meta['width'], meta['height']
    background = Image.new('RGB', (width, height), 'black' if meta['dark'] else 'white')
    previous = None
    last_y = 0
    samples = {}
    geometry = {}
    errors = []
    targets = []
    chapters = set()
    for index, raw in enumerate(records):
        record = json.loads(raw)
        checked(record['frame'] == index, f'第 {index} 幀缺漏或順序錯誤')
        target, position = record['target'], record['position']
        checked(math.isfinite(target) and math.isfinite(position), '位移無效')
        targets.append(target)
        frame = frame_image(folder, index, background)
        issues = inspect_blocks(record['blocks'], ImageChops.difference(frame, background))
        chapters.update(b[0] for b in record['blocks'])
        # 以手勢目標為獨立依據。半像素邊界兩側都合法，不以每步取整累加。
        if abs(target - position) > 0.001:
            issues.append(dict(kind='捲動未跟手', requested=target, position=position))
        # 手勢決定預期位移，實測繪製座標只用來還原段落間距與定位異常。
        painted = record.get('painted', position)
        checked(math.isfinite(painted), '繪製位置無效')
        y = snap(painted)
        if 'painted' in record and y != snap(target):
            issues.append(dict(kind='繪製偏離手勢', expected=snap(target), observed=y))
        if previous is not None:
            defect = movement(previous, frame, snap(target)-snap(targets[-2]))
            if defect:
                issues.append(defect)
            elif y != last_y and target == targets[-2]:
                issues.append(dict(kind='停住時漂移', expected=0, observed=y-last_y))
            elif (y-last_y) * (target-targets[-2]) < 0:
                issues.append(dict(kind='違反手勢方向', observed=y-last_y))
        digest = hashlib.sha256(frame.tobytes()).digest()
        # 手勢目標與實際捲動量分開。即使非常小的浮點差讓兩次取整不同，
        # 同一個目標也必須互相比對。記錄整頁平移和扣除位移後的內容差別。
        first, previous_y, reference = samples.setdefault(target, (index, y, digest))
        if reference != digest:
            if previous_y != y:
                base = frame_image(folder, first, background)
                shift = y - previous_y
                if abs(shift) < height and movement(base, frame, shift) is None:
                    issues.append(dict(kind='同目標整頁位移', reference=first, pixels=shift))
                else:
                    issues.append(dict(kind='同位置畫面不一致', reference=first))
            else:
                issues.append(dict(kind='同位置畫面不一致', reference=first))
        for chapter, block, top, bottom in record['blocks']:
            key = (chapter, block)
            old = geometry.setdefault(key, (top + y, bottom + y))
            if abs(old[0] - (top+y)) > 0.01 or abs(old[1] - (bottom+y)) > 0.01:
                issues.append(dict(kind='段落位置改變', block=list(key)))
        errors.extend(dict(frame=index, **issue) for issue in issues)
        previous, last_y = frame, y
    checked(max(targets) - targets[0] >= height * 2 and
            abs(targets[0] - targets[-1]) < 0.001, '缺少長捲或原路回捲')
    checked(min(Counter(targets).values()) > 1, '存在只取一次的手勢目標')
    checked(len(chapters) >= 3, '未跨過兩個章界')
    checked(len(meta['visible']) == 2 and all(isinstance(x, int) for x in meta['visible']),
            '缺少畫面上的閱讀位置')
    if meta['saved'] != meta['visible']:
        errors.append(dict(frame=len(records)-1, kind='保存位置與畫面不一致',
                           visible=meta['visible'], saved=meta['saved']))
    if not meta['settled']:
        errors.append(dict(frame=len(records)-1, kind='放手後未停穩'))
    return dict(frames=len(records), targets=len(samples), chapters=sorted(chapters),
                visible=meta['visible'], saved=meta['saved'],
                distance_px=max(targets)-min(targets), errors=errors,
                counts=dict(Counter(e['kind'] for e in errors)))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--reference', type=Path, help='只核對同條件兩次重播的原始畫面')
    args = parser.parse_args(argv)
    try:
        if args.reference:
            result = compare(args.folder, args.reference)
            print(json.dumps(result, ensure_ascii=False, indent=2))
            print(f"{result['frames']} 幀，{len(result['errors'])} 幀像素不同", file=sys.stderr)
            return int(bool(result['errors']))
        result = inspect(args.folder)
    except (ValueError, KeyError, TypeError, OSError, OverflowError) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    counts = '、'.join(f'{k} {n} 筆' for k, n in result['counts'].items())
    print(f"{result['frames']} 幀，{result['targets']} 個位置，{counts or '未發現異常'}",
          file=sys.stderr)
    return int(bool(result['errors']))


if __name__ == '__main__':
    sys.exit(main())
