"""比較 120 Hz 模擬器的正文快滑紀錄，並列相同手勢期間的系統更新間隔。

python tool/phone_trace/reader_scroll_report.py <一個或多個場景資料夾>
預設讀 scene-r-scroll-輪次.pftrace，連續向前甩以 --scene r-forward 分開量。
--strict 需要每組至少三輪，各輪皆無輕微或明顯停頓。--details 另列每次的時間與系統標記。
"""
import argparse
from bisect import bisect_right
import os
from pathlib import Path
import sys

os.environ.setdefault('NR_PACKAGE', 'com.inkpage.reader.debug')

from hitches import find
from trace_common import BEAT_MS, Trace


def breakdown(hitches, ticks, *, mild=False):
    """同一處可同時遇到多項延遲。沒有對到 App 幀時不推測哪段工作超時。"""
    main = raster = overlap = missing = 0
    for h in hitches:
        if (h.extra == 1) != mild:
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


def check_motion(events, shown, window):
    """完整錄到按下、放開與滑行。缺少畫面或動畫中斷的紀錄不能驗收為零。"""
    if ['ACTION_DOWN' in e.name for e in events] != [True, False] * 3:
        raise ValueError('手勢不完整')
    for down in events[::2]:
        stop = down.ts + window
        points = [down.ts, *(s.at for s in shown if down.ts < s.at < stop), stop]
        # hitches.find 將相隔 400 毫秒以上視為兩段動畫。固定連甩的觀察期間應持續滑行。
        if any(b - a >= 400_000_000 for a, b in zip(points, points[1:])):
            raise ValueError('滑行中畫面中斷或沒有產生畫面')


def summarize(path, *, details=False, strict=False):
    trace = Trace(str(path))
    try:
        # 每次手勢後停 1.5 秒。比按下起 1.3 秒，避開下次手勢與靜止尾段。
        window = 1_300_000_000
        frames = trace.shown()
        events, hitches, shown, _ = find(
            trace, shown=frames, motion_window_ns=window if strict else 0,
        )
        if details:
            for h in hitches:
                kind = '輕微' if h.extra == 1 else '明顯'
                begin_gap = f'{h.begin_gap_ms:.2f}' if h.begin_gap_ms is not None else '未配對'
                print(f'{path} 第 {h.at:.2f} 毫秒 {kind}，顯示間隔 {h.gap:.2f}，'
                      f'對應兩幀開工間隔 {begin_gap}，系統收下至顯示 {h.latch_ms:.2f}，'
                      f'合成標記 {h.jank_type or "無資料"}', file=sys.stderr)
        starts = [event.ts for event in events if 'ACTION_DOWN' in event.name]
        ticks = [row.ts for row in trace.q(
            "select ts from slice where name like 'onComposerHalVsync %' order by ts"
        )]
        if len(starts) != 3 or not shown:
            raise ValueError('需要三次滑動與可見的畫面')
        if strict:
            check_motion(events, frames, window)
        intervals = []
        for start in starts:
            gaps = [(b - a) / 1e6 for a, b in zip(ticks, ticks[1:])
                    if start <= a < start + window]
            if not gaps or ticks[-1] < start + window:
                raise ValueError('缺少完整的系統更新訊號')
            intervals.extend(gaps)
        tick_ms = [trace.ms(ts) for ts in ticks]
        rate = 1000 * len(intervals) / sum(intervals)
        off_rate = round(rate) != 120
        if strict and off_rate:
            print(f'{path} 系統更新訊號平均 {rate:.2f} Hz', file=sys.stderr)
        return (
            shown,
            sum(h.extra == 1 for h in hitches),
            sum(h.extra >= 2 for h in hitches),
            len(intervals),
            sum(gap > 1.5 * BEAT_MS for gap in intervals),
            *breakdown(hitches, tick_ms),
            *breakdown(hitches, tick_ms, mild=True),
            int(off_rate),
        )
    finally:
        trace.tp.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--scene', choices=('r-scroll', 'r-forward'), default='r-scroll')
    parser.add_argument('--details', action='store_true', help='另列每次停頓的逐幀時間與系統合成標記')
    parser.add_argument('--strict', action='store_true', help='每組至少三輪，每輪輕微與明顯停頓均須為零')
    parser.add_argument('folders', nargs='+', type=Path)
    args = parser.parse_args()
    print('資料夾\t輪次\t顯示幀數\t多停一拍\t多停兩拍以上\t系統間隔數\t超過12.5毫秒'
          '\t明顯且主執行緒超時\t明顯且繪製超時\t明顯且系統更新延遲重疊\t明顯但未配對'
          '\t輕微且主執行緒超時\t輕微且繪製超時\t輕微且系統更新延遲重疊\t輕微但未配對'
          '\t更新頻率不符輪數')
    failed = False
    for folder in args.folders:
        traces = sorted(folder.glob(f'scene-{args.scene}-*.pftrace'))
        if not traces:
            parser.error(f'{folder} 找不到正文快滑紀錄')
        if args.strict and len(traces) < 3:
            parser.error(f'{folder} 至少需要三輪')
        rows = []
        for path in traces:
            try:
                row = summarize(path, details=args.details, strict=args.strict)
            except ValueError as error:
                parser.error(f'{path} {error}')
            if row[1] or row[2] or row[-1]:
                failed = True
            rows.append(row)
            print(folder, path.stem.split('-')[-1], *row, sep='\t', flush=True)
        print(folder, '合計', *map(sum, zip(*rows)), sep='\t', flush=True)
    if args.strict and failed:
        sys.exit('未通過，請檢查輕微停頓、明顯停頓與系統更新頻率')


if __name__ == '__main__':
    main()
