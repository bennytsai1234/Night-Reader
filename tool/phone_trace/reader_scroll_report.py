"""比較 120 Hz 模擬器的正文快滑紀錄，並列相同手勢期間的系統更新間隔。

python tool/phone_trace/reader_scroll_report.py <一個或多個場景資料夾>
預設讀 scene-r-scroll-輪次.pftrace，連續向前甩以 --scene r-forward 分開量。
"""
import argparse
from bisect import bisect_right
import os
from pathlib import Path

os.environ.setdefault('NR_PACKAGE', 'com.inkpage.reader.debug')

from hitches import find
from trace_common import BEAT_MS, Trace


def breakdown(hitches, ticks):
    """同一處可同時遇到多項延遲。沒有對到 App 幀時不推測哪段工作超時。"""
    main = raster = overlap = missing = 0
    for h in hitches:
        if h.extra < 2:
            continue
        if h.matched:
            main += max(h.ui, h.this_ui, h.other) > BEAT_MS
            raster += h.ra > BEAT_MS
        else:
            missing += 1
        start = h.at - h.gap
        i = max(1, bisect_right(ticks, start))
        while i < len(ticks) and ticks[i - 1] < h.at:
            if ticks[i] - ticks[i - 1] > 1.5 * BEAT_MS:
                overlap += 1
                break
            i += 1
    return main, raster, overlap, missing


def summarize(path):
    trace = Trace(str(path))
    try:
        events, hitches, shown, _ = find(trace)
        starts = [event.ts for event in events if 'ACTION_DOWN' in event.name]
        ticks = [row.ts for row in trace.q(
            "select ts from slice where name like 'onComposerHalVsync %' order by ts"
        )]
        # 每次手勢後停 1.5 秒。只比按下起 1.3 秒，避開下次手勢與靜止尾段。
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
            *breakdown(hitches, [trace.ms(ts) for ts in ticks]),
        )
    finally:
        trace.tp.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scene', choices=('r-scroll', 'r-forward'), default='r-scroll')
    parser.add_argument('folders', nargs='+', type=Path)
    args = parser.parse_args()
    print('資料夾\t輪次\t顯示幀數\t多停一拍\t多停兩拍以上\t系統間隔數\t超過12.5毫秒'
          '\t明顯且主執行緒超時\t明顯且繪製超時\t明顯且系統更新延遲重疊\t明顯但未配對')
    for folder in args.folders:
        traces = sorted(folder.glob(f'scene-{args.scene}-*.pftrace'))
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
