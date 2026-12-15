"""phone_trace 各腳本共用：開追蹤、找夜讀的主執行緒與繪製執行緒、時間換算。

時間一律是「追蹤起點起算的毫秒」，和 hitches.py 印出來的一樣，可以直接拿來當
frames.py、window.py 的起訖。
"""
import bisect
import math
from collections import deque
import os
from dataclasses import dataclass

from perfetto.trace_processor import TraceProcessor

# 模擬器上量的是 profile 建置（com.inkpage.reader.debug），由 scene.sh 經 NR_PACKAGE 傳進來。
PACKAGE = os.environ.get('NR_PACKAGE', 'com.inkpage.reader')
BEAT_MS = 1000 / 120
# 每拍 8,333,333 又 1/3 奈秒，時間戳只容許最後一奈秒的整數化。
BEAT_NS = math.ceil(BEAT_MS * 1e6)


@dataclass
class Shown:
    at: int
    """換上螢幕的時刻（ns）。"""
    latch: int
    """系統收下這一幀的時刻（ns）。"""
    jank_type: str = ''
    """收下這一幀的那次系統合成紀錄。同一個顯示時間可能有多筆合成。"""


class Trace:
    def __init__(self, path):
        self.path = path
        self.tp = TraceProcessor(trace=path)
        p = self.q(f"select upid, pid from process where name='{PACKAGE}' order by upid desc limit 1")
        if not p:
            raise SystemExit('追蹤裡沒有夜讀的程序')
        self.upid, self.pid = p[0].upid, p[0].pid
        self.main = self.q(f"select utid from thread where tid={self.pid}")[0].utid
        raster = self.q(f"select utid from thread where upid={self.upid} and name='1.raster'")
        if not raster:
            raise SystemExit(f'{path}：追蹤裡沒有夜讀的繪製執行緒，夜讀要在錄製中冷啟動（scene.sh 錄 v-cold8）後再錄')
        self.raster = raster[0].utid
        self.t0 = self.q("select start_ts from trace_bounds")[0].start_ts

    def q(self, sql):
        return list(self.tp.query(sql))

    def ms(self, ts):
        return (ts - self.t0) / 1e6

    def ts(self, ms):
        return self.t0 + ms * 1e6

    def slices(self, utid, name):
        return self.q(f"""select s.id, s.ts, s.dur from slice s join thread_track tt on s.track_id=tt.id
         where tt.utid={utid} and s.name='{name}' order by s.ts""")

    def begin_frames(self):
        """主執行緒每一幀（Animator::BeginFrame）。"""
        return self.slices(self.main, 'Animator::BeginFrame')

    def draws(self):
        """繪製執行緒每一幀（Rasterizer::DrawToSurfaces）。"""
        return self.slices(self.raster, 'Rasterizer::DrawToSurfaces')

    def ui_phases(self):
        """第一個 Dart 回呼含捲動和排版等工作，不能全算成排版。"""
        yield 'Animate', self.q(f"""select s.ts,s.dur from slice s
            join slice parent on parent.id=s.parent_id
            join thread_track tt on tt.id=s.track_id
            where tt.utid={self.main} and parent.name='Animator::BeginFrame'
              and s.id in (select min(id) from slice where name='Dart_InvokeClosure'
                           group by parent_id) order by s.ts""")
        for name in ('LAYOUT', 'PAINT', 'SEMANTICS'):
            yield name, self.slices(self.main, name)

    def _sf(self):
        sf = self.q("select upid from process where name like '%surfaceflinger' limit 1")
        return sf[0].upid if sf else None

    def _latches(self):
        """系統收下夜讀 SurfaceView 那層每一幀的時刻（ns）。"""
        sf = self._sf()
        if sf is None:
            return []
        latched = [r.ts for r in self.q(f"""select s.ts from slice s join thread_track tt on s.track_id=tt.id
         join thread th using(utid) where th.upid={sf}
           and s.name like 'latched buffer %SurfaceView[{PACKAGE}/%' order by s.ts""")]
        if latched:
            return latched
        # 模擬器的系統不記 `latched buffer`：改取待收畫面數（`BufferTX`）每次減少的時刻，
        # 就是系統收下一幀的時刻。
        out, last = [], {}
        for r in self._pending():
            out += [r.ts] * max(0, int(last.get(r.track_id, 0) - r.value))
            last[r.track_id] = r.value
        return sorted(out)

    def _pending(self):
        return self.q(f"""select c.ts, c.value, c.track_id from counter c join counter_track t on c.track_id=t.id
         where t.name like 'BufferTX - %SurfaceView[{PACKAGE}/%' order by c.ts""")

    def shown(self):
        """夜讀每一幀換上螢幕的時刻，依時間排。

        Flutter 畫在 SurfaceView 上，系統的幀時間軸記的是 Activity 那層，不含這些幀。
        改取系統收下 SurfaceView 那層畫面的時刻（`latched buffer`），對到收下它的那一次
        合成；那次合成畫面亮出來的時刻就是換上螢幕的時刻。同一次合成收下兩幀時，前一幀
        沒上螢幕，只留後一幀。
        """
        latches = self._latches()
        if not latches:
            return []
        shows = self.q(f"""select ts, dur, jank_type from actual_frame_timeline_slice
         where upid={self._sf()} and layer_name is null order by ts""")
        starts = [r.ts for r in shows]
        out = {}
        for latch in latches:
            i = bisect.bisect_right(starts, latch) - 1
            if i >= 0 and latch <= shows[i].ts + shows[i].dur:
                at = shows[i].ts + shows[i].dur
                out[at] = Shown(at=at, latch=latch, jank_type=shows[i].jank_type or '')
        return sorted(out.values(), key=lambda s: s.at)

    def frame_map(self, shown, begins, draws):
        """每一幀換上螢幕的是主執行緒與繪製執行緒上的哪一幀：{Shown.at: (begin, draw)}。

        配對照系統記的「這一層還有幾幀待收」（`BufferTX` 計數）：交來一幀加一、收下
        一幀減一，系統先來先收，照加減的先後一一配對。系統手上同時有兩幀時收的是先到
        的那一幀，不一定是最後畫完的；同一拍交出兩幀時前一幀會被丟掉、不收，所以不能
        拿繪製的先後直接對收下的先後，會整串錯開。交來的那一幀是它之前繪製執行緒最後
        一次交出畫面（外層的 `queueBuffer`，在繪製中途）的那一幀；主執行緒照交出畫面的先後配對，繪製開始時
        下一幀可能已經在算。沒有交付紀錄時不推測是哪一幀。
        """
        queued = [r.ts for r in self.q(f"""select s.ts from slice s join thread_track tt on s.track_id=tt.id
         left join slice parent on parent.id=s.parent_id
         where tt.utid={self.raster} and s.name='queueBuffer'
           and (parent.name is null or parent.name != 'queueBuffer') order by s.ts""")]
        pending = self._pending()
        # 一層換過一次 SurfaceView 就有兩條計數，各自加減。
        arrived, taken = [], []
        for track in sorted({r.track_id for r in pending}):
            last = 0
            for r in pending:
                if r.track_id != track:
                    continue
                arrived += [r.ts] * max(0, int(r.value - last))
                taken += [r.ts] * max(0, int(last - r.value))
                last = r.value
        latches = self._latches()
        by_latch = {}
        for got, at in zip(arrived, taken):
            # 收下的那一刻緊接在 latched buffer 之後。
            i = bisect.bisect_right(latches, at) - 1
            if i < 0 or at - latches[i] > 1e6:
                continue
            q = bisect.bisect_right(queued, got) - 1
            if q >= 0:
                by_latch[latches[i]] = _last_before(draws, queued[q], lambda r: r.ts)
        # 繪製依序取用已提交的畫面；追蹤可能從一段動畫中間開始。
        submits = iter(self.slices(self.main, 'Animator::Render'))
        submit = next(submits, None)
        ready = deque()
        by_draw = {}
        for draw in draws:
            while submit is not None and submit.ts <= draw.ts:
                begin = _last_before(begins, submit.ts, lambda r: r.ts)
                ready.append(begin if begin and submit.ts <= begin.ts + begin.dur else None)
                submit = next(submits, None)
            if ready:
                by_draw[draw.ts] = ready.popleft()
        out = {}
        for s in shown:
            draw = by_latch.get(s.latch)
            begin = by_draw.get(draw.ts) if draw else None
            out[s.at] = (begin, draw)
        return out

def _last_before(rows, ts, end):
    """rows 裡 end(row) <= ts 的最後一列；rows 照 end 排好。"""
    lo, hi = 0, len(rows)
    while lo < hi:
        mid = (lo + hi) // 2
        if end(rows[mid]) <= ts:
            lo = mid + 1
        else:
            hi = mid
    return rows[lo - 1] if lo else None
