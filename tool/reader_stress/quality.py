"""用固定拖曳的逐幀數值核對正文品質，搭配 quality.dart 使用。

python3 tool/reader_stress/quality.py <擷取目錄>
python3 tool/reader_stress/quality.py <擷取目錄> --ideal <理想輪目錄> [--before <改前結果>]
回傳 0 表示這條重播沒有異常，1 表示發現異常，2 表示證據不足。
只讀捲動位置、繪製取整後的位置與畫面上每段的實體像素範圍，不讀畫面像素。
--ideal 逐步對照同一捲動位置停穩、排好的段落；--before 再套「不可比改前差」的過關規則。
"""
import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import sys


def checked(condition, reason):
    if not condition:
        raise ValueError(reason)


def snap(y):
    fraction, whole = math.modf(abs(y))
    # 同 RenderReaderPixelAlignment.alignedPhysicalOffset，吸收累加的浮點誤差。
    tolerance = 1e-10 + abs(y) * sys.float_info.epsilon
    rounded = int(whole) + int(fraction >= 0.5 or (fraction > 0 and abs(fraction - .5) <= tolerance))
    return rounded if y >= 0 else -rounded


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


def block_coverage(blocks, height):
    """段落要依序接滿整個可視區，含剛進入的新段落。同 invariants.dart 的 coverage。"""
    errors = block_order(blocks)
    edge = 0.0
    for chapter, block, top, bottom in sorted(blocks, key=lambda b: b[2]):
        # 貼住視窗邊界時，連一整列像素都放不下的留白不算漏段。
        if top > edge + 0.01 and (edge > 0 or top >= 1):
            errors.append(dict(kind='段落缺口', y=[edge, top]))
        if edge and top < edge - 0.01:
            errors.append(dict(kind='段落重疊', y=[top, edge]))
        edge = max(edge, bottom)
    if edge <= height - 1:
        errors.append(dict(kind='段落缺口', y=[edge, height]))
    return errors


def visible_keys(blocks, height):
    return {(c, b) for c, b, top, bottom in blocks if bottom > 0 and top < height}


def full_row_keys(blocks, height):
    """至少露出一整列實體像素的段落。只擦到邊緣的段落兩輪可能各有各的。"""
    return {(c, b) for c, b, top, bottom in blocks
            if math.floor(min(bottom, height)) - math.ceil(max(top, 0)) >= 1}


def block_offsets(want, got):
    """共同段落的上下緣差。沒有差異時回傳 None。"""
    old = {(c, b): (top, bottom) for c, b, top, bottom in want}
    shifts = []
    for c, b, top, bottom in got:
        if (c, b) in old:
            a, z = old[c, b]
            shifts.append((top - a, bottom - z))
    if all(abs(t) <= 0.01 and abs(z) <= 0.01 for t, z in shifts):
        return None
    tops = [t for t, _ in shifts]
    uniform = max(tops) - min(tops) <= 0.01 and all(abs(t - z) <= 0.01 for t, z in shifts)
    return dict(uniform=uniform, observed=round(tops[0], 3) if uniform else None,
                range=[round(min(tops), 3), round(max(tops), 3)])


def same_layout(a, b):
    """繪製取整後的位置相同，每段的實體像素範圍也相同。浮點累加的微小差不算不同。"""
    def key(row):
        return snap(row.get('painted', row['position']))
    return (key(a) == key(b) and len(a['blocks']) == len(b['blocks']) and
            block_offsets(a['blocks'], b['blocks']) is None and
            {(c, k) for c, k, _, _ in a['blocks']} == {(c, k) for c, k, _, _ in b['blocks']})


def replay(folder):
    meta = json.loads((folder / 'complete.json').read_text(encoding='utf-8'))
    with (folder / 'frames.jsonl').open(encoding='utf-8') as source:
        records = [json.loads(line) for line in source]
    checked(len(records) == meta['frames'] and len(records) > 2, '逐幀記錄不完整')
    checked(type(meta['dark']) is bool and type(meta['settled']) is bool, '缺少主題或停穩狀態')
    return meta, records


def check_reference(row, height):
    checked(row['blocks'], f"第 {row['frame']} 幀理想輪沒有段落")
    errors = block_coverage(row['blocks'], height)
    checked(not errors, f"第 {row['frame']} 幀理想輪無效 {errors}")


def check_environment(meta, other):
    fingerprint = meta.get('environment')
    checked(isinstance(fingerprint, str) and fingerprint.strip() and
            fingerprint == other.get('environment'), '兩次重播的字型或環境不同或缺失')


def inspect(folder):
    meta, records = replay(folder)
    height = meta['height']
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
        issues = block_coverage(record['blocks'], height)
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
        if index:
            step = snap(target) - snap(targets[-2])
            moved = y - last_y
            if moved != step:
                if moved == 0:
                    kind = '畫面停住'
                elif step == 0:
                    kind = '停住時漂移'
                elif moved * step < 0:
                    kind = '違反手勢方向'
                else:
                    kind = '位移突跳'
                issues.append(dict(kind=kind, expected=step, observed=moved))
        # 同一個手勢目標必須畫成同一個位置與同一組段落，即使浮點差讓取整不同。
        first, previous_y, reference = samples.setdefault(target, (index, y, record))
        if not same_layout(reference, record):
            if previous_y != y:
                issues.append(dict(kind='同目標整頁位移', reference=first, pixels=y - previous_y))
            else:
                issues.append(dict(kind='同位置畫面不一致', reference=first))
        for chapter, block, top, bottom in record['blocks']:
            key = (chapter, block)
            old = geometry.setdefault(key, (top + y, bottom + y))
            if abs(old[0] - (top+y)) > 0.01 or abs(old[1] - (bottom+y)) > 0.01:
                issues.append(dict(kind='段落位置改變', block=list(key)))
        errors.extend(dict(frame=index, **issue) for issue in issues)
        last_y = y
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


def against_ideal(folder, ideal):
    """每一步和同一捲動位置停穩、排好的理想輪比。理想輪照這一輪實際停到的位置
    逐步拖過去再停穩取樣，所以某步停住後，之後的步仍各自和同位置的理想輪比。

    畫面位移不符：這一步移動的距離不等於手勢要求（停住或跳一段），
    或整頁段落和理想輪差同一段位移。
    缺段：理想輪露出至少一整列實體像素的段落，這一步不在畫面上。
    段落位置不符：共同段落的上下緣和理想輪不同，且不是整頁同一段位移。
    """
    checked(folder.resolve() != ideal.resolve(), '請使用兩次獨立擷取的記錄')
    meta, records = replay(folder)
    expected, perfect = replay(ideal)
    check_environment(meta, expected)
    checked(meta['settled'] and expected['settled'], '重播或理想輪未停穩')
    checked(expected.get('ideal') is True and not meta.get('ideal'), '理想輪目錄放反了')
    for key in ('frames', 'width', 'height', 'scale', 'dark', 'conditions'):
        checked(meta.get(key) == expected.get(key), f'兩次重播條件不同：{key}')
    width, height = meta['width'], meta['height']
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
        check_reference(best, height)
        first = by_position.setdefault(round(position, 3), (index, best))
        checked(same_layout(first[1], best), f'第 {index} 幀理想輪和第 {first[0]} 幀同位置卻不同')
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
        diff = visible_keys(best['blocks'], height) - visible_keys(record['blocks'], height)
        if diff:
            raw_missing.append(dict(frame=index, missing=[list(k) for k in sorted(diff)]))
        missing = full_row_keys(best['blocks'], height) - visible_keys(record['blocks'], height)
        if missing:
            issues.append(dict(kind='缺段', missing=[list(k) for k in sorted(missing)]))
        offset = block_offsets(best['blocks'], record['blocks'])
        if 'painted' in record and 'painted' in best and snap(record['painted']) != snap(best['painted']):
            offset = offset or dict(uniform=True, observed=None, range=None)
            offset['painted'] = snap(record['painted']) - snap(best['painted'])
        if offset and not issues:
            kind = '畫面位移不符' if offset['uniform'] else '段落位置不符'
            issues.append(dict(kind=kind, **offset))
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
        checked(len(common) >= 3, f'第 {index} 幀全新開書和理想輪沒有共同段落')
        shift = got[common[0]][0] - want[common[0]][0]
        checked(all(abs(got[k][0] - want[k][0] - shift) <= 0.01 and
                    abs(got[k][1] - want[k][1] - shift) <= 0.01 for k in common),
                f'第 {index} 幀理想輪和全新開書的排版不同')
        fresh.append(dict(frame=index, blocks=len(common), shift=round(shift, 3)))
    conditions = dict(meta.get('conditions') or {}, width=width, height=height,
                      scale=meta['scale'], dark=meta['dark'], path=route, environment=meta.get('environment'))
    return dict(frames=len(records), conditions=conditions,
                failed=[s['frame'] for s in steps], steps=steps,
                counts=dict(Counter(i['kind'] for s in steps for i in s['issues'])),
                raw_missing=raw_missing, fresh=fresh, at_book_start=edge)


def judge(before, after):
    """改後每步都要對上理想輪；做不到時，不合格的步要比改前少且都是改前就不合格的。"""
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
    parser.add_argument('--ideal', type=Path, help='同一路徑每步停穩後記下的理想輪')
    parser.add_argument('--before', type=Path, help='改前對照理想輪的結果 JSON')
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
