"""逐拍量整段快滑，另列每次手勢到下一張畫面及每次繪製的時間。

NR_PACKAGE=com.inkpage.reader.debug python reader_raster_report.py <追蹤目錄> <新輸出目錄>
回傳 0 代表時序通過，1 是有超時，2 是資料不足。排程時間來自 Android 客體，
不等於顯示卡工作時間，不能從繪製次數推算停頓次數。
"""
import argparse
from bisect import bisect_left, bisect_right
import csv
import math
import os
from pathlib import Path
import sys

from perfetto.trace_processor import TraceProcessorException

os.environ.setdefault('NR_PACKAGE', 'com.inkpage.reader.debug')

from trace_common import BEAT_MS, Trace

# 120 Hz 每拍是 8,333,333 又 1/3 奈秒，容許時間戳整數化的最後一奈秒。
BEAT_NS = math.ceil(BEAT_MS * 1e6)
NAMES = ('CreateGlyphAtlas', 'BulkUpdateAtlasBitmap', 'UpdateAtlasBitmap',
         'RenderPassGLES::EncodeCommandsInReactor', 'eglSwapBuffers')


class Intervals:
    """同類工作取聯集，巢狀事件不重複計算。單位為奈秒。"""

    def __init__(self, pairs):
        self.spans = []
        for a, b in sorted(pairs, key=lambda pair: pair[0]):
            if b <= a:
                continue
            if self.spans and self.spans[-1][1] >= a:
                self.spans[-1][1] = max(self.spans[-1][1], b)
            else:
                self.spans.append([a, b])
        self.ends = [b for _, b in self.spans]

    def overlap(self, a, b):
        for i in range(bisect_left(self.ends, a), len(self.spans)):
            lo, hi = self.spans[i]
            if lo >= b:
                break
            if hi > a:
                yield max(a, lo), min(b, hi)

    def duration(self, a, b):
        return sum(hi - lo for lo, hi in self.overlap(a, b))

    def outside(self, a, b, excluded):
        return self.duration(a, b) - sum(
            self.duration(lo, hi) for lo, hi in excluded.overlap(a, b))


def intervals(shown, starts, ticks):
    """由第一個按下到最後一次呈現，換手勢也不切斷相鄰兩幀。"""
    times = [x for x in shown if x >= starts[0]]
    if len(times) < 2 or not ticks or ticks[0] > starts[0] or ticks[-1] < times[-1]:
        raise ValueError('缺少完整的顯示或系統更新訊號')
    if any(b <= a for a, b in zip(times, times[1:])):
        raise ValueError('畫面時間未遞增')
    # 每次按下到下一張另列，第二、三次可能還在前次慣性中，不能重複加進幀數。
    for i, start in enumerate(starts):
        index = bisect_left(times, start)
        if index == len(times) or (i+1 < len(starts) and times[index] >= starts[i+1]):
            raise ValueError('手勢後沒有可見畫面')
        yield i+1, '按下至下一張', start, times[index]
    for a, b in zip(times, times[1:]):
        yield bisect_right(starts, b), '畫面間隔', a, b


def analyse(trace, name, draws_out, edges_out):
    events = trace.q(f"""select s.ts,s.name from slice s join thread_track t
      on t.id=s.track_id where t.utid={trace.main} and s.depth=0 and
      (s.name like 'dispatchInputEvent MotionEvent ACTION_DOWN%' or
       s.name like 'dispatchInputEvent MotionEvent ACTION_UP%') order by s.ts""")
    if ['ACTION_DOWN' in e.name for e in events] != [True, False]*3:
        raise ValueError('需要三次完整手勢')
    starts = [e.ts for e in events[::2]]
    shown = trace.shown()
    seen = [frame.at for frame in shown]
    if not seen or seen[-1] <= events[-1].ts:
        raise ValueError('最後一次放開後缺少畫面')
    ticks = [r.ts for r in trace.q(
        "select ts from slice where name like 'onComposerHalVsync %' order by ts")]
    draws = trace.draws()
    # 依系統收下的畫面配對。取不到時保留原間隔，不以時間最近的一幀代替。
    frame_map = trace.frame_map(shown, trace.begin_frames(), draws)
    gaps = late = multiple = 0
    for i, kind, a, b in intervals(seen, starts, ticks):
        count = bisect_right(ticks, b) - bisect_right(ticks, a)
        if kind == '畫面間隔':
            gaps += 1
            late += b-a > BEAT_NS
            multiple += count >= 2
        begin, draw = frame_map[b]
        edges_out.writerow([name, i, kind, trace.ms(a), trace.ms(b), (b-a)/1e6,
                            int(b-a > BEAT_NS), count,
                            begin.dur/1e6 if begin else '',
                            trace.ms(draw.ts) if draw else ''])
    lo, hi = bisect_right(ticks, starts[0])-1, bisect_left(ticks, seen[-1])
    hz = (hi-lo)*1e9 / (ticks[hi]-ticks[lo])
    cpu = Intervals((r.ts, r.ts+r.dur) for r in trace.q(
        f'select ts,dur from sched where utid={trace.raster} and dur>0'))
    phases = [Intervals((r.ts, r.ts+r.dur)
                        for r in trace.slices(trace.raster, kind)) for kind in NAMES]
    excluded = Intervals(phases[0].spans + phases[-1].spans)
    n = slow = glyph_heavy = over = scheduled = 0
    for draw in draws:
        a, b = draw.ts, draw.ts+draw.dur
        if a < starts[0] or a > seen[-1]:
            continue
        if b <= a:
            raise ValueError('繪製記錄不完整')
        glyph, bulk, append, render, swap = [p.duration(a, b) for p in phases]
        active = cpu.duration(a, b)
        outside = cpu.outside(a, b, phases[0])
        without_swap = cpu.outside(a, b, excluded)
        draws_out.writerow([name, bisect_right(starts, a), trace.ms(a),
                            *[t/1e6 for t in (draw.dur, glyph, bulk, append,
                                             render, swap, outside, without_swap)]])
        n += 1
        scheduled += active
        slow += draw.dur > 4 * BEAT_MS * 1e6
        glyph_heavy += draw.dur > 4 * BEAT_MS * 1e6 and 2*glyph > draw.dur
        over += outside > BEAT_NS
    if not n or not scheduled:
        raise ValueError('缺少繪製或排程資料')
    return [name, hz, gaps, late, multiple, n, slow, glyph_heavy, over]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('out', type=Path)
    args = parser.parse_args(argv)
    args.out.mkdir(parents=True, exist_ok=False)
    status = 0
    with (args.out/'draws.tsv').open('x', encoding='utf-8', newline='') as d, \
         (args.out/'edges.tsv').open('x', encoding='utf-8', newline='') as e, \
         (args.out/'summary.tsv').open('x', encoding='utf-8', newline='') as s:
        draws, edges, summary = [csv.writer(f, delimiter='\t', lineterminator='\n')
                                 for f in (d, e, s)]
        draws.writerow('scene gesture start_ms draw_ms atlas_ms bulk_ms append_ms render_ms swap_ms cpu_outside_atlas_ms cpu_outside_atlas_swap_ms'.split())
        edges.writerow('scene gesture kind start_ms end_ms gap_ms over_budget refresh_signals main_ms draw_start_ms'.split())
        summary.writerow('scene hz intervals late multiple_signals draws over_four_beats glyph_majority cpu_outside_over'.split())
        for scene in ('r-forward', 'r-scroll'):
            paths = sorted(args.folder.glob(f'scene-{scene}-*.pftrace'))
            if len(paths) < 3:
                print(f'{scene} 少於三輪', file=sys.stderr)
                status = 2
            for p in paths:
                trace = None
                try:
                    trace = Trace(str(p))
                    row = analyse(trace, p.stem, draws, edges)
                    summary.writerow(row)
                    _, hz, gaps, late, multi, *_ = row
                    print(f'{p.stem} {hz:.3f} Hz，{gaps} 個間隔有 {late} 個超過一拍，'
                          f'{multi} 個橫跨至少兩次更新訊號', flush=True)
                    if round(hz) != 120:
                        status = 2
                    elif late or multi:
                        status = max(status, 1)
                except (ValueError, OSError, SystemExit, TraceProcessorException) as error:
                    print(f'{p.stem} 無法判讀：{error}', file=sys.stderr)
                    status = 2
                finally:
                    if trace is not None:
                        trace.tp.close()
    return status


if __name__ == '__main__':
    sys.exit(main())
