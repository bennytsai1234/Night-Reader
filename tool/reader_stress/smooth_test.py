"""直接篡改實體步距、段落位置、紙面與工作量，避免只測觸控位置。"""
from itertools import accumulate
import json
from pathlib import Path
import sys

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from smooth import inspect, moving_blocks, rhythm, transition, work_spikes


def steps(actual, expected):
    return rhythm([dict(frame=i, target=t, painted=y, position=t)
                   for i, (y, t) in enumerate(zip(accumulate(actual, initial=0),
                                                 accumulate(expected, initial=0), strict=True))])


@pytest.mark.parametrize('actual,expected,kind', [
    ([3, 1, 3, 1], [2]*4, '減速步距忽增'),
    ([0, 2, 0, 2], [1]*4, '減速步距忽增'),
    ([0, 0, 0, 2], [.5]*4, '低速停走後跳格'),
    ([0, 0, 0, 1, 1, 1], [.5]*6, '停走分布不均'),
    ([5, 4, 3, 1], [5, 4, 3, 0], '停穩跳變'),
    ([5, 4, 0, 0], [5, 4, 3, 0], '位移跳變'),
])
def test_bad_cadence(actual, expected, kind):
    assert kind in [r['kind'] for r in steps(actual, expected)]


def test_rounding_alternates_one_and_zero_without_failing():
    assert not steps([3, 2, 2, 1, 0, 1, 0, 0], [3, 2, 2, .5, .5, .5, .5, 0])


def page(y, height=64):
    """每段 32 實體像素，繪製位置 y 時畫面上露出的段落。"""
    return [[0, n, 32*n - y, 32*(n+1) - y] for n in range(8) if 32*(n+1) > y and 32*n < y + height]


def moving(ys):
    return [dict(frame=i, painted=y, blocks=page(y)) for i, y in enumerate(ys)]


def test_moving_blocks_follow_the_painted_position():
    assert not moving_blocks(moving([0, 3, 5, 9, 9]), 64)


@pytest.mark.parametrize('defect,kind', [('blank', '段落缺口'), ('line', '段落位置改變'),
                                          ('swap', '段落順序錯誤')])
def test_one_frame_flash_in_moving_content(defect, kind):
    rows = moving([0, 3, 5, 9, 9])
    middle = rows[2]['blocks']
    if defect == 'blank':
        middle.pop(1)
    if defect == 'line':
        middle[1][2:] = [middle[1][2] + 1, middle[1][3] + 1]
    if defect == 'swap':
        middle[0][:2], middle[1][:2] = middle[1][:2], middle[0][:2]
    errors = moving_blocks(rows, 64)
    assert kind in [e['kind'] for e in errors if e['frame'] == 2]
    assert not [e for e in errors if e['frame'] not in (2, 3)]


def change(i, paper, position=0, blocks=None, cover=None):
    if cover is None:
        cover = 'none' if paper == 0 else 'covered' if paper == 1 else 'fade' if i < 10 else 'reveal'
    return dict(frame=i, paper=paper, position=position, cover=cover,
                blocks=page(0) if blocks is None else blocks)


def test_jump_under_full_cover_is_allowed_visible_jump_is_not():
    rows = [change(i, min(i, 20-i)/10, position=0 if i < 10 else 123,
                   blocks=page(0) if i < 10 else page(5)) for i in range(21)]
    assert not transition(rows)
    rows[4]['paper'] = 1
    rows[19]['position'] = 150
    errors = transition(rows)
    assert any(e['frame'] == 4 and e['kind'] == '紙面透明度跳變' for e in errors)
    assert any(e['frame'] == 20 and e['kind'] == '換場位置跳變' for e in errors)


def test_work_spikes_are_only_diagnostics():
    rows = [dict(frame=i, work=dict(rebuilt=3, laidOut=5)) for i in range(16)]
    assert not work_spikes(rows)
    rows[5]['work']['rebuilt'] = 30
    rows[9]['work']['laidOut'] = 81
    assert [(r['frame'], r['kind']) for r in work_spikes(rows)] == [(5,'rebuilt'), (9,'laidOut')]


def test_paper_skipping_one_frame_is_a_jump():
    # 固定時鐘：淡入每拍 1/30、掀開每拍 1/72。少一拍等於一次走兩步。
    rows = [change(i, min(i / 30, 1), cover='none' if i == 0 else 'fade' if i < 30 else 'covered')
            for i in range(31)]
    rows += [change(31 + i, 1 - i / 72, cover='reveal') for i in range(1, 73)]
    rows[-1]['cover'] = 'none'
    assert not transition(rows)
    del rows[12]
    del rows[60]
    for i, row in enumerate(rows):
        row['frame'] = i
    assert [e['frame'] for e in transition(rows) if e['kind'] == '紙面透明度跳變'] == [12, 60]


def test_paper_state_flash_even_under_opaque_cover():
    rows = [change(i, min(i, 10, 30-i)/10) for i in range(31)]
    assert not transition(rows)
    rows[15]['cover'] = 'reveal'
    assert transition(rows) == [dict(frame=15, kind='紙狀態單幀跳動')]


def test_visible_text_flashes_under_fading_cover():
    rows = [change(i, min(i, 20-i)/10, blocks=page(0) if i < 10 else page(40))
            for i in range(21)]
    assert not transition(rows)
    rows[3]['blocks'] = page(0)[1:]
    rows[19]['blocks'] = page(41)
    flashes = [e['frame'] for e in transition(rows) if e['kind'] == '換場正文單幀閃爍']
    assert flashes == [3, 19]


def test_content_swapped_before_paper_covers():
    rows = [change(i, min(i, 20-i)/10, blocks=page(0) if i < 10 else page(40))
            for i in range(21)]
    rows[9]['blocks'] = page(40)
    assert [e['kind'] for e in transition(rows)] == ['換場正文變動']


def test_unsampled_transition_cannot_pass():
    rows = [dict(frame=i, paper=min(i, 20-i)/10, position=0) for i in range(21)]
    with pytest.raises(ValueError, match='段落'):
        transition(rows)


def test_transition_catches_rendered_shift_at_rest():
    rows = [dict(change(i, min(i, 20-i)/10), painted=0) for i in range(21)]
    rows[-1]['painted'] = 1
    assert transition(rows) == [dict(frame=20, kind='換場位置跳變')]


def test_numeric_capture_checks_motion_and_blocks(tmp_path):
    rows = []
    for phase in ('fling', 'auto'):
        for pos in (0, 2, 2.5, 3, 3):
            rows.append(dict(frame=len(rows), phase=phase, position=pos, painted=pos, target=pos,
                             blocks=page(snap_pos(pos)), paper=0, cover='none',
                             work=dict(rebuilt=1, laidOut=2)))
    path = tmp_path / 'frames.json'
    data = dict(rows=rows, mode='rhythm', size=[10, 64])
    path.write_text(json.dumps(data))
    assert not inspect(tmp_path, 'rhythm')['errors']
    with pytest.raises(ValueError, match='取樣模式不符'):
        inspect(tmp_path)
    rows[-1]['painted'] += 2
    rows[-1]['blocks'] = page(snap_pos(rows[-1]['painted']))
    path.write_text(json.dumps(data))
    assert inspect(tmp_path, 'rhythm')['errors'][-1]['kind'] == '停穩跳變'
    rows[-1].update(painted=3, blocks=page(3))
    rows[3]['blocks'].pop(1)
    rows[6]['paper'] = .01
    path.write_text(json.dumps(data))
    found = {(e['frame'], e['kind']) for e in inspect(tmp_path, 'rhythm')['errors']}
    assert {(3, '段落缺口'), (6, '捲動中閃現遮罩')} <= found
    assert {frame for frame, _ in found} == {3, 6}
    rows.pop(1)
    path.write_text(json.dumps(data))
    with pytest.raises(ValueError, match='幀序不完整'):
        inspect(tmp_path, 'rhythm')


def snap_pos(y):
    from quality import snap
    return snap(y)


@pytest.mark.parametrize('seeds', [
    [dict(seed=9, start=9, runs=2)],
    [dict(seed=10, start=9, runs=2)],
    [dict(seed=9), dict(seed=11)],
    [dict(seed=9), dict(seed=9)],
    [dict(seed=True)],
    [dict(seed=9, start=9, runs=2), dict(seed=10)],
    [dict(seed=9, start=9, runs=True)],
])
def test_incomplete_seed_range(seeds):
    from smooth import check_seeds
    with pytest.raises(ValueError):
        check_seeds(seeds)


def test_legacy_seed_range(capsys):
    from smooth import check_seeds
    check_seeds([dict(seed=9), dict(seed=10)])
    assert '首尾' in capsys.readouterr().err
