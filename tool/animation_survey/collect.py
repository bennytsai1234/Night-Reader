"""動畫巡檢的收尾：每一步的逐幀數值找跳變、核對取樣完整、整理總覽的資料。

    python collect.py <區> [<區> ...]          這幾區每一步淺色、深色找跳變（`jumps.py`），
                                              寫 jumps.json、印出 `JUMP` 開頭的行
    python collect.py --areas <區> ...        SURVEY_ONLY 指定的步驟在哪幾區
    python collect.py --coverage <區> ...     核對每區淺色、深色都取樣完整；巡檢
                                              （SURVEY_OUTPUT=checks）另寫 overview.json

資料夾是 NR_SURVEY_ROOT，沒指定時讀本工作目錄最近一輪。每一步一個
<資料夾>/samples/<步驟>-<淺深>/：`samples.json`（逐幀數值，
`test/animation_survey/survey_samples.dart`）與 `meta.json`（每幀的主執行緒時間、
段落、畫面在不在動）；`survey-manifest.jsonl` 列出每一步。
"""
import json
import os
import re
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import jumps  # noqa: E402

AREAS = ['tabs', 'launch', 'launch2', 'shelf', 'book', 'reader', 'search', 'explore',
         'download', 'sources', 'mine', 'mine2']


def survey_root():
    root = os.environ.get('NR_SURVEY_ROOT')
    if root:
        return root
    latest = Path(__file__).resolve().parents[2] / '.local' / 'last-survey'
    if latest.is_file():
        return latest.read_text(encoding='utf-8').strip()
    return '/var/tmp/night-reader-survey'


ROOT = survey_root()
SAMPLES = os.path.join(ROOT, 'samples')


def manifest():
    steps = {}
    path = os.path.join(SAMPLES, 'survey-manifest.jsonl')
    with open(path, encoding='utf-8') as f:
        for line in f:
            step = json.loads(line)
            first = steps.setdefault(step['key'], step)
            if first['label'] != step['label']:
                first['label'] += '／' + step['label']
    return list(steps.values())


def selected_areas(areas, selection):
    """只啟動指定步驟所在區域，區域內仍依原順序操作。"""
    wanted = set()
    for key in selection.split(','):
        key = key.strip()
        if not key:
            continue
        prefix = re.split(r'[0-9]', key, maxsplit=1)[0]
        area = 'launch2' if key == 'launch02' else 'mine2' if prefix == 'minez' else prefix
        if area not in areas:
            raise ValueError(f'指定區域沒有步驟 {key}')
        wanted.add(area)
    if not wanted:
        raise ValueError('未指定有效步驟')
    return [area for area in areas if area in wanted]


def timed_out():
    """到等待上限就停的 (步驟鍵, 淺深)。"""
    out = set()
    with open(os.path.join(SAMPLES, 'survey-manifest.jsonl'), encoding='utf-8') as f:
        for line in f:
            s = json.loads(line)
            if s.get('timedOut'):
                out.add((s['key'], s['mode']))
    return out


def check_area(area, steps):
    """這一區每一步淺色、深色找跳變；到等待上限就停或缺取樣的列為不完整。"""
    if not steps:
        raise ValueError(f'缺少 {area} 的取樣')
    cut = timed_out()
    incomplete = []
    for s in steps:
        for mode in ('light', 'dark'):
            path = os.path.join(SAMPLES, f"{s['key']}-{mode}")
            # 停不下來的步驟最後一幀切在動畫中間，不看跳變。
            if ((s['key'], mode) in cut or
                    not os.path.isfile(os.path.join(path, 'meta.json')) or
                    not os.path.isfile(os.path.join(path, 'samples.json'))):
                incomplete.append(f"{s['key']}-{mode}")
                continue
            found, info = jumps.analyze(path)
            with open(os.path.join(path, 'jumps.json'), 'w', encoding='utf-8', newline='\n') as f:
                json.dump(found, f, ensure_ascii=False)
            name = f"{area}/{s['key']}-{mode}"
            for j in found:
                print(jumps.describe(name, j), flush=True)
            # 畫面在變（圖層有動）、取樣值卻沒變的幀：數值看不到的變化，每步都印。
            print(f"SAMPLES {name} 數值看不到的幀={info['blind']}/{info['moving']}", flush=True)
    if incomplete:
        raise ValueError(f"缺少完整取樣：{', '.join(incomplete)}")


def response_ms(meta):
    """操作與第一幀合計，缺任一項就無法判定。先還原微秒再相加。"""
    tap = meta.get('tapMs')
    if tap is None or not meta['costs']:
        return None
    return (round(tap * 1000) + round(meta['costs'][0] * 1000)) / 1000


def overview():
    """每一步淺色、深色的逐幀時間與跳變，給 `overview.py` 做總覽頁。"""
    rows = []
    steps = manifest()
    for s in sorted(steps, key=lambda s: AREAS.index(s['area']) if s['area'] in AREAS else 99):
        row = {'area': s['area'], 'key': s['key'], 'label': s['label']}
        for mode in ('light', 'dark'):
            path = os.path.join(SAMPLES, f"{s['key']}-{mode}")
            meta_path = os.path.join(path, 'meta.json')
            if not os.path.isfile(meta_path):
                continue
            with open(meta_path, encoding='utf-8') as f:
                meta = json.load(f)
            row[mode] = {'costs': meta['costs'], 'phases': meta['phases'],
                         'moving': meta.get('moving'), 'tapMs': meta.get('tapMs'),
                         'responseMs': response_ms(meta)}
            jumps_path = os.path.join(path, 'jumps.json')
            if os.path.isfile(jumps_path):
                with open(jumps_path, encoding='utf-8') as f:
                    row[mode]['jumps'] = json.load(f)
        rows.append(row)
    out = os.path.join(ROOT, 'overview.json')
    with open(out, 'w', encoding='utf-8', newline='\n') as f:
        json.dump(rows, f, ensure_ascii=False)
    print('OVERVIEW', out, len(rows), 'steps')
    return rows


def step_counts(path, area, mode):
    counts = {}
    completed = []
    for line in path.read_text(encoding='utf-8').splitlines():
        if line.startswith('SURVEY_DONE '):
            completed.append(line.split()[1:])
        if not re.match(r'SURVEY \S+/', line):
            continue
        match = re.fullmatch(r'SURVEY (\S+) 「.*」 (light|dark) 格數=([1-9]\d*)(?: .*)?', line)
        if (not match or not match[1].startswith(f'{area}/') or match[2] != mode
                or line.rstrip().endswith(' 停不下來')):
            raise ValueError(f'{path.name} 取樣不完整：{line}')
        key = match[1]
        if key in counts:
            raise ValueError(f'{area} {mode} 步驟重複：{key}')
        counts[key] = int(match[3])
    if completed != [list(counts)]:
        raise ValueError(f'{area} {mode} 未完成或記錄不符：{completed} / {list(counts)}')
    return counts


def check_coverage(logs, areas, selection, rows=None):
    expected = {key.strip() for key in selection.split(',') if key.strip()}
    seen = set()
    samples = {}
    for area in areas:
        modes = {}
        for mode in ('light', 'dark'):
            counts = step_counts(logs / f'{area}-{mode}.log', area, mode)
            modes[mode] = list(counts)
            samples.update({(key, mode): n for key, n in counts.items()})
        if not modes['light'] or modes['light'] != modes['dark']:
            raise ValueError(f'{area} 淺深色取樣不完整：{modes}')
        keys = {item.split('/', 1)[1] for item in modes['light']}
        if seen.intersection(keys):
            raise ValueError(f'{area} 步驟重複')
        seen.update(keys)
    if not seen or (expected and expected != seen):
        raise ValueError(f'巡檢項目不符：{sorted(expected ^ seen)}')
    if rows is not None:
        for row in rows:
            for mode in ('light', 'dark'):
                key = (f"{row['area']}/{row['key']}", mode)
                if samples.pop(key, None) != len(row.get(mode, {}).get('costs', [])):
                    raise ValueError(f'總覽格數不符：{key}')
        if samples:
            raise ValueError(f'總覽缺少取樣：{list(samples)}')


if __name__ == '__main__':
    if sys.argv[1:2] == ['--areas']:
        print(' '.join(selected_areas(sys.argv[2:], os.environ['SURVEY_ONLY'])), end='')
    elif sys.argv[1:2] == ['--coverage']:
        rows = None if os.environ.get('SURVEY_OUTPUT', 'metrics') == 'metrics' else overview()
        check_coverage(Path(ROOT) / 'logs', sys.argv[2:], os.environ.get('SURVEY_ONLY', ''), rows)
    else:
        steps = manifest()
        for area in sys.argv[1:]:
            check_area(area, [s for s in steps if s['area'] == area])
