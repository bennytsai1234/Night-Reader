"""用固定拖曳的原始畫面核對正文品質。需要 Pillow，搭配 quality.dart 使用。

python3 tool/reader_stress/quality.py <擷取目錄> [--reference <另一次擷取>]
python3 tool/reader_stress/quality.py <擷取目錄> --ideal <理想畫面目錄> [--before <改前結果>]
回傳 0 表示這條重播沒有異常，1 表示發現異常，2 表示證據不足。
--ideal 逐步對照同一捲動位置停穩、排好的畫面；--before 再套「不可比改前差」的過關規則。
"""
import argparse
from collections import Counter
import hashlib
from io import BytesIO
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
    # 同 RenderReaderPixelAlignment.alignedPhysicalOffset，吸收累加的浮點誤差。
    tolerance = 1e-10 + abs(y) * sys.float_info.epsilon
    rounded = int(whole) + int(fraction >= 0.5 or (fraction > 0 and abs(fraction - .5) <= tolerance))
    return rounded if y >= 0 else -rounded


def frame_image(folder, index, background):
    with Image.open(folder / f'{index}.png') as source:
        return composite(source, background, index)


def composite(source, background, index):
    checked(source.size == background.size, f'第 {index} 幀畫面尺寸錯誤')
    frame = background.copy()
    image = source if source.mode == 'RGBA' else source.convert('RGBA')
    frame.paste(image, mask=image)
    return frame


def unique_rows(image):
    """只取能唯一識別的橫列，空白、重複的筆畫不投票。"""
    pixels = image.tobytes()
    stride = image.width * 3
    rows = {}
    for y in range(image.height):
        line = pixels[y*stride:(y+1)*stride]
        rows[line] = y if line not in rows else None
    return {line: y for line, y in rows.items() if y is not None}


def movement(before, after, dy):
    """比對兩幀內都應出現的像素。正向閱讀時，正文往上移。"""
    w, h = before.size
    checked(after.size == (w, h) and abs(dy) < h, '畫面尺寸變動或沒有重疊')
    top, bottom = max(0, -dy), h - max(0, dy)
    a = before.crop((0, top + dy, w, bottom + dy)) if dy else before
    b = after.crop((0, top, w, bottom)) if dy else after
    bounds = ImageChops.difference(a, b).getbbox()
    if bounds is None:
        return None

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


def block_order(blocks):
    errors = []
    previous = None
    seen = set()
    for chapter, block, top, bottom in sorted(blocks, key=lambda b: b[2]):
        checked(type(chapter) is int and chapter >= 0 and type(block) is int and block >= 0
                and math.isfinite(top) and math.isfinite(bottom) and bottom > top, '段落資料無效')
        key = chapter, block
        if key in seen:
            errors.append(dict(kind='段落重複', block=list(key)))
        elif previous is not None:
            c, b = previous
            if key not in ((c, b+1), (c+1, 0)):
                errors.append(dict(kind='段落順序錯誤', block=list(key)))
        seen.add(key)
        previous = key
    return errors


def inspect_blocks(blocks, ink):
    """測試書只有實心文字段和章名。檢查整個可視區，含剛進入的新段落。"""
    errors = block_order(blocks)
    edge = 0.0
    for chapter, block, top, bottom in sorted(blocks, key=lambda b: b[2]):
        # 貼住視窗邊界時，連一整列像素都放不下的留白不算漏段。
        if top > edge + 0.01 and (edge > 0 or top >= 1):
            errors.append(dict(kind='段落缺口', y=[edge, top]))
        if edge and top < edge - 0.01:
            errors.append(dict(kind='段落重疊', y=[top, edge]))
        if top >= 0 and bottom <= ink.height:
            area = (0, math.ceil(top), ink.width, math.floor(bottom))
            if not ink.crop(area).getbbox():
                errors.append(dict(kind='整段空白', block=[chapter, block]))
        edge = max(edge, bottom)
    if edge <= ink.height - 1:
        errors.append(dict(kind='段落缺口', y=[edge, ink.height]))
    if not ink.getbbox():
        errors.append(dict(kind='整頁空白'))
    return errors


def replay(folder):
    meta = json.loads((folder / 'complete.json').read_text(encoding='utf-8'))
    with (folder / 'frames.jsonl').open(encoding='utf-8') as source:
        records = [json.loads(line) for line in source]
    checked(len(records) == meta['frames'] and len(records) > 2, '逐幀記錄不完整')
    checked(type(meta['dark']) is bool and type(meta['settled']) is bool, '缺少主題或停穩狀態')
    for index, row in enumerate(records):
        if 'image' not in row:
            continue
        # 只准理想輪引用上一筆的原圖。實際輪就算座標不動，也要能抓到單幀閃動。
        previous = records[index-1]
        image = row['image']
        checked(meta.get('ideal') is True and index > 0 and type(image) is int
                and image == previous.get('image', index-1)
                and type(row.get('tick')) is int and row['tick'] >= 0
                and type(previous.get('tick')) is int
                and all(key in row and key in previous and row[key] == previous[key]
                        for key in ('tick', 'position', 'painted', 'extent', 'location', 'blocks'))
                and not (folder / f'{index}.png').exists(),
                f'第 {index} 幀理想畫面引用不符')
    return meta, records


def check_reference(row, image, background):
    checked(row['blocks'], f"第 {row['frame']} 幀理想輪沒有段落")
    errors = inspect_blocks(row['blocks'], ImageChops.difference(image, background))
    checked(not errors, f"第 {row['frame']} 幀理想輪無效 {errors}")


def check_environment(meta, other):
    fingerprint = meta.get('environment')
    checked(isinstance(fingerprint, str) and fingerprint.strip() and
            fingerprint == other.get('environment'), '兩次重播的字型或環境不同或缺失')


def compare(folder, reference):
    """固定手勢和顯示條件下，逐張核對原始像素（含透明度）。"""
    return compare_replays(folder, reference, replay(folder), replay(reference))


def compare_replays(folder, reference, actual, ideal, *, check_first=None):
    checked(folder.resolve() != reference.resolve(), '請使用兩次獨立擷取的畫面')
    meta, records = actual
    baseline, original = ideal
    check_environment(meta, baseline)
    background = Image.new('RGB', (meta['width'], meta['height']), 'black' if meta['dark'] else 'white')
    for key in ('frames', 'width', 'height', 'scale', 'dark'):
        checked(meta[key] == baseline[key], f'兩次重播條件不同：{key}')
    errors = []
    for index, (first, second) in enumerate(zip(original, records, strict=True)):
        checked(first['frame'] == second['frame'] == index and
                first['target'] == second['target'], f'第 {index} 幀手勢不同')
        if not baseline.get('ideal'):
            checked(not block_order(first['blocks']) and not block_order(second['blocks']),
                    f'第 {index} 幀段落順序無效')
        # replay 已核對連續引用的排版與時間，只有理想輪可以沿用上一筆。
        if 'image' not in first:
            old = (reference / f'{index}.png').read_bytes()
        if 'image' not in second:
            new = (folder / f'{index}.png').read_bytes()
        with Image.open(BytesIO(old)) as a, Image.open(BytesIO(new)) as b:
            checked(a.size == b.size == (meta['width'], meta['height']),
                    f'第 {index} 幀畫面尺寸錯誤')
            if baseline.get('ideal') and 'image' not in first:
                image = composite(a, background, index)
                check_reference(first, image, background)
                if index == 0 and check_first is not None:
                    check_first(first, image)
                    if old != new or first['blocks'] != second['blocks']:
                        check_first(second, image if old == new else composite(b, background, index))
                del image
            if old == new:
                # verify 只核對檔案結構和校驗碼。理想輪已讀過像素，其餘至少解碼一次。
                if not baseline.get('ideal'):
                    a.load()
                b.verify()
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
    for index, record in enumerate(records):
        checked(record['frame'] == index, f'第 {index} 幀缺漏或順序錯誤')
        target, position = record['target'], record['position']
        checked(math.isfinite(target) and math.isfinite(position), '位移無效')
        targets.append(target)
        frame = frame_image(folder, record.get('image', index), background)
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
        step = snap(target) - snap(targets[-2]) if previous is not None else 0
        # 超出一個畫面的急捲沒有重疊可比，改由 --ideal 對照理想畫面。
        if previous is not None and abs(step) < height:
            defect = movement(previous, frame, step)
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
                base = frame_image(folder, records[first].get('image', first), background)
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


def visible_keys(blocks, height):
    return {(c, b) for c, b, top, bottom in blocks if bottom > 0 and top < height}


def missing_blocks(row, best, got, want, background, raw_missing):
    """整段沿用清單與空白檢查，部分入鏡的段落只在理想圖有字而當幀空白時算缺段。"""
    ink = ImageChops.difference(got, background)
    missing = {tuple(e['block']) for e in inspect_blocks(row['blocks'], ink)
               if e['kind'] == '整段空白'}
    for c, b, top, bottom in best['blocks']:
        if top >= 0 and bottom <= got.height:
            if (c, b) in raw_missing:
                missing.add((c, b))
            continue
        y0, y1 = max(0, math.ceil(top)), min(got.height, math.floor(bottom))
        area = (0, y0, got.width, y1)
        if (y1 > y0 and not ink.crop(area).getbbox() and
                ImageChops.difference(want.crop(area), background.crop(area)).getbbox()):
            missing.add((c, b))
    return missing


def against_ideal(folder, ideal):
    """每一步和同一捲動位置停穩、排好的理想畫面比。理想輪照這一輪實際停到的位置
    逐步拖過去再停穩拍，所以某步停住後，之後的步仍各自和同位置的理想畫面比。

    畫面位移不符：這一步移動的距離不等於手勢要求（停住或跳一段），
    或整頁和理想畫面差一段位移。
    缺段：理想畫面看得到的段落這一步沒畫出或是空白。
    像素不同：扣掉整體位移後仍有像素不同。
    """
    checked(folder.resolve() != ideal.resolve(), '請使用兩次獨立擷取的畫面')
    meta, records = replay(folder)
    expected, perfect = replay(ideal)
    check_environment(meta, expected)
    checked(meta['settled'] and expected['settled'], '重播或理想輪未停穩')
    checked(expected.get('ideal') is True and not meta.get('ideal'), '理想畫面目錄放反了')
    for key in ('frames', 'width', 'height', 'scale', 'dark', 'conditions'):
        checked(meta.get(key) == expected.get(key), f'兩次重播條件不同：{key}')
    width, height = meta['width'], meta['height']
    background = Image.new('RGB', (width, height), 'black' if meta['dark'] else 'white')
    route = hashlib.sha256(json.dumps([r['target'] for r in records]).encode()).hexdigest()
    by_position = {}
    steps = []
    raw_missing = []
    edge = []
    last = None
    for index, (record, best) in enumerate(zip(records, perfect, strict=True)):
        target = record['target']
        checked(record['frame'] == best['frame'] == index and best['target'] == target,
                f'第 {index} 幀手勢不同')
        position = record['position']
        checked(abs(best['position'] - position) <= 0.001, f'第 {index} 幀理想輪沒有停在同一位置')
        if 'image' not in best:
            want = frame_image(ideal, index, background)
            check_reference(best, want, background)
            digest = hashlib.sha256(want.tobytes()).digest()
        first = by_position.setdefault(round(position, 3), (index, digest))
        checked(first[1] == digest, f'第 {index} 幀理想畫面和第 {first[0]} 幀同位置卻不同')
        got = frame_image(folder, index, background)
        issues = block_order(record['blocks'])
        if last is not None:
            requested, moved = target - last[0], position - last[1]
            # 前面落後的距離會讓回程提早到書首，到頂後捲不動不算這一步的錯。
            # 只有全書第一段在畫面上才是書首；停在上一章還沒接上的上緣仍算停住。
            at_start = ('extent' in record and position <= record['extent'][0] + 0.001
                        and any(b[0] == 0 and b[1] == 0 for b in record['blocks']))
            if abs(moved - requested) > 0.001:
                if at_start and moved > requested:
                    edge.append(index)
                else:
                    issues.append(dict(kind='畫面位移不符', requested=requested, moved=moved))
        last = target, position
        defect = movement(want, got, 0)
        if defect and defect['observed'] not in (None, 0):
            if not issues:
                issues.append(dict(kind='畫面位移不符', observed=defect['observed']))
        diff = visible_keys(best['blocks'], height) - visible_keys(record['blocks'], height)
        if diff:
            raw_missing.append(dict(frame=index, missing=[list(k) for k in sorted(diff)]))
        missing = missing_blocks(record, best, got, want, background, diff)
        if missing:
            issues.append(dict(kind='缺段', missing=[list(k) for k in sorted(missing & diff)],
                               blank=[list(k) for k in sorted(missing - diff)]))
        if defect and not issues:
            issues.append(dict(kind='像素不同', rect=defect['rect']))
        if issues:
            steps.append(dict(frame=index, target=target, issues=issues))
    # 全新開書停不到同一個像素位置，只核對排版：共同段落的高度相同、上緣差同一段位移。
    fresh = []
    paths = sorted(ideal.glob('fresh-*.json'))
    checked(expected.get('fresh') and sorted(expected['fresh']) ==
            sorted(int(p.stem.split('-')[1]) for p in paths), '全新開書抽樣缺漏')
    for path in paths:
        index = int(path.stem.split('-')[1])
        want = {(c, b): (top, bottom) for c, b, top, bottom in perfect[index]['blocks']}
        blocks = json.loads(path.read_text(encoding='utf-8'))
        checked(not block_order(blocks), f'第 {index} 幀全新開書段落順序無效')
        got = {(c, b): (top, bottom) for c, b, top, bottom in blocks}
        common = sorted(want.keys() & got.keys())
        checked(len(common) >= 3, f'第 {index} 幀全新開書和理想畫面沒有共同段落')
        shift = got[common[0]][0] - want[common[0]][0]
        checked(all(abs(got[k][0] - want[k][0] - shift) <= 0.01 and
                    abs(got[k][1] - want[k][1] - shift) <= 0.01 for k in common),
                f'第 {index} 幀理想畫面和全新開書的排版不同')
        fresh.append(dict(frame=index, blocks=len(common), shift=round(shift, 3)))
    conditions = dict(meta.get('conditions') or {}, width=width, height=height,
                      scale=meta['scale'], dark=meta['dark'], path=route, environment=meta.get('environment'))
    return dict(frames=len(records), conditions=conditions,
                failed=[s['frame'] for s in steps], steps=steps,
                counts=dict(Counter(i['kind'] for s in steps for i in s['issues'])),
                raw_missing=raw_missing, fresh=fresh, at_book_start=edge)


def judge(before, after):
    """改後每步都要對上理想畫面；做不到時，不合格的步要比改前少且都是改前就不合格的。"""
    checked(before['frames'] == after['frames'], '改前改後的重播步數不同')
    checked(before.get('conditions') == after.get('conditions'), '改前改後的手勢路徑或重播條件不同')
    check_environment(before.get('conditions') or {}, after.get('conditions') or {})
    old, new = set(before['failed']), set(after['failed'])
    regressed = sorted(new - old)
    passed = not new or (not regressed and len(new) < len(old))
    return dict(passed=passed, before=len(old), after=len(new), regressed=regressed)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--reference', type=Path, help='只核對同條件兩次重播的原始畫面')
    parser.add_argument('--ideal', type=Path, help='同一路徑每步停穩後拍的理想畫面')
    parser.add_argument('--before', type=Path, help='改前對照理想畫面的結果 JSON')
    args = parser.parse_args(argv)
    try:
        if args.ideal:
            result = against_ideal(args.folder, args.ideal)
            if args.before:
                before = json.loads(args.before.read_text(encoding='utf-8'))
                result['verdict'] = judge(before, result)
            print(json.dumps(result, ensure_ascii=False, indent=2))
            counts = '、'.join(f'{k} {n} 步' for k, n in result['counts'].items())
            print(f"{result['frames']} 步，{len(result['failed'])} 步不合格"
                  f"{'：' + counts if counts else ''}", file=sys.stderr)
            if 'verdict' in result:
                v = result['verdict']
                print(f"改前 {v['before']} 步、改後 {v['after']} 步不合格，"
                      f"改前合格改後不合格 {v['regressed'] or '無'}，"
                      f"{'過關' if v['passed'] else '未過關'}", file=sys.stderr)
                return int(not result['verdict']['passed'])
            return int(bool(result['failed']))
        if args.reference:
            result = compare(args.folder, args.reference)
            print(json.dumps(result, ensure_ascii=False, indent=2))
            print(f"{result['frames']} 幀，{len(result['errors'])} 幀像素不同", file=sys.stderr)
            return int(bool(result['errors']))
        result = inspect(args.folder)
    except (ValueError, KeyError, TypeError, OSError, OverflowError, IndexError) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    counts = '、'.join(f'{k} {n} 筆' for k, n in result['counts'].items())
    print(f"{result['frames']} 幀，{result['targets']} 個位置，{counts or '未發現異常'}",
          file=sys.stderr)
    return int(bool(result['errors']))


if __name__ == '__main__':
    sys.exit(main())
