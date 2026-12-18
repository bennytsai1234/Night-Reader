"""逐格量按鈕中心，或從現成的原始記錄重做報告。"""
import argparse
import csv
import json
import os
import subprocess
import sys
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
    command = (['bash', 'tool/flutter_test.sh'] if sys.platform == 'linux'
               else ['flutter', 'test', '-r', 'expanded'])
    command.extend(['-j', '1', '--run-skipped', '-t', 'animation_survey',
                    *(str(AREAS[name]) for name in areas)])
    print(f'量測 {output}（{"、".join(areas)}）', flush=True)
    with (output / 'replay.log').open('w', encoding='utf-8') as log:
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


def report(root):
    files = sorted(root.rglob('steps.jsonl'))
    if not files:
        print('找不到操作記錄', file=sys.stderr)
        return 1
    counts = Counter()
    with (root / 'actions.tsv').open('w', encoding='utf-8', newline='') as actions, \
            (root / 'shifts.tsv').open('w', encoding='utf-8', newline='') as shifts, \
            (root / 'positions.tsv').open('w', encoding='utf-8', newline='') as positions:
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
            for line in path.read_text(encoding='utf-8').splitlines():
                s = json.loads(line)
                state = status(s)
                counts[state] += 1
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

                def image(frame):
                    if frame in s.get('images', []):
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
    print('　'.join(f'{k} {v}' for k, v in counts.items()))
    print(f'位移清單 {root / "shifts.tsv"}')
    print(f'操作清單 {root / "actions.tsv"}\n位置與畫面 {root / "positions.tsv"}')
    print('位置用邏輯像素，向右、向下為正。位移包含正常動畫，需要對照畫面時用 --shots 指定步驟重跑。')
    return 0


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
        return report(args.report.resolve())
    areas = list(dict.fromkeys(args.areas or AREAS))
    for name in areas:
        if name not in AREAS:
            parser.error(f'沒有這個區域 {name}')
    root = (args.output or ROOT / '.local' / 'button-shift' /
            datetime.now().strftime('%Y%m%d-%H%M%S')).resolve()
    if root.exists():
        parser.error(f'請指定全新的目錄，保留既有記錄 {root}')
    result = replay(root / 'app', areas, args.dark, False, args.shots)
    if 'reader' in areas:
        marked = replay(root / 'marks', ['reader'], args.dark, True, args.shots)
        result = result or marked
    summary = report(root)
    if result:
        print('部分量測未完成，請查看 replay.log', file=sys.stderr)
    return result or summary


if __name__ == '__main__':
    sys.exit(main())
