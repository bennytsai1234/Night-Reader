"""逐格量按鈕中心，或從現成的原始記錄重做報告。"""
import argparse
import csv
import json
import os
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from collections import Counter
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SURVEYS = ROOT / 'test' / 'animation_survey'
AREAS = {p.name.removesuffix('_survey_test.dart'): p
         for p in sorted(SURVEYS.glob('*_survey_test.dart'))}


def replay(output, areas, dark, marked, shots):
    output.mkdir(parents=True, exist_ok=False)
    env = dict(os.environ, SURVEY_DRY='1', SURVEY_WARM='0', SURVEY_GLYPH='0',
               NR_BUTTON_SHOTS=shots, SURVEY_MODE='dark' if dark else 'light',
               NR_BUTTON_SHIFT=str(output), NR_WITH_MARKS='1' if marked else '0')
    # 沿用動畫巡檢裡各區的手勢、離線資料與字型。位移只進報告，沒有斷言。
    shell = 'bash'
    if sys.platform == 'win32' and (git := shutil.which('git.exe')):
        # PowerShell 的 bash 可能是 WSL，優先使用同一套 Git 的 Bash。
        git_bash = Path(git).parent.parent / 'bin' / 'bash.exe'
        if git_bash.is_file():
            shell = str(git_bash)
    if sys.platform != 'linux':
        env.setdefault('FLUTTER_TEST_WALL', '0')
    command = [shell, 'tool/flutter_test.sh', '-j', '1', '--run-skipped', '-t',
               'animation_survey', *(AREAS[name].relative_to(ROOT).as_posix() for name in areas)]
    print(f'量測 {output}（{"、".join(areas)}）', flush=True)
    with (output / 'replay.log').open('w', encoding='utf-8') as log:
        print('SHIFT_START', *areas, file=log, flush=True)
        with subprocess.Popen(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, encoding='utf-8') as proc:
            for line in proc.stdout:
                log.write(line)
                log.flush()
                if not line.rstrip().endswith(' available)') and (not line[:1].isdigit() or '[E]' in line):
                    print(line, end='', flush=True)
    return proc.returncode


def status(step):
    if 'missed' in step:
        return '按鈕未出現'
    if step['timeout']:
        return '未等到停止'
    if step['drag']:
        return '拖動'
    if not step['presses']:
        return '沒有按下'
    if not step['frames']:
        return '沒有取樣'
    if not any(t['end'] is not None for t in step['items']):
        return '按鈕已離場'
    return '可比對'


def complete(log, actual, requested):
    """每區在同一個測試內循序執行。舊資料沒有標記，只供離線重建。"""
    planned = []
    finished = set()
    started = None
    if log.is_file():
        with log.open(encoding='utf-8') as source:
            for line in source:
                if line.startswith('SHIFT_START '):
                    if started is not None or finished:
                        return False
                    started = set(line.split()[1:])
                elif line.startswith('SHIFT_DONE '):
                    keys = line.split()[1:]
                    if not keys:
                        return False
                    area = keys[0].split('/')[0]
                    if area in finished or any(not k.startswith(area + '/') for k in keys):
                        return False
                    finished.add(area)
                    planned.extend(keys)
    if started is None and requested is None and not finished:
        return True
    return (planned == actual and len(set(planned)) == len(planned)
            and (started is None or started == finished)
            and (requested is None or set(requested) == finished))


def report(root, expected=None, shots=()):
    files = sorted(root.rglob('steps.jsonl'))
    if not files:
        print('找不到操作記錄', file=sys.stderr)
        return 1
    # 原始紀錄可能在程序中斷時只寫了半行。讀完才替換舊報表。
    with TemporaryDirectory(dir=root) as temp:
        dest = Path(temp)
        try:
            result = write_tables(root, dest, files, expected, shots)
        except (ValueError, KeyError, TypeError, OSError) as error:
            print(f'無法重建操作記錄：{error}', file=sys.stderr)
            return 1
        for table in dest.glob('*.tsv'):
            table.replace(root / table.name)
        return result


def write_tables(root, dest, files, expected, shots):
    counts = Counter()
    missing = {(folder, area) for folder, areas in (expected or {}).items() for area in areas}
    for log in root.rglob('replay.log'):
        if not log.with_name('steps.jsonl').exists():
            with log.open(encoding='utf-8') as source:
                if source.readline().startswith('SHIFT_START '):
                    folder_path = log.parent.relative_to(root)
                    missing.add((str(folder_path), '全部'))
    pending_shots = set(shots)
    errors = []
    with (dest / 'actions.tsv').open('w', encoding='utf-8', newline='') as actions, \
            (dest / 'shifts.tsv').open('w', encoding='utf-8', newline='') as shifts, \
            (dest / 'positions.tsv').open('w', encoding='utf-8', newline='') as positions:
        steps = csv.writer(actions, delimiter='\t')
        rows = csv.writer(positions, delimiter='\t')
        changes = csv.writer(shifts, delimiter='\t')
        common = ['資料夾', '區域', '步驟', '操作']
        steps.writerow(common + ['狀態', '按下次數', '取樣格數', '最後按下的項目', '可比按鈕數', '位移按鈕數', '位移文字圖示數',
                                 '按下前', '最後一格'])
        header = common + ['按鈕', '按下', '對象', '起點X', '起點Y', '最大水平', '最大垂直',
                           '最後水平', '最後垂直', '最遠格', '最遠畫面', '按下前', '最後一格']
        rows.writerow(header)
        changes.writerow(header)
        for path in files:
            folder = path.parent.relative_to(root)
            lines = path.read_text(encoding='utf-8').splitlines()
            if not lines:
                errors.append(f'{folder} 沒有操作記錄')
            actual = []
            for line in lines:
                s = json.loads(line)
                if 'missed' not in s:  # 找不到按鈕的註記沿用步驟代號，不是另一次操作
                    actual.append(f"{s['area']}/{s['key']}")
                state = status(s)
                counts[state] += 1
                missing.discard((str(folder), s['area']))
                if state in ('按鈕未出現', '未等到停止', '沒有取樣'):
                    errors.append(f"{folder}/{s['area']}/{s['key']} {state}")
                prefix = [str(folder), s['area'], s['key'], s.get('label') or s['missed']]
                items = s.get('items', [])
                buttons = [t for t in items if 'text' not in t]
                target = next((t['name'] for t in buttons if t['pressed']), '')
                comparable = [t for t in buttons if t['end'] is not None]
                shifted = [t for t in comparable if t['peak']]
                labels = [t for t in items if 'text' in t and t['end'] is not None and t['peak']]
                if state == '可比對':
                    if shifted:
                        counts['按鈕位移'] += 1
                    elif labels:
                        counts['只有文字或圖示位移'] += 1

                images = set()
                for i in s.get('images', []):
                    png = path.parent / f"{s['key']}-{i}.png"
                    if png.is_file() and png.stat().st_size:
                        images.add(i)
                if s['key'] in shots and 'missed' not in s:
                    required = {0, s['frames']}
                    required.update(t['peak'] for t in items if t['end'] is not None and t['peak'])
                    if not required.issubset(images):
                        errors.append(f"{folder}/{s['key']} 指定截圖不完整")
                    pending_shots.discard(s['key'])

                def image(frame):
                    if frame in images:
                        return (folder / f"{s['key']}-{frame}.png").as_posix()
                    return ''

                steps.writerow(prefix + [state, s.get('presses', 0), s.get('frames', 0), target,
                                         len(comparable), len(shifted), len(labels), image(0), image(s.get('frames'))])
                if state != '可比對':
                    continue
                for t in items:
                    start = [round(v, 3) for v in t['start']]
                    end = ['離場', '離場'] if t['end'] is None else [round(v, 3) for v in t['end']]
                    axes = [round(v, 3) for v in t['axes']]
                    row = prefix + [t['name'], '是' if t['pressed'] else '', t.get('text', '按鈕'),
                                    *start, *axes, *end, t['peak'], image(t['peak']) if t['peak'] else '',
                                    image(0), image(s['frames'])]
                    rows.writerow(row)
                    if t['end'] is not None and t['peak']:
                        changes.writerow(row)
            requested = None if expected is None else expected.get(str(folder), [])
            if not complete(path.with_name('replay.log'), actual, requested):
                errors.append(f'{folder} 操作缺漏、重複或順序不符')
    print('　'.join(f'{k} {v}' for k, v in counts.items()))
    print(f'位移清單 {root / "shifts.tsv"}')
    print(f'操作清單 {root / "actions.tsv"}\n位置與畫面 {root / "positions.tsv"}')
    print('位置用邏輯像素，向右、向下為正。位移包含正常動畫，需要對照畫面時用 --shots 指定步驟重跑。')
    for folder, area in sorted(missing):
        errors.append(f'{folder}/{area} 沒有操作記錄')
    for key in sorted(pending_shots):
        errors.append(f'找不到指定截圖步驟 {key}')
    for error in errors:
        print(error, file=sys.stderr)
    return int(bool(errors))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('areas', nargs='*', help='預設全區，可指定 ' + '、'.join(AREAS))
    parser.add_argument('--dark', action='store_true', help='深色畫面')
    parser.add_argument('--shots', default='', help='保留指定步驟按下前、位移最遠及結束時的畫面，步驟代號以逗號分隔')
    target = parser.add_mutually_exclusive_group()
    target.add_argument('--output', type=Path, help='全新的輸出目錄')
    target.add_argument('--report', type=Path, help='只從指定目錄的原始記錄重做報告')
    args = parser.parse_args()
    if args.report:
        if args.areas or args.dark or args.shots:
            parser.error('--report 只重建現有報表，不能指定重播區域、配色或截圖')
        return report(args.report.resolve())
    areas = list(dict.fromkeys(args.areas or AREAS))
    for name in areas:
        if name not in AREAS:
            parser.error(f'沒有這個區域 {name}')
    root = (args.output or ROOT / '.local' / 'button-shift' /
            datetime.now().strftime('%Y%m%d-%H%M%S')).resolve()
    if root.exists():
        parser.error(f'請指定全新的目錄，保留既有記錄 {root}')
    shots = {k.strip() for k in args.shots.split(',') if k.strip()}
    selection = ','.join(sorted(shots))
    expected = {'app': areas}
    result = replay(root / 'app', areas, args.dark, False, selection)
    if 'reader' in areas:
        expected['marks'] = ['reader']
        marked = replay(root / 'marks', ['reader'], args.dark, True, selection)
        result = result or marked
    summary = report(root, expected, shots)
    if result:
        print('部分量測未完成，請查看 replay.log', file=sys.stderr)
    return result or summary


if __name__ == '__main__':
    sys.exit(main())
