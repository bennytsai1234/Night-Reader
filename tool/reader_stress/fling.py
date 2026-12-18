"""python -I tool/reader_stress/fling.py <重播> --ideal <理想輪> [--before <改前結果.json>]

拖動比手指位移，放手當拍比交接位置，之後比放手時建立的獨立模擬。
理想輪只負責核對實際位置應呈現的內容。
輸出逐幀實體像素；結束碼 0 通過、1 有異常、2 證據不足。
"""
import argparse
from collections import Counter
from itertools import groupby
import json
import math
from pathlib import Path
import sys

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I
from quality import (checked, compare, frame_image, inspect_blocks, judge, movement,
                     replay, snap, visible_keys)

PHASES = ['down', 'jitter', 'hold', 'medium', 'slow', 'micro', 'drag', 'release', 'fling']


def book_edge(row, ideal, chapters):
    """排版進度也會形成臨時邊界。停穩後仍在同一端、且是首末章才算到頭。"""
    def at(side):
        return all(abs(r['position'] - r['extent'][side]) <= .001 for r in (row, ideal))

    start, end = row['extent']
    return ((row['target'] <= start and at(0) and any(
                c == b == 0 for c, b, _, _ in ideal['blocks'])) or
            (row['target'] >= end and at(1) and any(
                c == chapters - 1 for c, _, _, _ in ideal['blocks'])))


def blank_blocks(row, best, got, want, background):
    ink = ImageChops.difference(got, background)
    blank = {tuple(e['block']) for e in inspect_blocks(row['blocks'], ink)
             if e['kind'] == '整段空白'}
    # inspect_blocks 只查整段；剛滑入的段落依理想畫面判斷露出的部分是否已有字。
    for c, b, top, bottom in best['blocks']:
        if top >= 0 and bottom <= got.height:
            continue
        y0, y1 = max(0, math.ceil(top)), min(got.height, math.floor(bottom))
        area = (0, y0, got.width, y1)
        if (y1 > y0 and not ink.crop(area).getbbox() and
                ImageChops.difference(want.crop(area), background.crop(area)).getbbox()):
            blank.add((c, b))
    return blank


def inspect(folder, ideal):
    checked(folder.resolve() != ideal.resolve(), '需分別擷取重播與理想畫面')
    meta, records = replay(folder)
    expected, perfect = replay(ideal)
    checked(meta['ideal'] is False and expected['ideal'] is True and expected['settled'],
            '理想輪放反或尚未停穩')
    for key in ('frames', 'width', 'height', 'scale', 'dark', 'conditions'):
        checked(meta[key] == expected[key], f'重播條件不同：{key}')
    checked(not meta['dark'] and meta['conditions']['long'] and
            meta['conditions']['cost'] in (2, 20), '限長段落淺色、固定成本 2 或 20')
    background = Image.new('RGB', (meta['width'], meta['height']), 'white')
    checked(math.isfinite(meta['speed']) and meta['speed'] > 0, '缺少向前放手速度')
    # compare 比原圖含透明度。只有像素真的不同時才另量整頁偏移及段落墨跡。
    differences = {e['frame']: e['bounds'] for e in compare(folder, ideal)['errors']}
    rows = list(map(json.loads, records))
    phases = [row['phase'] for row in rows]
    checked([name for name, _ in groupby(phases)] == PHASES and
            phases.count('down') == phases.count('release') == 1,
            '手勢段缺漏、順序錯誤或中途放手')
    up = phases.index('release')
    held = phases.index('hold') - 1
    held_png = (folder / f'{held}.png').read_bytes()
    samples = []
    failed = []
    counts = Counter()
    for index, (row, still) in enumerate(zip(rows, perfect, strict=True)):
        best = json.loads(still)
        phase, target, position = row['phase'], row['target'], row['position']
        checked(row['frame'] == best['frame'] == index and target == best['target'] and
                abs(position - best['position']) <= .001, f'第 {index} 幀與理想輪不同位置或步序')
        checked(all(math.isfinite(x) for x in (target, position, row['painted'], *row['extent'])) and
                type(row['scrolling']) is bool, f'第 {index} 幀記錄無效')
        shift = 0
        pixel_difference = index in differences
        missing = (visible_keys(best['blocks'], meta['height']) -
                   visible_keys(row['blocks'], meta['height']))
        if index in differences:
            got = frame_image(folder, index, background)
            want = frame_image(ideal, index, background)
            # 捲動座標正常，畫面仍可能停住或跳動。以共同文字列量出偏移。
            defect = movement(want, got, 0)
            shift = (defect['observed'] or 0) if defect else 0
            missing.update(blank_blocks(row, best, got, want, background))
            if shift:
                pixel_difference = movement(want, got, shift) is not None
        painted = snap(best['painted']) + shift
        edge = book_edge(row, best, meta['chapters'])
        issues = []
        previous = samples[-1] if samples else None
        start = previous['target'] if previous else target
        touching = 0 < index < up
        if touching:
            finger_step = previous['finger'] - row['finger']
            checked(abs(target - start - finger_step) < .001, f'第 {index} 幀手指與目標不符')
            checked((finger_step == 0) == (phase == 'hold'), f'第 {index} 幀手指動靜不符')
        if phase == 'release':
            start = previous['position']
            checked(abs(target - start) < .001, '放手標準起點與最後一拍不同')
        step = target - start
        moved = position - previous['position'] if previous else 0
        pixels = painted - previous['painted'] if previous else 0
        expected_px = snap(target) - snap(start)
        early = up <= index < len(records) - 1 and not row['scrolling'] and not edge
        errors = [moved - step, pixels - expected_px]
        if not touching:
            errors.extend([position - target, painted - snap(target)])
        elif step < 0:
            errors = [-e for e in errors]
        jitter = (max(moved - previous['moved'], pixels - previous['pixels'])
                  if index > up + 1 else 0)
        if not edge:
            if phase == 'hold':
                if abs(moved) > 1e-6 or pixels or shift:
                    issues.append('按住時漂移')
                # 也和剛停下時的原圖比，兩輪在同一位置一起閃動仍會被抓到。
                if not missing and (folder / f'{index}.png').read_bytes() != held_png:
                    with Image.open(folder / f'{held}.png') as first, Image.open(folder / f'{index}.png') as now:
                        pixel_difference |= first.convert('RGBA').tobytes() != now.convert('RGBA').tobytes()
            else:
                if early or min(errors) < -1:
                    issues.append('未跟上' if touching else '停住或少走')
                if max(errors) > 1 or (index == len(records) - 1 and not meta['settled']):
                    issues.append('多跑' if touching else '突跳')
                # 慢拖的單步可能不到一像素，另核對累計位置該跨過哪一道像素邊界。
                if phase == 'slow' and (painted != snap(target) or pixels != expected_px):
                    issues.append('慢拖錯格')
            if jitter > 1:
                issues.append('位移忽大忽小')
            if missing:
                issues.append('缺段')
            elif pixel_difference:
                issues.append('像素不同')
        if issues:
            failed.append(index)
            counts.update(issues)
        samples.append(dict(frame=index, phase=phase, finger=row.get('finger'),
                            target=target, position=position, painted=painted,
                            step=step, moved=moved, pixels=pixels, expected_px=expected_px,
                            extent=row['extent'], edge=edge, early=early, missing=sorted(missing),
                            bounds=differences.get(index), issues=issues))
    checked(samples[-1]['target'] > meta['releaseMax'], '標準軌跡未超過起點預排範圍')
    conditions = dict(meta['conditions'], speed=meta['speed'], width=meta['width'],
                      height=meta['height'], scale=meta['scale'], chapters=meta['chapters'],
                      dark=meta['dark'])
    by_phase = {phase: dict(frames=phases.count(phase),
                            failed=[i for i in failed if phases[i] == phase],
                            counts=dict(Counter(issue for i in failed if phases[i] == phase
                                                for issue in samples[i]['issues'])))
                for phase in PHASES}
    return dict(frames=len(records), conditions=conditions, failed=failed,
                counts=dict(counts), phases=by_phase, samples=samples)


def compare_before(before, after):
    verdict = judge(before, after)
    worse = []
    for old, new in zip(before['samples'], after['samples'], strict=True):
        # 最後一拍沒跟上時兩版放手位置不同，仍要比較同一手勢的逐步位移。
        checked(all(old[k] == new[k] for k in ('frame', 'phase', 'finger')) and
                abs(old['step'] - new['step']) < .001, '改前改後的手勢或標準位移不同')
        if not new['issues'] or not old['issues']:
            continue
        if (set(new['issues']) - set(old['issues']) or
                (new['early'] and not old['early']) or len(new['missing']) > len(old['missing']) or
                any(abs(new[k] - new[t]) > max(1, abs(old[k] - old[t])) + 1e-6
                    for k, t in [('position', 'target'), ('moved', 'step'),
                                 ('painted', 'target'), ('pixels', 'expected_px')])):
            worse.append(new['frame'])
    verdict['worse'] = worse
    verdict['passed'] = verdict['passed'] and not worse
    return verdict


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--ideal', type=Path, required=True)
    parser.add_argument('--before', type=Path)
    args = parser.parse_args(argv)
    try:
        result = inspect(args.folder, args.ideal)
        if args.before:
            before = json.loads(args.before.read_text(encoding='utf-8'))
            result['verdict'] = compare_before(before, result)
    except (ValueError, KeyError, TypeError, OSError, OverflowError, IndexError) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        return 2
    print(json.dumps(result, ensure_ascii=False, indent=2))
    print(f"{result['frames']} 幀，{len(result['failed'])} 幀不合格，{result['counts']}",
          file=sys.stderr)
    if args.before:
        return int(not result['verdict']['passed'])
    return int(bool(result['failed']))


if __name__ == '__main__':
    sys.exit(main())
