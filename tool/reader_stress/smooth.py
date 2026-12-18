"""固定時鐘的減速節奏、字行位移、單幀閃動、換場與工作量。"""
from collections import Counter, deque
from itertools import groupby
import json
from io import BytesIO
from pathlib import Path
from statistics import median
import sys

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parent))
from quality import checked, inspect_blocks, movement, snap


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


def aligned(samples):
    """三幀只取共同入鏡的區域，以實體繪製位置對齊，保留透明度。"""
    top = max(y for y, _ in samples)
    bottom = min(y + im.height for y, im in samples)
    checked(bottom > top, '相鄰幀沒有共同文字')
    return [im.crop((0, top-y, im.width, bottom-y)) for y, im in samples]


def changed(a, b):
    return ImageChops.difference(a, b).getbbox(alpha_only=False)


def picture_errors(samples, index):
    errors = []
    a, b = aligned(list(samples)[-2:])
    bounds = changed(a, b)
    if bounds:
        # RGBA 透明黑字若直接轉 RGB 會消失，先合成白底才量位移。
        def ink(image):
            page = Image.new('RGB', image.size, 'white')
            page.paste(image, mask=image)
            return page
        defect = movement(ink(a), ink(b), 0)
        kind = '字行位移不一致' if defect and defect['kind'] in ('局部錯位', '停住時漂移') else '筆畫或透明度變動'
        errors.append(dict(frame=index, kind=kind, bounds=bounds))
    if len(samples) == 3 and bounds:
        a, b, c = aligned(samples)
        flash = changed(a, b)
        if flash and not changed(a, c):
            errors.append(dict(frame=index-1, kind='單幀閃爍', bounds=flash))
    return errors


def transition(rows):
    issues = []
    peak = max(r['paper'] for r in rows)
    checked(rows[0]['paper'] == rows[-1]['paper'] == 0 and peak == 1, '換場未完整蓋紙或掀紙')
    for row in rows:
        if row['paper'] < 1 and row['position'] is not None:
            checked(row.get('text'), f"第 {row['frame']} 幀缺少換場正文取樣")
    for a, b, c in zip(rows, rows[1:], rows[2:]):
        if a['paper'] == b['paper'] == c['paper'] == 1 and a.get('veil') == c.get('veil') != b.get('veil'):
            issues.append(dict(frame=b['frame'], kind='骨架單幀閃爍'))
        if max(a['paper'], b['paper'], c['paper']) < 1 and a.get('text') == c.get('text') != b.get('text'):
            issues.append(dict(frame=b['frame'], kind='換場正文單幀閃爍'))
    revealing = False
    for a, b in zip(rows, rows[1:]):
        change = b['paper'] - a['paper']
        revealing |= a['paper'] == 1
        if abs(change) > .12 or (change if revealing else -change) > .005:
            issues.append(dict(frame=b['frame'], kind='紙面透明度跳變', delta=change))
        if max(a['paper'], b['paper']) == 1:
            continue
        if (a['position'] is None or b['position'] is None or
                abs(b['position'] - a['position']) > .001 or
                snap(b.get('painted', b['position'])) != snap(a.get('painted', a['position']))):
            issues.append(dict(frame=b['frame'], kind='換場位置跳變'))
        if a.get('text') != b.get('text'):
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


def check_image(images, row, source):
    i = row['frame']
    image = source.convert('RGBA')
    issues = [dict(frame=i, **issue)
              for issue in inspect_blocks(row['blocks'], image.getchannel('A'))]
    images.append((snap(row['painted']), image))
    if len(images) >= 2:
        issues.extend(picture_errors(images, i))
    return issues


def stream_pixels(directory, pipe):
    """每幀一行 JSON 加指定長度的 PNG。階段切換時不跨段比較。"""
    images = deque(maxlen=3)
    samples = []
    for line in pipe:
        header = json.loads(line)
        row, length = header['row'], header['length']
        i = row['frame']
        checked(i == len(samples) and length > 0, '像素幀序或長度不符')
        if samples and samples[-1]['row']['phase'] != row['phase']:
            images.clear()
        payload = pipe.read(length)
        checked(len(payload) == length, f'第 {i} 幀資料不完整')
        with Image.open(BytesIO(payload)) as source:
            issues = check_image(images, row, source)
            samples.append(dict(row=row, size=source.size, issues=issues))
        if issues:
            for offset, (_, image) in enumerate(reversed(images)):
                path = directory / f'{i-offset}.png'
                if not path.exists():
                    image.save(path)
    checked(samples, '缺少像素取樣')
    (directory / 'pixels.json').write_text(json.dumps(samples, ensure_ascii=False), encoding='utf-8')


def inspect(directory, mode="smooth"):
    data = json.loads((directory / 'frames.json').read_text(encoding='utf-8'))
    checked(mode in ('smooth', 'rhythm') and data.get('mode', 'smooth') == mode,
            '取樣模式不符，數值快測不能代替畫面驗收')
    phases = ['fling', 'auto'] if mode == 'rhythm' else ['fling', 'auto', 'change']
    rows = data.pop('rows')
    checked([r['frame'] for r in rows] == list(range(len(rows))), '幀序不完整')
    checked([k for k, _ in groupby(r['phase'] for r in rows)] == phases,
            '取樣階段不完整')
    errors, spikes = [], []
    size = tuple(data['size'])
    streamed = data.get('pixels') == 'stream'
    samples = []
    if streamed:
        checked(mode == 'smooth', '數值模式不應有像素紀錄')
        samples = json.loads((directory / 'pixels.json').read_text(encoding='utf-8'))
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
        if mode == 'rhythm':
            continue
        images = deque(maxlen=3)
        for row in segment:
            i = row['frame']
            if row['paper']:
                errors.append(dict(frame=i, kind='捲動中閃現遮罩'))
            if streamed:
                sample = samples[i]
                checked(sample['row'] == row and sample['size'] == list(size),
                        f'第 {i} 幀像素紀錄不符')
                errors.extend(sample['issues'])
            else:
                with Image.open(directory / f'{i}.png') as source:
                    checked(source.size == size, f'第 {i} 幀畫面尺寸錯誤')
                    errors.extend(check_image(images, row, source))
    if streamed:
        checked(len(samples) == sum(r['phase'] != 'change' for r in rows), '像素紀錄數量不符')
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
        if sys.argv[1] == '--stream':
            stream_pixels(Path(sys.argv[2]), sys.stdin.buffer)
            sys.exit(0)
        sys.exit(main(Path(sys.argv[1]), *sys.argv[2:]))
    except (ValueError, KeyError, TypeError, OSError, IndexError) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        sys.exit(2)
