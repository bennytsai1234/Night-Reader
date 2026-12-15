"""逐拍量整段快滑，另列每次手勢到下一張畫面及每次繪製的時間。

NR_PACKAGE=com.inkpage.reader.debug python reader_raster_report.py <追蹤目錄> <新輸出目錄>
回傳 0 代表時序通過，1 是有超時，2 是資料不足。排程時間來自 Android 客體，
不等於顯示卡工作時間，不能從繪製次數推算停頓次數。
edges.tsv 的 during 欄是該區間內的實際工作，包含尚未上螢幕的工作。
離屏成像與字形準備有重疊，不能相加。draw_start_ms 才是換上該張的繪製配對。
"""
import argparse
from bisect import bisect_left, bisect_right
import csv
import os
from pathlib import Path
import sys
from statistics import median

from perfetto.trace_processor import TraceProcessorException

os.environ.setdefault('NR_PACKAGE', 'com.inkpage.reader.debug')

from trace_common import BEAT_MS, BEAT_NS, Trace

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


def phase_summary(spans, start, end):
    return duration_summary(s.dur for s in spans if start <= s.ts <= end and s.dur > 0)


def duration_summary(times):
    durations = sorted(times)
    n = len(durations)
    if not n:
        return [0, 0, 0, '', '', '', 0]
    return [n, sum(t > BEAT_NS for t in durations),
            sum(t > 4*BEAT_MS*1e6 for t in durations), median(durations)/1e6,
            durations[int(.95*n)]/1e6, durations[-1]/1e6, sum(durations)/1e6]


def snapshots(trace):
    # 同步製圖的外層包含實際成像，非同步則直接進入成像。取時間聯集，
    # 同一段工作只記一次，兩種提交方式交錯時也保留完整成本。
    return Intervals((row.ts, row.ts + row.dur)
                     for kind in ('SnapshotDisplayList (impeller)', 'DoMakeRasterSnapshot')
                     for row in trace.slices(trace.raster, kind))


def during(a, b, on_screen, snapshot, atlas, bulk, scheduled):
    """相鄰呈現之間的工作，保留整幀繪製以外的字形與排程時間。"""
    return [v / 1e6 for v in (snapshot.duration(a, b), atlas.duration(a, b),
                               atlas.outside(a, b, on_screen), bulk.duration(a, b),
                               scheduled.duration(a, b), scheduled.outside(a, b, on_screen))]


def gesture_rows(trace, events, seen):
    """保留尾段畫面時間。短滑行和可能已停穩的空檔都能追溯。"""
    for i, (down, up) in enumerate(zip(events[::2], events[1::2])):
        start = bisect_left(seen, down.ts)
        end = bisect_left(seen, events[i*2+2].ts) if i*2+2 < len(events) else len(seen)
        points = seen[start:end]
        if len(points) < 2 or points[-1] <= up.ts:
            raise ValueError(f'第 {i+1} 次手勢缺少滑行畫面')
        yield [i+1, trace.ms(down.ts), trace.ms(up.ts), trace.ms(points[-1]),
               len(points), max(b-a for a, b in zip(points, points[1:]))/1e6]


def queue_summary(draws, snapshots, full, start, end):
    """從第一張到最後一張，按相鄰兩次整幀繪製起點統計其間啟動的製圖。"""
    frames = [row.ts for row in draws if start <= row.ts < end]
    work = [(a, b) for a, b in snapshots.spans if start <= a < end]
    starts = [a for a, _ in work]
    boundaries = [bisect_left(starts, ts) for ts in frames]
    peak = repeated = longest = 0
    for left, right in zip(boundaries, boundaries[1:]):
        peak = max(peak, right - left)
        repeated += right - left > 1
        longest = max(longest, sum(b-a for a, b in work[left:right]))
    return [len(frames), len(work), peak, repeated, longest/1e6,
            sum(start <= item.ts < end for item in full)]


def analyse(trace, name, draws_out, edges_out, gestures_out, phases_out, queue_out):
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
    begins, draws = trace.begin_frames(), trace.draws()
    if not begins:
        raise ValueError('缺少主執行緒幀，請在追蹤中冷啟動夜讀')
    cpu = Intervals((r.ts, r.ts+r.dur) for r in trace.q(
        f'select ts,dur from sched where utid={trace.raster} and dur>0'))
    raster = {kind: trace.slices(trace.raster, kind) for kind in NAMES}

    def spans_of(rows):
        return Intervals((r.ts, r.ts+r.dur) for r in rows)

    phases = [spans_of(rows) for rows in raster.values()]
    draw_spans, snapshot_spans = spans_of(draws), snapshots(trace)
    for row in gesture_rows(trace, events, seen):
        gestures_out.writerow([name, *row])
    for kind, spans in [('Animator::BeginFrame', begins), *trace.ui_phases(),
                        ('Rasterizer::DrawToSurfaces', draws), *raster.items()]:
        phases_out.writerow([name, kind, *phase_summary(spans, starts[0], seen[-1])])
    phases_out.writerow([name, '離屏製圖', *duration_summary(
        b-a for a, b in snapshot_spans.spans if starts[0] <= a <= seen[-1])])
    # 依系統收下的畫面配對。取不到時保留原間隔，不以時間最近的一幀代替。
    frame_map = trace.frame_map(shown, begins, draws)
    gaps = []
    multiple = 0
    for i, kind, a, b in intervals(seen, starts, ticks):
        count = bisect_right(ticks, b) - bisect_right(ticks, a)
        if kind == '畫面間隔':
            gaps.append(b-a)
            multiple += count >= 2
        begin, draw = frame_map[b]
        edges_out.writerow([name, i, kind, trace.ms(a), trace.ms(b), (b-a)/1e6,
                            int(b-a > BEAT_NS), count,
                            begin.dur/1e6 if begin else '',
                            trace.ms(draw.ts) if draw else '',
                            *during(a, b, draw_spans, snapshot_spans, phases[0], phases[1], cpu)])
    lo, hi = bisect_right(ticks, starts[0])-1, bisect_left(ticks, seen[-1])
    hz = (hi-lo)*1e9 / (ticks[hi]-ticks[lo])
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
    distribution = duration_summary(gaps)
    phases_out.writerow([name, '畫面間隔', *distribution])
    first = seen[bisect_left(seen, starts[0])]
    full = trace.slices(trace.main, 'PipelineFull')
    queue_out.writerow([name, hz, *queue_summary(draws, snapshot_spans, full, first, seen[-1])])
    return [name, hz, *distribution[:2], multiple, n, slow, glyph_heavy, over], gaps


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('out', type=Path)
    args = parser.parse_args(argv)
    args.out.mkdir(parents=True, exist_ok=False)
    status = 0
    with (args.out/'draws.tsv').open('x', encoding='utf-8', newline='') as d, \
         (args.out/'edges.tsv').open('x', encoding='utf-8', newline='') as e, \
         (args.out/'gestures.tsv').open('x', encoding='utf-8', newline='') as g, \
         (args.out/'phases.tsv').open('x', encoding='utf-8', newline='') as pfile, \
         (args.out/'queue.tsv').open('x', encoding='utf-8', newline='') as q, \
         (args.out/'summary.tsv').open('x', encoding='utf-8', newline='') as s:
        draws, edges, gestures, phases, queue, summary = [
            csv.writer(f, delimiter='\t', lineterminator='\n') for f in (d, e, g, pfile, q, s)]
        queue.writerow(('scene hz draws snapshots max_between_draws pairs_with_two_or_more '
                        'max_sum_ms full_pipeline').split())
        gestures.writerow('scene gesture down_ms up_ms last_display_ms presentations max_gap_ms'.split())
        phases.writerow('scene phase n over_one over_four mid_ms p95_ms max_ms sum_ms'.split())
        draws.writerow('scene gesture start_ms draw_ms atlas_ms bulk_ms append_ms render_ms swap_ms cpu_outside_atlas_ms cpu_outside_atlas_swap_ms'.split())
        edges.writerow(('scene gesture kind start_ms end_ms gap_ms over_budget refresh_signals '
                        'main_ms draw_start_ms during_snapshot_ms during_atlas_ms '
                        'during_atlas_outside_draw_ms during_bulk_ms during_raster_cpu_ms '
                        'during_raster_cpu_outside_draw_ms').split())
        summary.writerow('scene hz intervals late multiple_signals draws over_four_beats glyph_majority cpu_outside_over'.split())
        for scene in ('r-forward', 'r-scroll'):
            displayed = []
            valid = 0
            paths = sorted(args.folder.glob(f'scene-{scene}-*.pftrace'))
            if len(paths) < 3:
                print(f'{scene} 少於三輪', file=sys.stderr)
                status = 2
            for p in paths:
                trace = None
                try:
                    trace = Trace(str(p))
                    row, times = analyse(trace, p.stem, draws, edges, gestures, phases, queue)
                    summary.writerow(row)
                    _, hz, gaps, late, multi, *_ = row
                    print(f'{p.stem} {hz:.3f} Hz，{gaps} 個間隔有 {late} 個超過一拍，'
                          f'{multi} 個橫跨至少兩次更新訊號', flush=True)
                    if round(hz) != 120:
                        status = 2
                    else:
                        valid += 1
                        displayed.extend(times)
                        if late or multi:
                            status = max(status, 1)
                except (ValueError, OSError, SystemExit, TraceProcessorException) as error:
                    print(f'{p.stem} 無法判讀：{error}', file=sys.stderr)
                    status = 2
                finally:
                    if trace is not None:
                        trace.tp.close()
            # 直接合併逐張間隔。缺場或更新頻率不合時只保留各場的原始結果。
            if valid == len(paths) and valid >= 3:
                phases.writerow([scene, '畫面間隔', *duration_summary(displayed)])
    return status


if __name__ == '__main__':
    sys.exit(main())
