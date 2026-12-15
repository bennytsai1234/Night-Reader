"""比較 120 Hz 模擬器的正文快滑紀錄，並列相同手勢期間的系統更新間隔。

python tool/phone_trace/reader_scroll_report.py <一個或多個場景資料夾>
每個資料夾放 scene.sh 錄的 scene-r-scroll-輪次.pftrace。套件名由 NR_PACKAGE 指定。
"""
import argparse
import os
from pathlib import Path

os.environ.setdefault('NR_PACKAGE', 'com.inkpage.reader.debug')

from hitches import find
from trace_common import BEAT_MS, Trace


def summarize(path):
    trace = Trace(str(path))
    try:
        events, hitches, shown, _ = find(trace)
        starts = [event.ts for event in events if 'ACTION_DOWN' in event.name]
        ticks = [row.ts for row in trace.q(
            "select ts from slice where name like 'onComposerHalVsync %' order by ts"
        )]
        # r-scroll 每次手勢後停 1.5 秒。只比按下起 1.3 秒，避開下次手勢與靜止尾段。
        window = 1_300_000_000
        if len(starts) != 3 or not shown:
            raise ValueError(f'{path}：需要三次滑動與可見的畫面')
        intervals = []
        for start in starts:
            gaps = [(b - a) / 1e6 for a, b in zip(ticks, ticks[1:])
                    if start <= a < start + window]
            if not gaps or ticks[-1] < start + window:
                raise ValueError(f'{path}：缺少完整的系統更新訊號')
            intervals.extend(gaps)
        return (
            shown,
            sum(h.extra == 1 for h in hitches),
            sum(h.extra >= 2 for h in hitches),
            len(intervals),
            sum(gap > 1.5 * BEAT_MS for gap in intervals),
        )
    finally:
        trace.tp.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folders', nargs='+', type=Path)
    args = parser.parse_args()
    print('資料夾\t輪次\t顯示幀數\t多停一拍\t多停兩拍以上\t系統間隔數\t超過12.5毫秒')
    for folder in args.folders:
        traces = sorted(folder.glob('scene-r-scroll-*.pftrace'))
        if not traces:
            parser.error(f'{folder} 找不到正文快滑紀錄')
        rows = []
        for path in traces:
            row = summarize(path)
            rows.append(row)
            print(folder, path.stem.split('-')[-1], *row, sep='\t', flush=True)
        print(folder, '合計', *map(sum, zip(*rows)), sep='\t', flush=True)


if __name__ == '__main__':
    main()
