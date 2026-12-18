"""動畫曲線逐幀取樣：未取整序列與畫出的實體像素位置（動畫審查用）。

照 Flutter 3.47 的原始碼重寫曲線與模擬（`Cubic` 的二分逼近、
`ClampingScrollSimulation`、`AnimationController.fling` 的臨界阻尼彈簧），
在固定的幀格上取樣，不量真實時間。`motion_samples.dart` 用真的 Curve 物件
在同一組幀格上取樣，`--check` 同時核對基準與夜讀的實際曲線。

  python3 tool/animation_survey/motion_curves.py [--out 目錄] [--exact] [--check samples.json]

輸出 `curves.json`（每段兩條序列與指標）與 `curves.md`（指標表）。
"""

from __future__ import annotations

import argparse
import json
import math
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable

Curve = Callable[[float], float]

# ─── Flutter 曲線（packages/flutter/lib/src/animation/curves.dart）────────────

CUBIC_ERROR_BOUND = 0.001  # Cubic._cubicErrorBound


def _bezier(p: float, q: float, m: float) -> float:
    return 3 * p * (1 - m) * (1 - m) * m + 3 * q * (1 - m) * m * m + m * m * m


def flutter_cubic(a: float, b: float, c: float, d: float) -> Curve:
    """`Cubic.transformInternal`：對 x 二分，誤差小於 0.001 就回傳那一點的 y。"""

    def f(t: float) -> float:
        if t <= 0.0:
            return 0.0
        if t >= 1.0:
            return 1.0
        start, end = 0.0, 1.0
        while True:
            mid = (start + end) / 2
            est = _bezier(a, c, mid)
            if abs(t - est) < CUBIC_ERROR_BOUND:
                return _bezier(b, d, mid)
            if est < t:
                start = mid
            else:
                end = mid

    return f


def exact_cubic(a: float, b: float, c: float, d: float) -> Curve:
    """同一條貝茲曲線解到浮點精度（對照組，不是 Flutter 的行為）。"""

    def f(t: float) -> float:
        if t <= 0.0:
            return 0.0
        if t >= 1.0:
            return 1.0
        start, end = 0.0, 1.0
        for _ in range(64):
            mid = (start + end) / 2
            if _bezier(a, c, mid) < t:
                start = mid
            else:
                end = mid
        return _bezier(b, d, (start + end) / 2)

    return f


def flipped(curve: Curve) -> Curve:
    return lambda t: 1.0 - curve(1.0 - t)


def decelerate(t: float) -> float:
    t = 1.0 - t
    return 1.0 - t * t


def app_spring(bounce: float = 0.12) -> Curve:
    """`AppSpringCurve`（lib/shared/theme/app_tokens.dart）。"""
    omega = 9.0
    zeta = 1.0 - bounce
    omega_d = omega * math.sqrt(1 - zeta * zeta + 1e-9)

    def raw(t: float) -> float:
        return 1 - math.exp(-zeta * omega * t) * (
            math.cos(omega_d * t) + (zeta * omega / omega_d) * math.sin(omega_d * t)
        )

    end = raw(1.0)
    return lambda t: 0.0 if t <= 0 else 1.0 if t >= 1 else raw(t) / end


CUBICS = {
    'easeOutCubic': (0.215, 0.61, 0.355, 1.0),
    'easeInCubic': (0.55, 0.055, 0.675, 0.19),
    'easeInOut': (0.42, 0.0, 0.58, 1.0),
    'easeInOutCubic': (0.645, 0.045, 0.355, 1.0),
    'easeOut': (0.0, 0.0, 0.58, 1.0),
    'easeIn': (0.42, 0.0, 1.0, 1.0),
    'fastOutSlowIn': (0.4, 0.0, 0.2, 1.0),
    'legacyDecelerate': (0.0, 0.0, 0.2, 1.0),
    'legacyAccelerate': (0.4, 0.0, 1.0, 1.0),
    'emphasizedDecelerate': (0.05, 0.7, 0.1, 1.0),
    'emphasizedAccelerate': (0.3, 0.0, 0.8, 0.15),
    'linearToEaseOut': (0.35, 0.91, 0.33, 0.97),
    'telegram': (0.23, 1.0, 0.32, 1.0),
}


def curve(name: str, exact: bool = False) -> Curve:
    if name == 'linear':
        return lambda t: t
    if name == 'decelerate':
        return decelerate
    if name == 'appSpring':
        return app_spring()
    if name.endswith('.flipped'):
        return flipped(curve(name[: -len('.flipped')], exact))
    p = CUBICS[name]
    return exact_cubic(*p) if exact else flutter_cubic(*p)


# ─── 模擬（packages/flutter/lib/src/widgets/scroll_simulation.dart 等）────────

DECELERATION_RATE = math.log(0.78) / math.log(0.9)
INFLEXION = 0.35
PHYSICAL_COEFF = 9.80665 * 39.37 * 160.0 * 0.84


def clamping_fling(velocity: float, friction: float = 0.015):
    """`ClampingScrollSimulation`：回傳 (x(t), 總時長)。"""
    reference = friction * PHYSICAL_COEFF / INFLEXION
    android = (abs(velocity) / reference) ** (1 / (DECELERATION_RATE - 1.0))
    duration = DECELERATION_RATE * INFLEXION * android
    distance = velocity * duration / DECELERATION_RATE

    def x(t: float) -> float:
        u = min(max(t / duration, 0.0), 1.0)
        return distance * (1.0 - (1.0 - u) ** DECELERATION_RATE)

    return x, duration


def critical_spring_fling(start: float, velocity: float, stiffness: float = 500.0):
    """`AnimationController.fling` 預設的臨界阻尼彈簧，目標多 0.01，距離容差 0.01。

    回傳 (x(t), 結束時間)；結束後 AnimationController 停在上界（或下界）。
    """
    target = 1.0 + 0.01 if velocity >= 0 else 0.0 - 0.01
    w = math.sqrt(stiffness)  # mass 1、臨界阻尼：r = -w（重根）
    c1 = start - target
    c2 = velocity + w * c1

    def x(t: float) -> float:
        return target + (c1 + c2 * t) * math.exp(-w * t)

    t = 0.0
    while abs(x(t) - target) >= 0.01:
        t += 1e-5
        if t > 5:
            break
    return x, t


# ─── 幀格 ─────────────────────────────────────────────────────────────────


@dataclass
class Track:
    """一段動畫：未取整的值（邏輯像素或 0–1）與畫出的位置（實體像素）。"""

    key: str
    label: str
    hz: int
    raw: list[float]
    drawn: list[float]
    unit: str
    exact: list[float] | None = None
    notes: dict = field(default_factory=dict)


def frame_times(duration_s: float, hz: int, lead: int = 0) -> list[float]:
    """Ticker 第一格經過時間 0；[lead] 格停在起點（ADR 0018 第一幀不算）。"""
    dt = 1.0 / hz
    n = math.ceil(duration_s / dt - 1e-9)
    return [0.0] * lead + [min(i * dt, duration_s) for i in range(n + 1)]


def snap_round(physical: float) -> float:
    """閱讀器正文（`RenderReaderPixelAlignment`）：四捨五入到實體像素。"""
    magnitude = abs(physical)
    lower = math.floor(magnitude)
    fraction = magnitude - lower
    tolerance = 1e-10 + magnitude * sys.float_info.epsilon
    if fraction and abs(fraction - 0.5) <= tolerance:
        return math.copysign(lower + 1, physical)
    return float(round(physical))


def snap_away(physical: float, origin: float = 0.0) -> float:
    """`PixelTranslation`：已在整數上照原樣，其他往遠離原位取。"""
    nearest = round(physical)
    if abs(physical - nearest) < 1e-3:
        return float(nearest)
    return float(math.floor(physical) if physical < origin else math.ceil(physical))


# ─── 指標 ─────────────────────────────────────────────────────────────────


def metrics(tr: Track) -> dict:
    raw, drawn = tr.raw, tr.drawn
    travel = abs(raw[-1] - raw[0]) or 1.0
    steps = [raw[i + 1] - raw[i] for i in range(len(raw) - 1)]
    dsteps = [drawn[i + 1] - drawn[i] for i in range(len(drawn) - 1)]
    moving = [i for i, s in enumerate(steps) if abs(s) > 1e-9]
    first = moving[0] if moving else 0
    last = moving[-1] if moving else 0
    sign = 1 if raw[-1] >= raw[0] else -1
    out = {
        'frames': len(raw) - 1,
        'movingFrames': len(moving),
        'heldLead': first,
        'maxStepShare': max((abs(s) for s in steps), default=0) / travel,
        'firstStepShare': abs(steps[first]) / travel if steps else 0,
        'backwards': sum(1 for s in steps[first : last + 1] if s * sign < -1e-9),
    }
    if tr.exact is not None:
        ex = tr.exact
        out['maxPosErrPx'] = max(abs(a - b) for a, b in zip(raw, ex))
        esteps = [ex[i + 1] - ex[i] for i in range(len(ex) - 1)]
        rel = [abs(a - b) / abs(b) for a, b in zip(steps, esteps) if abs(b) * 1 > 0.5]
        out['maxStepRelErr'] = max(rel, default=0.0)
        # 曲線自己的逐幀速度要單調變化（減速曲線一路變慢）；方向翻轉幾次。
        acc = [steps[i + 1] - steps[i] for i in range(len(steps) - 1)]
        eacc = [esteps[i + 1] - esteps[i] for i in range(len(esteps) - 1)]
        out['accelFlips'] = sum(
            1 for a, b in zip(acc, eacc) if abs(b) > 1e-6 and a * b < 0 and abs(a - b) > 1e-6
        )
    # 取整後：動畫中途（第一步到最後一步之間）畫面不動的幀、步幅忽大忽小。
    inner = dsteps[first : last + 1]
    out['drawnStillMid'] = sum(1 for s in inner if abs(s) < 1e-9)
    nonzero = [abs(s) for s in inner if abs(s) > 1e-9]
    out['drawnMaxStepPx'] = max(nonzero, default=0)
    return out


def velocity_handoff(before: list[float], after: list[float], hz: int) -> tuple[float, float]:
    """交接那一格前後的速度（每秒邏輯像素）。"""
    v0 = (before[-1] - before[-2]) * hz
    v1 = (after[1] - after[0]) * hz
    return v0, v1


# ─── 情境 ─────────────────────────────────────────────────────────────────

DPR_TEST = 3.0  # setUpPhone
DPR_PHONE = 2.625  # 使用者的手機


# 全 App 每一處動畫：(鍵, 說明, 位置, 時長 ms, 曲線, 行程, 單位, 取整)。行程是手機
# （393×852 邏輯像素）上的大約距離；透明度以 0–255 計。取整：round＝閱讀器正文、
# away＝`PixelTranslation`、None＝不取整（繪製照小數位置畫）。
INVENTORY = [
    ('route.slide.open', '換頁「平移」開啟', 'lib/shared/navigation/transition_poses.dart:83', 500, 'telegram', 393, 'px', 'away'),
    ('route.slide.close', '換頁「平移」返回', 'lib/shared/navigation/transition_poses.dart:83', 500, 'telegram', 393, 'px', 'away'),
    ('route.paper', '換頁「上浮」', 'lib/shared/navigation/transition_poses.dart:80', 280, 'easeOutCubic', 34, 'px', 'away'),
    ('route.glide', '換頁「滑入」', 'lib/shared/navigation/transition_poses.dart:85', 150, 'decel15', 48, 'px', 'away'),
    ('route.forward.open', '換頁「推進」開啟', 'lib/shared/navigation/transition_poses.dart:88', 450, 'emphasized', 98, 'px', 'away'),
    ('route.forward.close', '換頁「推進」返回', 'lib/shared/navigation/transition_poses.dart:88', 450, 'emphasizedDecelerate', 98, 'px', 'away'),
    ('route.cover.open', '換頁「覆蓋」開啟', 'lib/shared/navigation/transition_poses.dart:100', 480, 'fastOutSlowIn', 393, 'px', 'away'),
    ('route.cover.close', '換頁「覆蓋」返回（縮小）', 'lib/shared/navigation/transition_poses.dart:100', 480, 'legacyDecelerate', 39, 'px', None),
    ('route.zoom', '換頁「縮放」', 'lib/shared/navigation/transition_poses.dart:112', 300, 'fastOutSlowIn', 39, 'px', None),
    ('route.expand', '換頁「展開」', 'lib/shared/navigation/transition_poses.dart:125', 500, 'telegram', 700, 'px', None),
    ('swipe.finish', '拖曳返回放開後送完（0.2 秒、接手指速度）', 'lib/shared/navigation/back_swipe.dart:53', 200, 'hermite1', 300, 'px', 'away'),
    ('swipe.cancel', '拖曳返回彈回（0.1 秒）', 'lib/shared/navigation/back_swipe.dart:53', 100, 'hermite0', 60, 'px', 'away'),
    ('pageTurn.fast', '閱讀器點擊翻頁「快」', 'lib/features/reader/text_view/view/viewport_commands.dart:448', 160, 'easeOutCubic', 668, 'px', 'round'),
    ('pageTurn.normal', '閱讀器點擊翻頁「標準」', 'lib/features/reader/text_view/view/viewport_commands.dart:448', 260, 'easeOutCubic', 668, 'px', 'round'),
    ('pageTurn.slow', '閱讀器點擊翻頁「慢」（預設）', 'lib/features/reader/text_view/view/viewport_commands.dart:448', 400, 'easeOutCubic', 668, 'px', 'round'),
    ('readerLocate', '閱讀器把字捲進畫面', 'lib/features/reader/text_view/view/viewport_commands.dart:581', 260, 'easeOutCubic', 300, 'px', 'round'),
    ('readerMenu.in', '閱讀選單滑入', 'lib/features/reader/features/menu/reader_menu_entrance.dart:53', 320, 'easeOutCubic', 120, 'px', None),
    ('readerMenu.out', '閱讀選單收起', 'lib/features/reader/features/menu/reader_menu_entrance.dart:56', 200, 'easeInCubic', 120, 'px', None),
    ('sheet.in', '底部面板滑上來', 'lib/shared/widgets/popups/popup_routes.dart:138', 250, 'legacyDecelerate', 450, 'px', None),
    ('sheet.out', '底部面板收下去', 'lib/shared/widgets/popups/popup_routes.dart:139', 200, 'legacyDecelerate', 450, 'px', None),
    ('glassMenu.in', '玻璃彈出選單展開', 'lib/shared/widgets/glass/glass_menu.dart:337', 200, 'easeOutCubic', 260, 'px', None),
    ('glassMenu.out', '玻璃彈出選單收起', 'lib/shared/widgets/glass/glass_menu.dart:338', 200, 'easeInCubic', 260, 'px', None),
    ('scroll', '程式捲到某處（書籍詳情到目錄等）', 'lib/shared/theme/app_tokens.dart:431', 400, 'easeOutCubic', 1200, 'px', None),
    ('spring.tab', '分頁選取指示、書卡移位（彈簧曲線）', 'lib/shared/theme/app_tokens.dart:334', 400, 'appSpring', 100, 'px', None),
    ('press.down', '玻璃按鈕按下縮小', 'lib/shared/widgets/glass/glass.dart:380', 90, 'easeOut', 3.5, 'px', None),
    ('press.up', '玻璃按鈕放開回彈', 'lib/shared/widgets/glass/glass.dart:390', 400, 'appSpring', 3.5, 'px', None),
    ('themeReveal', '深淺切換的圓暈開（半徑）', 'lib/shared/theme/theme_reveal_scope.dart:84', 450, 'easeInOutCubic', 940, 'px', None),
    ('fade', '淡入淡出（內容、紙蓋上）', 'lib/shared/theme/app_tokens.dart:330', 250, 'easeInOut', 255, 'alpha', 'round'),
    ('skeleton.local', '骨架換場每個位置的淡換（420ms）', 'lib/shared/widgets/skeleton/skeleton_reveal.dart:43', 420, 'easeInOut', 255, 'alpha', 'round'),
    ('comic.pan', '漫畫放大時左右甩動', 'lib/features/comic_reader/comic_strip_view.dart:742', 400, 'decelerate', 300, 'px', None),
    ('dragOverflow', '拖曳溢出文字放開後', 'lib/shared/widgets/text/drag_overflow_text.dart:415', 300, 'decelerate', 120, 'px', None),
]


def extra_curve(name: str, exact: bool = False) -> Curve:
    if name == 'decel15':
        return lambda t: 1 - (1 - t) ** 3
    if name.startswith('hermite'):
        s = float(name[len('hermite'):])
        return lambda t: s * (t**3 - 2 * t * t + t) + 3 * t * t - 2 * t**3
    if name == 'emphasized':
        def make(ex):
            mx, my = 0.166666, 0.4
            first = (exact_cubic if ex else flutter_cubic)(0.05 / mx, 0 / my, 0.133333 / mx, 0.06 / my)
            sx, sy = 1 - mx, 1 - my
            second = (exact_cubic if ex else flutter_cubic)((0.208333 - mx) / sx, (0.82 - my) / sy, (0.25 - mx) / sx, (1 - my) / sy)
            return lambda t: first(t / mx) * my if t < mx else second((t - mx) / sx) * sy + my
        return make(exact)
    return curve(name, exact)


def build(dpr: float, exact: bool = False) -> list[Track]:
    tracks: list[Track] = []
    for hz in (60, 120):
        for key, label, where, ms, name, travel, unit, snap in INVENTORY:
            f, g = extra_curve(name, exact=exact), extra_curve(name, exact=True)
            T = ms / 1000
            ts = frame_times(T, hz)
            raw = [f(t / T) * travel for t in ts]
            ex = raw if exact else [g(t / T) * travel for t in ts]
            scale = 1.0 if unit == 'alpha' else dpr
            if snap == 'round':
                drawn = [snap_round(v * scale) for v in raw]
            elif snap == 'away':
                drawn = [snap_away(v * scale) for v in raw]
            else:
                drawn = [v * scale for v in raw]
            tr = Track(key, label, hz, raw, drawn, unit, ex)
            tr.notes = {'where': where, 'ms': ms, 'curve': name}
            tracks.append(tr)
    return tracks


def chained_page_turn(hz: int, dpr: float, ms: int, tap_at: float, exact: bool = False) -> dict:
    """連點翻頁：第一下翻到 [tap_at]（0–1 的時間）時第二下從當下位置重起一條 easeOutCubic。"""
    page = 700 - 24 - 8.0
    f = curve('easeOutCubic', exact=exact)
    T = ms / 1000
    dt = 1 / hz
    k = round(tap_at * T / dt)
    first = [f(min(i * dt / T, 1)) * page for i in range(k + 1)]
    here = first[-1]
    target = page * 2
    second = [here + f(min(i * dt / T, 1)) * (target - here) for i in range(math.ceil(T / dt) + 1)]
    v0, v1 = velocity_handoff(first, second, hz)
    raw = first + second[1:]
    drawn = [snap_round(v * dpr) for v in raw]
    return {
        'hz': hz,
        'ms': ms,
        'tapAtFrame': k,
        'speedBefore': v0,
        'speedAfter': v1,
        'jumpRatio': v1 / v0 if v0 else math.inf,
        'raw': raw,
        'drawn': drawn,
    }


FLUTTER_CURVES = (set(CUBICS) - {'legacyAccelerate'}) | {
    'decelerate', 'appSpring', 'easeInCubic.flipped',
}
APP_CURVES = (set(CUBICS) - {'easeIn', 'emphasizedAccelerate', 'linearToEaseOut', 'telegram'}) | {
    'emphasized', 'easeInCubic.flipped',
}


def check_samples(data):
    for group, names in [('curves', FLUTTER_CURVES), ('appCurves', APP_CURVES)]:
        samples = data.get(group) if isinstance(data, dict) else None
        if not isinstance(samples, dict) or set(samples) != names:
            raise ValueError(f'{group} 必須包含 {len(names)} 條指定曲線')
        worst = 0.0
        for name, values in samples.items():
            if not isinstance(values, list) or len(values) != 1001:
                raise ValueError(f'{group}/{name} 必須有 1001 點')
            f = extra_curve(name, exact=group == 'appCurves')
            for i, v in enumerate(values):
                if type(v) not in (int, float) or not math.isfinite(v):
                    raise ValueError(f'{group}/{name} 第 {i} 點缺少有效數值')
                error = abs(f(i / 1000) - v)
                if error >= 1e-12:
                    raise ValueError(f'{group}/{name} 第 {i} 點誤差 {error:.3g}')
                worst = max(worst, error)
        print(f'{group} 與 Dart 最大差 {worst:.3g}（{len(names)} 條，各 1001 點）')


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default='/var/tmp/motion-audit')
    ap.add_argument('--check', help='核對 curves-dart.json 兩組曲線，不產生報告')
    ap.add_argument('--exact', action='store_true', help='三次貝茲曲線解到浮點精度（AppCubic），輸出 curves-exact.*')
    args = ap.parse_args()
    suffix = '-exact' if args.exact else ''
    out = Path(args.out)
    if args.check:
        try:
            check_samples(json.loads(Path(args.check).read_text(encoding='utf-8')))
        except (OSError, ValueError, OverflowError) as error:
            print(error, file=sys.stderr)
            return 1
        return 0

    out.mkdir(parents=True, exist_ok=True)
    result = {}
    for dpr in (DPR_TEST, DPR_PHONE):
        tracks = build(dpr, exact=args.exact)
        result[str(dpr)] = [
            {'key': t.key, 'label': t.label, 'hz': t.hz, 'unit': t.unit, **t.notes, 'metrics': metrics(t), 'raw': t.raw, 'drawn': t.drawn}
            for t in tracks
        ]
        result[f'chain@{dpr}'] = [
            chained_page_turn(hz, dpr, ms, at, exact=args.exact) for hz in (60, 120) for ms in (160, 260, 400) for at in (0.25, 0.5)
        ]
    (out / f'curves{suffix}.json').write_text(json.dumps(result, ensure_ascii=False))
    lines = ['| 段 | Hz | dpr | 幀 | 第一步 | 最大步 | 位置誤差 | 步幅誤差 | 速度折返 | 中途不動 |', '|' + '---|' * 10]
    for dpr in (DPR_TEST, DPR_PHONE):
        for t in result[str(dpr)]:
            m = t['metrics']
            lines.append(
                f"| {t['key']} | {t['hz']} | {dpr} | {m['frames']} | {m['firstStepShare']:.1%} | {m['maxStepShare']:.1%} | "
                f"{m.get('maxPosErrPx', 0):.2f} | {m.get('maxStepRelErr', 0):.1%} | {m.get('accelFlips', 0)} | {m['drawnStillMid']} |"
            )
    lines += ['', '| 連點翻頁 | Hz | 時長 | 第二下在第幾格 | 之前速度 | 之後速度 | 倍數 |', '|' + '---|' * 7]
    for c in result[f'chain@{DPR_PHONE}']:
        lines.append(
            f"| | {c['hz']} | {c['ms']} | {c['tapAtFrame']} | {c['speedBefore']:.0f} | {c['speedAfter']:.0f} | {c['jumpRatio']:.1f} |"
        )
    (out / f'curves{suffix}.md').write_text('\n'.join(lines) + '\n')
    print(f'寫入 {out}/curves{suffix}.json、curves{suffix}.md')
    return 0


if __name__ == '__main__':
    sys.exit(main())
