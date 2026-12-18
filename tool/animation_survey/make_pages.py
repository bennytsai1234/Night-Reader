"""全 App 動畫儀表板探索：把錄好的步驟做成每區的儀表板頁與一頁總覽。

    python make_pages.py <區> [<區> ...]     做這幾區的儀表板（每頁 4 步）
    python make_pages.py --overview          做總覽頁（讀已整理好的 meta.json）

資料夾是 NR_SURVEY_ROOT，Linux 沒指定時讀本工作目錄最近一輪。錄影在 <資料夾>\\tmp\\night-reader-frames
（survey-manifest.jsonl 列出每一步），整理後搬到 <資料夾>\\pages\\<區>-<頁>\\，
用即時量測的數值或播放用原始畫面找跳變（`jumps.py`），寫成 jumps.json、印出
`JUMP` 開頭的行；SURVEY_OUTPUT=checks 只寫判讀資料，不製作播放頁與圖集。
"""
import json
import os
import re
import shutil
import sys
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import jumps  # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'frame_viewer'))
from diagnose import response_ms  # noqa: E402


def survey_root():
    root = os.environ.get('NR_SURVEY_ROOT')
    if root:
        return root
    latest = Path(__file__).resolve().parents[2] / '.local' / 'last-survey'
    if latest.is_file():
        return latest.read_text(encoding='utf-8').strip()
    return '/var/tmp/night-reader-survey'


ROOT = survey_root()
REC = os.path.join(ROOT, 'tmp', 'night-reader-frames')
PAGES = os.path.join(ROOT, 'pages')
PER_PAGE = 4

PHASES = {
    '換頁': {'label': '換頁', 'kind': 'moving'},
    '換分頁': {'label': '換分頁', 'kind': 'moving'},
    '紙': {'label': '紙蓋著'},
    '紙上骨架': {'label': '紙上骨架', 'kind': 'moving'},
    '掀紙': {'label': '掀紙', 'kind': 'moving'},
    '換場': {'label': '骨架換場', 'kind': 'moving'},
    '骨架': {'label': '骨架', 'kind': 'moving'},
    '骨架停住': {'label': '骨架停住'},
    '捲動': {'label': '捲動', 'kind': 'moving'},
    '動畫': {'label': '其他動畫', 'kind': 'moving'},
    '靜止': {'label': '靜止'},
}
NOTES = {
    '換頁': '<b>換頁</b>：頁面推入、返回，或面板、選單進出場。',
    '換分頁': '<b>換分頁</b>：書架、發現、我的之間的轉場。',
    '紙蓋著': '<b>紙蓋著</b>：閱讀器排正文時蓋著的閱讀底色，紙上沒有骨架、畫面靜止。',
    '紙上骨架': '<b>紙上骨架</b>：紙上照上次那一頁畫的骨架在長出或呼吸，畫面在動。',
    '掀紙': '<b>掀紙</b>：正文排好，紙照骨架換場掀開。',
    '骨架換場': '<b>骨架換場</b>：骨架由左而右換成內容。',
    '骨架': '<b>骨架</b>：資料還沒到，骨架在呼吸。',
    '骨架停住': '<b>骨架停住</b>：骨架收住、停在最深，畫面靜止（預留停頓，重的工作放這裡）。',
    '捲動': '<b>捲動</b>：清單或頁面還在滑。',
    '其他動畫': '<b>其他動畫</b>：開關、按鈕、淡入淡出這類小動畫還在走。',
    '靜止': '<b>靜止</b>：畫面停下來了。',
}


def manifest():
    steps = {}
    path = os.path.join(REC, 'survey-manifest.jsonl')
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
    """錄到等待上限就停的 (步驟鍵, 淺深)。"""
    out = set()
    with open(os.path.join(REC, 'survey-manifest.jsonl'), encoding='utf-8') as f:
        for line in f:
            s = json.loads(line)
            if s.get('timedOut'):
                out.add((s['key'], s['mode']))
    return out


def page_limit(page, steps):
    """頁面的上限：取一段錄影 meta.json 記的 `limitMs`，沒有時用 8（電腦上，ADR 0036）。"""
    for s in steps:
        path = os.path.join(page, f"{s['key']}-light", 'meta.json')
        if os.path.isfile(path):
            with open(path, encoding='utf-8') as f:
                return json.load(f).get('limitMs', 8.0)
    return 8.0


def render_survey(config):
    """用同一份 RGB 差值供播放頁及跳變分析。自訂亮度取樣仍由獨立播放工具處理。"""
    import numpy as np
    import build
    from recording import checked_rgba

    results = {}

    def measure(src, meta, spots):
        raw = np.memmap(checked_rgba(src, meta), np.uint8, 'r')
        rows = []
        metrics = jumps.metrics(raw.reshape(-1, meta['height'], meta['width'], 4), rows)
        results[src] = jumps.analyze_metrics(src, meta, metrics)
        return rows

    build.render(config, measure)
    return results


def build_area(area, steps, viewer=True):
    if not steps:
        raise ValueError(f'缺少 {area} 的取樣')
    cut = timed_out()
    incomplete = []
    chunks = [steps[i:i + PER_PAGE] for i in range(0, len(steps), PER_PAGE)]
    for n, chunk in enumerate(chunks, 1):
        page = os.path.join(PAGES, f'{area}-{n}')
        os.makedirs(page, exist_ok=True)
        for s in chunk:
            for mode in ('light', 'dark'):
                src = os.path.join(REC, f"{s['key']}-{mode}")
                dst = os.path.join(page, f"{s['key']}-{mode}")
                # 上一次留下的同一段先拿掉：這次沒錄到（測試失敗）的照「沒有錄到」列，
                # 不拿舊的錄影冒充這一次的。
                if os.path.isdir(dst):
                    shutil.rmtree(dst)
                if os.path.isdir(src):
                    shutil.move(src, dst)
        config = {
            'title': f'{area} 第 {n}/{len(chunks)} 頁',
            'recordings': page,
            'designs': [{'key': s['key'], 'name': s['label']} for s in chunk],
            'phases': PHASES,
            'notes': NOTES,
            'limitMs': page_limit(page, chunk),
        }
        cfg = os.path.join(page, 'config.json')
        with open(cfg, 'w', encoding='utf-8', newline='\n') as f:
            json.dump(config, f, ensure_ascii=False, indent=1)
        rendered = render_survey(config) if viewer else None
        for s in chunk:
            for mode in ('light', 'dark'):
                rec = os.path.join(page, f"{s['key']}-{mode}")
                if ((s['key'], mode) in cut or
                        not os.path.isfile(os.path.join(rec, 'meta.json')) or
                        (viewer and not os.path.isfile(os.path.join(rec, 'frames.rgba')))):
                    incomplete.append(f"{s['key']}-{mode}")
                    continue
                # 錄到等待上限就停的步驟，最後一格切在動畫中間，不看跳變。
                try:
                    found = rendered[rec] if viewer else jumps.analyze(rec)
                except FileNotFoundError:
                    incomplete.append(f"{s['key']}-{mode}")
                    continue
                with open(os.path.join(rec, 'jumps.json'), 'w', encoding='utf-8', newline='\n') as f:
                    json.dump(found, f, ensure_ascii=False)
                for j in found:
                    print(jumps.describe(f"{area}/{s['key']}-{mode}", j), flush=True)
        for s in chunk:
            for mode in ('light', 'dark'):
                raw = os.path.join(page, f"{s['key']}-{mode}", 'frames.rgba')
                if os.path.isfile(raw):
                    os.remove(raw)
        if viewer:
            print(f'PAGE {area}-{n}', os.path.join(page, 'viewer', 'page.html'), flush=True)
    if incomplete:
        raise ValueError(f"缺少完整畫面取樣：{', '.join(incomplete)}")


def overview_metrics(path):
    with open(path, encoding='utf-8') as f:
        meta = json.load(f)
    return {'costs': meta['costs'], 'phases': meta['phases'], 'moving': meta.get('moving'),
            'tapMs': meta.get('tapMs'), 'responseMs': response_ms(meta)}


def overview():
    rows = []
    order = ['tabs', 'launch', 'launch2', 'shelf', 'book', 'reader', 'search', 'explore',
             'download', 'sources', 'mine', 'mine2']
    pages = [p for p in os.listdir(PAGES)
             if os.path.isdir(os.path.join(PAGES, p)) and p.rsplit('-', 1)[-1].isdigit()
             and p.rsplit('-', 1)[0] in order]
    for page in sorted(pages, key=lambda p: (order.index(p.rsplit('-', 1)[0]), int(p.rsplit('-', 1)[1]))):
        cfg_path = os.path.join(PAGES, page, 'config.json')
        if not os.path.isfile(cfg_path):
            continue
        with open(cfg_path, encoding='utf-8') as f:
            cfg = json.load(f)
        for d in cfg['designs']:
            row = {'page': page, 'key': d['key'], 'label': d['name']}
            for mode in ('light', 'dark'):
                meta_path = os.path.join(PAGES, page, f"{d['key']}-{mode}", 'meta.json')
                if os.path.isfile(meta_path):
                    row[mode] = overview_metrics(meta_path)
                    jumps_path = os.path.join(PAGES, page, f"{d['key']}-{mode}", 'jumps.json')
                    if os.path.isfile(jumps_path):
                        with open(jumps_path, encoding='utf-8') as f:
                            row[mode]['jumps'] = json.load(f)
            rows.append(row)
    # 還在錄、還沒做成頁面的步驟（錄影資料夾裡的 meta.json）也列進來。
    done = {r['key'] for r in rows}
    if os.path.isfile(os.path.join(REC, 'survey-manifest.jsonl')):
        for s in manifest():
            if s['key'] in done:
                continue
            row = {'page': f"{s['area']}-錄影中", 'key': s['key'], 'label': s['label']}
            for mode in ('light', 'dark'):
                meta_path = os.path.join(REC, f"{s['key']}-{mode}", 'meta.json')
                if os.path.isfile(meta_path):
                    row[mode] = overview_metrics(meta_path)
            rows.append(row)
    out =os.path.join(PAGES, 'overview.json')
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
            area = row['page'].rsplit('-', 1)[0]
            for mode in ('light', 'dark'):
                key = (f"{area}/{row['key']}", mode)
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
    elif sys.argv[1:] == ['--overview']:
        overview()
    else:
        steps = manifest()
        for area in sys.argv[1:]:
            build_area(area, [s for s in steps if s['area'] == area],
                       viewer=os.environ.get('SURVEY_OUTPUT', 'viewer') == 'viewer')
