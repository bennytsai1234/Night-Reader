"""把 `test/support/frame_recording.dart` 錄下的候選做成逐格錄影頁。

    python tool/frame_viewer/build.py <設定檔.json>

設定檔格式見 `tool/frame_viewer/example.json`。Linux 預設使用此工作目錄最近一次單段錄影，
做完頁面清掉已用的原始畫面。用 FRAME_VIEW_KEEP=1 保留，或用 recordings 指定來源。
輸出在錄影資料夾的 `viewer/`：`page.html`、每段候選一張拼圖（每格一小張，
一列 16 格）與 `data.png`（每格的量測編成 PNG，頁面用 canvas 讀回）。頁面
引用的圖都是絕對路徑：把 `page.html` 的內容整份先交給 html_preview 看一次、
取它回報的高度，再交給 html_render，T3 會把圖內嵌進去，在對話裡直接逐格
播放。

候選與檔名：每個候選（`designs`，含「目前」當對照）配上每個變化
（`variants`，例如兩種間隔；`fixed` 的候選不分變化），淺色、深色各錄一段，
名稱是「<候選>-<變化>-<light|dark>」。量測依候選與淺深各存一份：頁面切淺深時
幀數、階段、畫面變化、深淺、主執行緒時間、回收記憶體與建字貼圖都換成正在看的
那一段錄影，兩段幀數不同時照各自的長度播。頁面上的段落名稱、各段說明（可依候選
不同，`{variant}` 換成變化的 value、`{欄位}` 換成候選的同名欄位）、要畫深淺
的位置（手機邏輯座標）與跳轉按鈕都在設定檔裡。`limitMs` 是電腦上動畫中一格的上限，
不給時是 8（ADR 0036）；主執行緒那排每格量到多少就和它比，不換算成手機。錄影時資料庫和 App 一樣
在另一個 isolate（`setUpApp` 的 `databaseInIsolate`），SQL 不在主執行緒那排裡。錄影時開了 `FRAME_GC=1`，
頁面多一排「回收記憶體」，照量到的毫秒顯示。錄影時量了建字貼圖（`meta.json` 的 `glyph`，用
`tool/flutter_test.sh --enable-impeller --enable-vmservice` 錄、每格拍畫面時記下繪製執行緒把新字
畫進字貼圖的時間），頁面多一排「建字貼圖」：不在主執行緒，和主執行緒那排分開看。每格
也記下重建了幾個元件（`meta.json` 的 `rebuilt`），頁面多一排「重建元件數」；舊的錄影
沒有這個欄位，不畫那一排。

需要 ffmpeg、numpy 與 Pillow。量測與資料組裝可以用 `python
tool/frame_viewer/build_test.py` 單獨測（只用標準函式庫）。
"""
import json
import math
import os
import subprocess
import sys
from pathlib import Path

from diagnose import response_ms
from recording import checked_rgba

HERE = os.path.dirname(os.path.abspath(__file__))
COLS = 16
PAGE_WIDTH, PHONE_GAP, MAX_TILE = 728, 12, 168
# 和上一格比，任何一個顏色差超過這個值的像素才算變了。錄下的是沒有壓縮的
# 原始像素，沒有雜訊；呼吸這類慢慢變的動畫每格只差一兩階，門檻要是 0 才看得到。
CHANGE_THRESHOLD = 0


def candidate_names(config):
    variants = config.get('variants') or [None]
    for design in config['designs']:
        for variant in ([None] if design.get('fixed') else variants):
            base = design['key'] + (f"-{variant['key']}" if variant else '')
            for theme in ('light', 'dark'):
                yield base, theme


def luminance(frame, x, y):
    import numpy as np
    patch = frame[max(0, y - 1):y + 2, max(0, x - 1):x + 2, :3].reshape(-1, 3)
    return float((patch @ np.array([0.299, 0.587, 0.114])).mean())


def measure(src, meta, spots):
    """一段錄影每格與上一格差幾個像素、要畫深淺的位置各差多少。"""
    import numpy as np
    w, h = meta['width'], meta['height']
    frames = np.memmap(checked_rgba(src, meta), np.uint8, 'r').reshape(-1, h, w, 4)
    rows = []
    previous = None
    for frame in frames:
        rgb = frame[:, :, :3].astype(np.int16)
        change = 0 if previous is None else int((np.abs(rgb - previous).max(axis=2) > CHANGE_THRESHOLD).sum())
        previous = rgb
        row = [change]
        if spots:
            bg = luminance(frame, *spots['background'])
            row += [round(abs(bg - luminance(frame, p['x'], p['y']))) for p in spots['points']]
        rows.append(row)
    return rows


def data_entry(meta, rows):
    """網頁要的一段量測：這一段自己的幀數與每格資料。"""
    n = len(rows)
    phases, costs = meta.get('phases'), meta.get('costs')
    if not n or any(not isinstance(values, list) or len(values) != n for values in (phases, costs)):
        raise ValueError(f'錄影幀數有誤，畫面、階段與主執行緒時間須同樣多且非空（畫面 {n} 格）')
    return {
        'n': n,
        'tapMs': meta.get('tapMs'),
        'responseMs': response_ms(meta),
        'phases': phases,
        'costs': costs,
        'moving': meta.get('moving', [])[:n],
        'frameMs': meta.get('frameMs', 16),
        'gcNew': meta.get('gcNew', [])[:n],
        'gcOld': meta.get('gcOld', [])[:n],
        'glyph': meta.get('glyph', [])[:n],
        'rebuilt': meta.get('rebuilt', [])[:n],
        'frames': rows,
    }


def scan(config, recordings):
    """設定檔裡每一段有錄影的候選：候選、淺深、資料夾與 meta。"""
    found = []
    missing_dark = []
    interval = None
    for base, theme in candidate_names(config):
        src = os.path.join(recordings, f'{base}-{theme}')
        meta_path = os.path.join(src, 'meta.json')
        if not os.path.isfile(meta_path):
            if theme == 'light':
                sys.exit(f'缺少錄影：{src}')
            missing_dark.append(src)
            continue
        with open(meta_path, encoding='utf-8') as f:
            meta = json.load(f)
        # 所有候選共用一條時間軸，舊錄影每格預設 16 毫秒。
        step = meta.get('frameMs', 16)
        if type(step) not in (int, float) or not math.isfinite(step) or step <= 0:
            sys.exit(f'取樣間隔無效：{src} ({step})')
        if interval is not None and interval != step:
            sys.exit(f'取樣間隔不同：{src} ({step} ms，預期 {interval} ms)')
        interval = step
        found.append((base, theme, src, meta))
    if missing_dark and any(theme == 'dark' for _, theme, _, _ in found):
        sys.exit('缺少深色錄影：' + '、'.join(missing_dark))
    return found


def collect(found, spots, rows_of=measure):
    """候選 → 淺色、深色各自一份量測；切換淺深時頁面換成正在看的那一份。"""
    data = {}
    for base, theme, src, meta in found:
        data.setdefault(base, {})[theme] = data_entry(meta, rows_of(src, meta, spots))
    return data


def sprite(path, meta, tile, out):
    rows = math.ceil(len(meta['phases']) / COLS)
    subprocess.run(
        ['ffmpeg', '-loglevel', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgba',
         '-s', f"{meta['width']}x{meta['height']}", '-i', path,
         '-vf', f'scale={tile[0]}:{tile[1]},tile={COLS}x{rows}', '-frames:v', '1',
         '-c:v', 'libwebp', '-quality', '60', out],
        check=True)


def encode_data(data, out):
    from PIL import Image
    raw = json.dumps(data, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    # 前兩個像素放長度，之後每個像素的 RGB 各放一個位元組，A 固定 255（不透明
    # 的像素讀回來不會被預乘改掉）。
    payload = len(raw).to_bytes(4, 'big') + b'\0\0' + raw
    side = math.ceil(math.sqrt(math.ceil(len(payload) / 3)))
    payload += b'\0' * (side * side * 3 - len(payload))
    Image.frombytes('RGB', (side, side), payload).convert('RGBA').save(out, optimize=True)


def default_recordings():
    if sys.platform == 'linux':
        if os.environ.get('NR_SURVEY_ROOT'):
            return os.path.join(os.environ['NR_SURVEY_ROOT'], 'tmp', 'night-reader-frames')
        latest = Path(__file__).resolve().parents[2] / '.local' / 'last-recording'
        if not latest.is_file():
            raise SystemExit('找不到這個工作目錄的錄影，請在設定檔指定 recordings。')
        return latest.read_text(encoding='utf-8').strip()
    return os.path.join(os.environ.get('TEMP') or os.environ.get('TMPDIR') or '/tmp',
                        'night-reader-frames')


def render(config, rows_of=measure):
    recordings = config.get('recordings') or default_recordings()
    out_dir = os.path.join(recordings, 'viewer')
    os.makedirs(out_dir, exist_ok=True)
    count = len(config['designs'])
    tile_w = min(MAX_TILE, (PAGE_WIDTH - PHONE_GAP * (count - 1)) // count)
    found = scan(config, recordings)
    data = collect(found, config.get('spots'), rows_of)
    sprites, tile = {}, None
    for base, theme, src, meta in found:
        name = f'{base}-{theme}'
        w, h = meta['width'], meta['height']
        tile = (tile_w, round(tile_w * h / w / 2) * 2)
        raw = os.path.join(src, 'frames.rgba')
        out = os.path.join(out_dir, f'{name}.webp')
        sprite(raw, meta, tile, out)
        sprites[name] = out.replace('\\', '/')
        print(name, len(data[base][theme]['frames']), 'frames', os.path.getsize(out) // 1024, 'KB')
    data_png = os.path.join(out_dir, 'data.png')
    encode_data(data, data_png)
    page_config = {k: config[k] for k in
                   ('designs', 'variants', 'phases', 'notes', 'spots', 'jumps', 'end', 'limitMs', 'start')
                   if k in config}
    page_config['tile'] = tile
    with open(os.path.join(HERE, 'template.html'), encoding='utf-8') as f:
        html = f.read()
    for key, value in {
        '/*TITLE*/': config.get('title', '動畫儀表板'),
        '/*CONFIG*/': json.dumps(page_config, ensure_ascii=False),
        '/*SPRITES*/': json.dumps(sprites, ensure_ascii=False, indent=0),
        '/*DATA_PNG*/': json.dumps(data_png.replace('\\', '/')),
    }.items():
        html = html.replace(key, value)
    page = os.path.join(out_dir, 'page.html')
    with open(page, 'w', encoding='utf-8', newline='\n') as f:
        f.write(html)
    print(page, len(html), 'chars')
    # 整批錄影由 make_pages 在跳變分析完成後清理，明確指定的來源留給呼叫端。
    if (sys.platform == 'linux' and not config.get('recordings')
            and not os.environ.get('NR_SURVEY_ROOT') and os.environ.get('FRAME_VIEW_KEEP') != '1'):
        for _, _, src, _ in found:
            os.remove(os.path.join(src, 'frames.rgba'))


if __name__ == '__main__':
    with open(sys.argv[1], encoding='utf-8') as f:
        render(json.load(f))
