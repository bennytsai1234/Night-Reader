"""把 Dart CPU 取樣對到 Perfetto 追蹤裡卡一下的那幾幀：每一處列出它的時間範圍裡主 isolate 在跑哪些函式。

`scene.sh` 設 `NR_CPU=1` 錄的場景會多一份 `scene-名稱.cpu.json`（`cpu_scene.dart` 寫的，時刻是
CLOCK_MONOTONIC 微秒），這裡用追蹤裡的時鐘快照換成追蹤的時間。時間範圍是 `Hitch.window`：
前面排隊三幀的主執行緒開始，到晚到這一幀做完。限速時取樣器自己也搶不到 CPU，取樣數只有
主執行緒實際在跑的三分之一左右（時刻是對的），所以只列各函式佔取樣的比例，時間看追蹤。

用法：python tool/phone_trace/cpu_frames.py scene-x.pftrace scene-x.cpu.json
"""
import json
import sys
from collections import Counter

from hitches import find
from trace_common import Trace


def app(name):
    return name.endswith(' [app]')


def main():
    t = Trace(sys.argv[1])
    data = json.load(open(sys.argv[2]))
    snap = t.q("""select clock_name, clock_value from clock_snapshot
     where snapshot_id = (select min(snapshot_id) from clock_snapshot)""")
    clocks = {r.clock_name: r.clock_value for r in snap}
    offset = clocks['BOOTTIME'] - clocks['MONOTONIC']
    samples = [(s['t'] * 1000 + offset, s['s']) for s in data['samples']]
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
