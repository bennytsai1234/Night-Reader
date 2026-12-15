"""從 Perfetto 追蹤找出夜讀動畫播放中「卡一下」的地方（ADR 0096）。

看實際換上螢幕的相鄰兩幀（`Trace.shown`）：動畫中某個間隔比一拍長，螢幕上的上一張
多停了幾拍，就列出來：多停 2 拍以上是「明顯」，只多停 1 拍是「輕微」（ADR 0096）。畫面靜止時沒有幀，不算：間隔超過 400ms，或孤立長間隔裡主執行緒幾乎
沒在跑（沒人要求畫新的一幀），是兩段動畫之間。手指按下後的第一幀是點下去的反應，
也不算。

原因常在兩三幀之前：系統手上還有排隊的畫面時，主執行緒或繪製晚了一次換畫面還頂得住，
排隊的用完，螢幕才多停（最多排三幀）。所以每一處列出晚到的這一幀（`Trace.frame_map`），
和它之前排隊的三幀裡主執行緒、繪製執行緒各自最久的一幀，那段時間主執行緒上幀以外的工作
與觸控事件，方便對到操作。

用法：python tool/phone_trace/hitches.py trace.pftrace
模擬器上三輪合併、只算主執行緒造成的：emu_report.py。
"""
import sys
from dataclasses import dataclass, field

from trace_common import BEAT_MS, Trace


@dataclass
class Hitch:
    at: float
    """換上螢幕的時刻（ms，從追蹤起點算）。"""
    extra: int
    """多停幾拍。"""
    gap: float
    this_ui: float
    """晚到這一幀的主執行緒（ms）。"""
    ui: float
    """前面排隊三幀裡主執行緒最久的一幀（ms）。"""
    ra: float
    """當前與前面排隊三幀裡繪製執行緒最久的一幀（ms）。"""
    other: float
    """同一段主執行緒上幀以外最久的一件工作（ms）。"""
    line: str
    notes: list = field(default_factory=list)
    pattern: str = '單次停頓'
    matched: bool = True
    window: tuple = (0, 0)
    """原因可能在的那段時間（ns）：前面排隊三幀的主執行緒開始，到晚到這一幀的主執行緒做完。"""
    jank_type: str = ''
    latch_ms: float = 0
    begin_gap_ms: float | None = None


def _motion_patterns(gaps):
    """連續三段以上有畫面更新才判斷節奏，長時間靜止切斷前後兩段。"""
    patterns = {}
    start = 1
    for end in range(1, len(gaps) + 1):
        if end < len(gaps) and gaps[end] < 8 * BEAT_MS:
            continue
        if end - start >= 3:
            slow = [i for i in range(start, end) if gaps[i] > 1.5 * BEAT_MS]
            for i in slow:
                # 只看前後各兩個間隔，免得遠處一次停頓改變整段分類。
                nearby = range(max(start, i - 2), min(end, i + 3))
                beats = [max(1, round(gaps[j] / BEAT_MS)) for j in nearby]
                if sum(b > 1 for b in beats) >= 2:
                    patterns[i] = '持續偏慢' if len(set(beats)) == 1 else '忽快忽慢'
        start = end + 1
    return patterns


def find(t, *, shown=None, motion_window_ns=0):
    """回傳 (觸控事件, [Hitch], 換上螢幕幀數, 主執行緒幀數)。"""
    begins = t.begin_frames()
    if not begins:
        # 夜讀在沒有系統追蹤時啟動的，整個程序都不會把每一幀交給系統追蹤（logcat 沒有
        # 「ATrace was enabled at startup」）：主執行緒全是 0，每一處都會被當成繪製造成的。
        raise SystemExit(f'{t.path}：追蹤裡沒有主執行緒的幀，夜讀要在錄製中冷啟動（scene.sh 錄 v-cold8）後再錄')
    draws = t.draws()
    if shown is None:
        shown = t.shown()
    inputs = t.q(f"""select s.ts, s.name from slice s join thread_track tt on s.track_id=tt.id
     where tt.utid={t.main} and s.depth=0 and (s.name like 'dispatchInputEvent MotionEvent ACTION_DOWN%'
       or s.name like 'dispatchInputEvent MotionEvent ACTION_UP%') order by s.ts""")
    other = t.q(f"""select s.ts, s.dur, s.name from slice s join thread_track tt on s.track_id=tt.id
     where tt.utid={t.main} and s.depth=0 and s.dur > 2000000
       and s.name not in ('VsyncProcessCallback','AChoreographer_frameCallback64') order by s.ts""")

    made = t.frame_map(shown, begins, draws)
    frames = [(s,) + made[s.at] for s in shown]
    gaps = [None] + [(b[0].at - a[0].at) / 1e6 for a, b in zip(frames, frames[1:])]

    def moving(j):
        return gaps[j] is not None and gaps[j] < BEAT_MS * 1.5

    def times(begin, draw):
        ui = f'{begin.dur / 1e6:4.1f}' if begin else '  - '
        ra = f'{draw.dur / 1e6:4.1f}' if draw else '  - '
        return f'主 {ui} 繪 {ra}'

    # 兩次操作之間的空白不和前後的動畫一起判斷。
    patterns = _motion_patterns(gaps)
    # 固定連甩已知每次按下後會持續移動。只納入前後兩張都在移動期間的間隔，
    # 保留手指按下前的靜止空檔，並涵蓋開頭還沒有兩幀可比的停頓。
    windows = [(x.ts, x.ts + motion_window_ns) for x in inputs
               if motion_window_ns and 'ACTION_DOWN' in x.name]
    found = []
    for i in range(1, len(frames)):
        s, begin, draw = frames[i]
        prev_begin = frames[i - 1][1]
        gap = gaps[i]
        if not BEAT_MS * 1.5 < gap < 400:
            continue
        isolated = (i >= 3 and moving(i - 1) and moving(i - 2)
                    and any(moving(j) for j in range(i + 1, min(len(frames), i + 4))))
        moving_now = any(start <= frames[i - 1][0].at and s.at <= stop
                         for start, stop in windows)
        if not moving_now and i not in patterns and not isolated:
            continue
        pattern = patterns.get(i, '單次停頓')
        lo = prev_begin.ts if prev_begin else frames[i - 1][0].at - 50e6
        hi = begin.ts if begin else s.latch
        # 往前看排隊的三幀：原因可能在那裡。
        back = next((f[1].ts for f in frames[max(0, i - 3):i] if f[1]), lo)
        # 間隔裡手指按下：這一幀是點下去的反應（ADR 0036 第 1 條不算）。
        if not moving_now and any(lo <= x.ts < hi and 'ACTION_DOWN' in x.name for x in inputs):
            continue
        if not moving_now and gap > 25 and i not in patterns:
            # 間隔裡主執行緒幾乎沒在跑：沒有人要求畫新的一幀，是畫面靜止。
            busy = t.q(f"""select sum(min(ts+dur,{s.at}) - max(ts,{lo})) as d from sched
             where utid={t.main} and ts < {s.at} and ts+dur > {lo}""")[0].d or 0
            if busy / 1e6 < (s.at - lo) / 1e6 * 0.3:
                continue
        near = [o for o in other if back <= o.ts < hi]
        notes = [f"{o.name[:70]} {o.dur/1e6:.1f}ms" for o in near]
        ui = max((b.dur for b in begins if back <= b.ts < hi), default=0) / 1e6
        ra = max((d.dur for d in draws if back <= d.ts < hi), default=0) / 1e6
        if draw:
            ra = max(ra, draw.dur / 1e6)
        touch = [f"{x.name.split('ACTION_')[1].split()[0]}@{t.ms(x.ts):.0f}" for x in inputs if lo - 50e6 <= x.ts < hi]
        extra = round(gap / BEAT_MS) - 1
        found.append(Hitch(
            pattern=pattern, matched=begin is not None and prev_begin is not None,
            jank_type=s.jank_type, latch_ms=(s.at - s.latch) / 1e6,
            begin_gap_ms=(hi - lo) / 1e6 if begin and prev_begin else None,
            at=t.ms(s.at), extra=extra, gap=gap, this_ui=begin.dur / 1e6 if begin else 0, ui=ui, ra=ra,
            other=max((o.dur for o in near), default=0) / 1e6, notes=notes,
            window=(back, (begin.ts + begin.dur) if begin else hi),
            line=f"{t.ms(s.at):8.0f}ms {pattern} 多停 {extra} 拍  間隔 {gap:5.1f}  "
                 f"這幀 {times(begin, draw)}  前三幀最久 主 {ui:4.1f} 繪 {ra:4.1f}  {' '.join(touch)}  {'; '.join(notes)}"))
    return inputs, found, len(frames), len(begins)


if __name__ == '__main__':
    t = Trace(sys.argv[1])
    inputs, found, n_shown, n_begins = find(t)
    print('觸控：', ', '.join(f"{t.ms(i.ts):.0f}ms {i.name.split('ACTION_')[1].split()[0]}" for i in inputs))
    for title, pick in (('明顯（多停 2 拍以上）', lambda n: n >= 2), ('輕微（多停 1 拍）', lambda n: n == 1)):
        rows = [h.line for h in found if pick(h.extra)]
        print(f'{title}：{len(rows)} 處')
        for line in rows:
            print(line)
    print(f'換上螢幕 {n_shown} 幀，主執行緒 {n_begins} 幀')
