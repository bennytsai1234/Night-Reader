"""把 Dart CPU 取樣對到 Perfetto 追蹤裡卡一下的那幾幀：每一處列出它的時間範圍裡主 isolate 在跑哪些函式。

`scene.sh` 設 `NR_CPU=1` 錄的場景會多一份 `scene-名稱.cpu.json`（`cpu_scene.dart` 寫的，時刻是
CLOCK_MONOTONIC 微秒），這裡用追蹤裡的時鐘快照換成追蹤的時間。時間範圍是 `Hitch.window`：
前面排隊三幀的主執行緒開始，到晚到這一幀做完。限速時取樣器自己也搶不到 CPU，取樣數只有
主執行緒實際在跑的三分之一左右（時刻是對的），所以只列各函式佔取樣的比例，時間看追蹤。

用法：python tool/phone_trace/cpu_frames.py scene-x.pftrace scene-x.cpu.json
加 --phases 逐筆列出超過一拍的動畫回呼、排版、繪製和語意階段及函式取樣。
"""
import argparse
from bisect import bisect_left
import csv
import json
from pathlib import Path
import sys
from collections import Counter

from hitches import find
from trace_common import BEAT_NS, Trace


def app(name):
    return name.endswith(' [app]')


def samples_in_trace(t, data):
    snap = t.q("""select clock_name, clock_value from clock_snapshot
     where snapshot_id = (select min(snapshot_id) from clock_snapshot)""")
    clocks = {r.clock_name: r.clock_value for r in snap}
    offset = clocks['BOOTTIME'] - clocks['MONOTONIC']
    samples = sorted((s['t'] * 1000 + offset, s['s']) for s in data['samples'])
    if not samples:
        raise ValueError('沒有 Dart CPU 取樣')
    return samples


def phase_samples(t, samples):
    times = [ts for ts, _ in samples]
    for phase, spans in t.ui_phases():
        for span in spans:
            if span.dur <= BEAT_NS:
                continue
            left = bisect_left(times, span.ts)
            right = bisect_left(times, span.ts + span.dur)
            stacks = [stack for _, stack in samples[left:right] if stack]
            owners = Counter(n for stack in stacks for n in dict.fromkeys(stack) if app(n))
            leaf = Counter(stack[0] for stack in stacks)
            yield [phase, t.ms(span.ts), span.dur/1e6, len(stacks),
                   json.dumps(owners.most_common(6), ensure_ascii=False),
                   json.dumps(leaf.most_common(4), ensure_ascii=False)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('trace')
    parser.add_argument('samples', type=Path)
    parser.add_argument('--phases', action='store_true')
    args = parser.parse_args()
    t = Trace(args.trace)
    try:
        samples = samples_in_trace(t, json.loads(args.samples.read_text(encoding='utf-8')))
        if args.phases:
            if not t.begin_frames():
                raise ValueError('缺少主執行緒幀')
            writer = csv.writer(sys.stdout, delimiter='\t', lineterminator='\n')
            writer.writerow('phase start_ms duration_ms samples owners leaf'.split())
            writer.writerows(phase_samples(t, samples))
        else:
            print_hitches(t, samples)
    finally:
        t.tp.close()


def print_hitches(t, samples):
    _, found, _, _ = find(t)
    for h in found:
        lo, hi = h.window
        inside = [s for ts, s in samples if lo <= ts < hi]
        print(h.line)
        print(f'    取樣 {len(inside)} 個（範圍 {(hi - lo) / 1e6:.1f}ms）')
        if not inside:
            continue
        top = Counter(s[0] for s in inside if s)
        print('    最多：' + '；'.join(f'{n} {c / len(inside):.0%}' for n, c in top.most_common(4)))
        mine = Counter()
        for s in inside:
            for n in dict.fromkeys(x for x in s if app(x)):
                mine[n] += 1
        print('    夜讀：' + '；'.join(f'{n[:-6]} {c / len(inside):.0%}' for n, c in mine.most_common(6)))


if __name__ == '__main__':
    main()
