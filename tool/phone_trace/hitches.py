"""從 Perfetto 追蹤找出夜讀動畫播放中「卡一下」的地方（ADR 0096）。

看實際換上螢幕的相鄰兩幀（`Trace.shown`）：動畫中某個間隔比一拍長，螢幕上的上一張
多停了幾拍，就列出來：多停 2 拍以上是「明顯」，只多停 1 拍是「輕微」（ADR 0096）。畫面靜止時沒有幀，不算：間隔超過 400ms，或間隔裡主執行緒幾乎
沒在跑（沒人要求畫新的一幀），是兩段動畫之間。手指按下後的第一幀是點下去的反應，
也不算。

原因常在兩三幀之前：系統手上還有排隊的畫面時，主執行緒或繪製晚了一次換畫面還頂得住，
排隊的用完，螢幕才多停（最多排三幀）。所以每一處列出晚到的這一幀（`Trace.frame_map`），
和它之前排隊的三幀裡主執行緒、繪製執行緒各自最久的一幀，那段時間主執行緒上幀以外的工作
與觸控事件，方便對到操作。

用法：python tool/phone_trace/hitches.py trace.pftrace
"""
import sys

from trace_common import BEAT_MS, Trace

t = Trace(sys.argv[1])
begins = t.begin_frames()
draws = t.draws()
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


print('觸控：', ', '.join(f"{t.ms(i.ts):.0f}ms {i.name.split('ACTION_')[1].split()[0]}" for i in inputs))
found = []
for i in range(1, len(frames)):
    s, begin, draw = frames[i]
    prev_begin = frames[i - 1][1]
    gap = gaps[i]
    if not BEAT_MS * 1.5 < gap < 400:
        continue
    # 前兩個間隔、後三個間隔裡有連續的，畫面才是在動。
    if not (i >= 3 and moving(i - 1) and moving(i - 2)):
        continue
    if not any(moving(j) for j in range(i + 1, min(len(frames), i + 4))):
        continue
    lo = prev_begin.ts if prev_begin else frames[i - 1][0].at - 50e6
    hi = begin.ts if begin else s.latch
    # 往前看排隊的三幀：原因可能在那裡。
    back = next((f[1].ts for f in frames[max(0, i - 3):i] if f[1]), lo)
    # 間隔裡手指按下：這一幀是點下去的反應（ADR 0036 第 1 條不算）。
    if any(lo <= x.ts < hi and 'ACTION_DOWN' in x.name for x in inputs):
        continue
    if gap > 25:
        # 間隔裡主執行緒幾乎沒在跑：沒有人要求畫新的一幀，是畫面靜止。
        busy = t.q(f"""select sum(min(ts+dur,{s.at}) - max(ts,{lo})) as d from sched
         where utid={t.main} and ts < {s.at} and ts+dur > {lo}""")[0].d or 0
        if busy / 1e6 < (s.at - lo) / 1e6 * 0.3:
            continue
    notes = [f"{o.name[:70]} {o.dur/1e6:.1f}ms" for o in other if back <= o.ts < hi]
    ui = max((b.dur for b in begins if back <= b.ts < hi), default=0) / 1e6
    ra = max((d.dur for d in draws if back <= d.ts < hi), default=0) / 1e6
    touch = [f"{x.name.split('ACTION_')[1].split()[0]}@{t.ms(x.ts):.0f}" for x in inputs if lo - 50e6 <= x.ts < hi]
    extra = round(gap / BEAT_MS) - 1
    found.append((extra, f"{t.ms(s.at):8.0f}ms 多停 {extra} 拍  間隔 {gap:5.1f}  "
                  f"這幀 {times(begin, draw)}  前三幀最久 主 {ui:4.1f} 繪 {ra:4.1f}  {' '.join(touch)}  {'; '.join(notes)}"))
for title, pick in (('明顯（多停 2 拍以上）', lambda n: n >= 2), ('輕微（多停 1 拍）', lambda n: n == 1)):
    rows = [line for n, line in found if pick(n)]
    print(f'{title}：{len(rows)} 處')
    for line in rows:
        print(line)
print(f'換上螢幕 {len(frames)} 幀，主執行緒 {len(begins)} 幀')
