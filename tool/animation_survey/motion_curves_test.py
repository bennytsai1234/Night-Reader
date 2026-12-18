"""固定取樣缺漏、錯誤公式與半像素取整的回歸測試。"""
from pathlib import Path
import sys

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import motion_curves as motion


@pytest.fixture(scope='module')
def samples():
    def table(names, exact):
        result = {}
        for name in names:
            f = motion.extra_curve(name, exact=exact)
            result[name] = [f(i / 1000) for i in range(1001)]
        return result
    return {'curves': table(motion.FLUTTER_CURVES, False),
            'appCurves': table(motion.APP_CURVES, True)}


def test_require_both_complete_tables(samples):
    motion.check_samples(samples)
    with pytest.raises(ValueError):
        motion.check_samples({'curves': {'easeIn': [0, 1]}})
    with pytest.raises(ValueError):
        motion.check_samples({'curves': samples['curves']})


@pytest.mark.parametrize('bad', [None, True, float('nan'), float('inf'), 0.0])
def test_invalid_app_curve_point(samples, bad):
    values = samples['appCurves']['easeOutCubic'].copy()
    values[500] = bad
    with pytest.raises(ValueError, match='easeOutCubic 第 500'):
        motion.check_samples(dict(samples, appCurves=dict(samples['appCurves'], easeOutCubic=values)))


def test_short_table_and_old_reversed_curve_are_rejected(samples):
    for name, values in [('easeIn', [0, 1]), ('easeInCubic.flipped', samples['appCurves']['easeInCubic.flipped'])]:
        with pytest.raises(ValueError, match=name):
            motion.check_samples(dict(samples, curves={**samples['curves'], name: values}))


def test_exact_chain_uses_app_curve():
    legacy = motion.chained_page_turn(120, 3, 400, 0.5)
    app = motion.chained_page_turn(120, 3, 400, 0.5, exact=True)
    assert app['raw'][1] != legacy['raw'][1]
    assert app['raw'][1] == pytest.approx(motion.exact_cubic(*motion.CUBICS['easeOutCubic'])(1 / 48) * 668)


@pytest.mark.parametrize('sign', [-1, 1])
def test_half_pixel_matches_reader(sign):
    assert motion.snap_round(sign * 2.5) == sign * 3
    assert motion.snap_round(sign * (2.5 - 1e-11)) == sign * 3
    assert motion.snap_round(sign * (2.5 - 1e-8)) == sign * 2
