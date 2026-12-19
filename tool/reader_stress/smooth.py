"""固定時鐘的減速節奏、段落位置與覆蓋、換場紙面與工作量。只讀數值，不讀畫面像素。"""
from collections import Counter
from itertools import groupby
import json
from pathlib import Path
from statistics import median
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from quality import block_coverage, block_offsets, checked, snap


def rhythm(rows):
    """取整誤差可在相鄰幀相抵。任何一段累積誤差的範圍不能超過一個像素。"""
    issues = []
    previous = rows[0]
    last_step = None
    lo = hi = snap(previous['painted']) - previous['target']
    for row in rows[1:]:
        expected = row['target'] - previous['target']
        step = snap(row['painted']) - snap(previous['painted'])
        error = snap(row['painted']) - row['target']
        lo, hi = min(lo, error), max(hi, error)
        reason = None
        if abs(expected) < 1 and abs(step) > 1:
            reason = '低速停走後跳格'
        elif last_step is not None and step > last_step + 1:
            reason = '減速步距忽增'
        elif hi - lo > 1.00001 and abs(step - expected) <= 1.00001:
            reason = '停走分布不均'
        if abs(row['position'] - row['target']) > 1 or abs(step - expected) > 1.00001:
            reason = reason or '位移跳變'
        if abs(expected) < .00001 and step:
            reason = '停穩跳變'
        if reason:
            issues.append(dict(frame=row['frame'], kind=reason, step=step, expected=expected))
            lo = hi = error
        last_step, previous = step, row
    return issues


def same_blocks(a, b):
    return (sorted(k[:2] for k in a['blocks']) == sorted(k[:2] for k in b['blocks']) and
            block_offsets(a['blocks'], b['blocks']) is None)


def moving_blocks(rows, height):
    """每幀段落接滿畫面，且扣掉繪製位置後每段在文件裡的位置不變。
    整段在某幀消失會留下缺口；某段單獨錯開會改變它在文件裡的位置。"""
    errors = []
    geometry = {}
    for row in rows:
        i, y = row['frame'], snap(row['painted'])
        errors.extend(dict(frame=i, **e) for e in block_coverage(row['blocks'], height))
        for chapter, block, top, bottom in row['blocks']:
            key = chapter, block
            old = geometry.setdefault(key, (top + y, bottom + y))
            if abs(old[0] - (top + y)) > .01 or abs(old[1] - (bottom + y)) > .01:
                errors.append(dict(frame=i, kind='段落位置改變', block=list(key)))
                geometry[key] = (top + y, bottom + y)
    return errors


def transition(rows):
    """紙的進度連續、狀態不閃，紙沒蓋滿時紙下的正文不動也不換。"""
    checked(all('blocks' in r and 'paper' in r and 'cover' in r for r in rows), '換場缺少段落或紙的記錄')
    issues = []
    peak = max(r['paper'] for r in rows)
    checked(rows[0]['paper'] == rows[-1]['paper'] == 0 and peak == 1, '換場未完整蓋紙或掀紙')
    for a, b, c in zip(rows, rows[1:], rows[2:]):
        if a['cover'] == c['cover'] != b['cover']:
            issues.append(dict(frame=b['frame'], kind='紙狀態單幀跳動'))
        if max(a['paper'], b['paper'], c['paper']) < 1 and same_blocks(a, c) and not same_blocks(a, b):
            issues.append(dict(frame=b['frame'], kind='換場正文單幀閃爍'))
    # 紙的進度是固定時鐘下的線性時間比例，淡入、掀開各自每拍同樣的步距。
    # 比該方向常見步距多一半以上，就是跳過或多走了一拍；方向反轉也算。
    changes = [b['paper'] - a['paper'] for a, b in zip(rows, rows[1:])]
    typical = {up: median([abs(c) for c in changes if (c > 1e-9) == up and abs(c) > 1e-9] or [.12])
               for up in (True, False)}
    revealing = False
    for a, b, change in zip(rows, rows[1:], changes):
        revealing |= a['paper'] == 1
        if (abs(change) > min(.12, typical[change > 0] * 1.5 + 1e-6) or
                (change if revealing else -change) > .005):
            issues.append(dict(frame=b['frame'], kind='紙面透明度跳變', delta=change))
        if max(a['paper'], b['paper']) == 1:
            continue
        if (a['position'] is None or b['position'] is None or
                abs(b['position'] - a['position']) > .001 or
                snap(b.get('painted', b['position'])) != snap(a.get('painted', a['position']))):
            issues.append(dict(frame=b['frame'], kind='換場位置跳變'))
        if not same_blocks(a, b):
            issues.append(dict(frame=b['frame'], kind='換場正文變動'))
    return issues


def work_spikes(rows):
    spikes = []
    for key in ('rebuilt', 'laidOut'):
        values = [r['work'][key] for r in rows]
        for i, count in enumerate(values):
            typical = median(values[max(0, i-5):i] + values[i+1:i+6])
            if count >= max(2*typical, typical+10):
                spikes.append(dict(frame=rows[i]['frame'], kind=key, count=count, median=typical))
    return spikes


def inspect(directory, mode="smooth"):
    data = json.loads((directory / 'frames.json').read_text(encoding='utf-8'))
    checked(mode in ('smooth', 'rhythm') and data.get('mode', 'smooth') == mode, '取樣模式不符')
    phases = ['fling', 'auto'] if mode == 'rhythm' else ['fling', 'auto', 'change']
    rows = data.pop('rows')
    checked([r['frame'] for r in rows] == list(range(len(rows))), '幀序不完整')
    checked([k for k, _ in groupby(r['phase'] for r in rows)] == phases,
            '取樣階段不完整')
    height = data['size'][1]
    errors, spikes = [], []
    for phase, group in groupby(rows, lambda r: r['phase']):
        segment = list(group)
        checked(len(segment) >= 4, '缺少過程或停穩幀')
        spikes.extend(work_spikes(segment))
        if phase == 'change':
            errors.extend(transition(segment))
            continue
        steps = [b['target'] - a['target'] for a, b in zip(segment, segment[1:])]
        checked(max(steps) > 1 and any(0 < step < 1 for step in steps) and abs(steps[-1]) < .001,
                '沒有從高速減至低速並停穩')
        errors.extend(rhythm(segment))
        for row in segment:
            if row['paper'] or row['cover'] != 'none':
                errors.append(dict(frame=row['frame'], kind='捲動中閃現遮罩'))
        errors.extend(moving_blocks(segment, height))
    return dict(**data, frames=len(rows), errors=errors, work_spikes=spikes,
                counts=dict(Counter(e['kind'] for e in errors)))


def check_seeds(reports):
    checked(reports, '沒有畫面取樣')
    legacy = all('start' not in r and 'runs' not in r for r in reports)
    start = reports[0]['seed'] if legacy else reports[0].get('start')
    checked(type(start) is int and start >= 0, '起始種子無效')
    for index, report in enumerate(reports):
        checked(type(report['seed']) is int and report['seed'] == start + index,
                '種子缺漏或重複')
        if not legacy:
            checked(type(report.get('start')) is int and report['start'] == start and
                    type(report.get('runs')) is int and report['runs'] == len(reports),
                    '種子範圍或數量不符')
    if legacy:
        print('舊資料未記錄種子範圍，無法核對首尾是否缺漏', file=sys.stderr)


def main(folder, mode="smooth"):
    reports = []
    for directory in sorted(folder.iterdir(), key=lambda d: int(d.name)):
        try:
            report = inspect(directory, mode)
            checked(str(report['seed']) == directory.name, '種子與目錄不符')
        except (ValueError, KeyError, TypeError, OSError, IndexError) as error:
            raise ValueError(f'seed={directory.name} {error}') from error
        reports.append(report)
        print(f"{mode.upper()} seed={report['seed']} {report['frames']} 幀，異常 {report['counts']}，"
              f"工作量尖峰 {len(report['work_spikes'])} 筆", file=sys.stderr)
        for issue in report['errors'][:10]:
            print(f"seed={report['seed']} frame={issue['frame']} {issue['kind']}", file=sys.stderr)
    check_seeds(reports)
    print(json.dumps(reports, ensure_ascii=False, indent=2))
    return int(any(r['errors'] for r in reports))


if __name__ == '__main__':
    try:
        sys.exit(main(Path(sys.argv[1]), *sys.argv[2:]))
    except (ValueError, KeyError, TypeError, OSError, IndexError) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        sys.exit(2)
