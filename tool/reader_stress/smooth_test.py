"""直接篡改實體步距、像素、紙面與工作量，避免只測觸控位置。"""
from itertools import accumulate
import json
from pathlib import Path
import sys

from PIL import Image, ImageDraw
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from smooth import inspect, picture_errors, rhythm, transition, work_spikes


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


def pages():
    book = Image.new('RGBA', (32, 96))
    for i in range(96):
        ImageDraw.Draw(book).line((1, i, 4 + i % 27, i), fill=(i, 0, i, 100+i))
    return [(y, book.crop((0, y, 32, y+64))) for y in (0, 3, 5)]


@pytest.mark.parametrize('defect', ['blank', 'tint', 'opacity', 'paper', 'line'])
def test_one_frame_flash_in_moving_content(defect):
    samples = pages()
    assert not picture_errors(samples, 2)
    middle = samples[1][1]
    if defect == 'line':
        middle.paste(middle.crop((0, 15, 32, 30)), (0, 16))
    if defect == 'blank':
        middle.paste((0, 0, 0, 0), (0, 16, 32, 30))
    if defect == 'tint':
        middle.putpixel((5, 22), (25, 0, 224, 125))
    if defect == 'opacity':
        middle.putpixel((5, 22), (25, 0, 25, 124))
    if defect == 'paper':
        middle.paste((255, 255, 255, 255), (0, 0, 32, 64))
    errors = picture_errors(samples, 2)
    assert dict(frame=1, kind='單幀閃爍') in [dict(frame=e['frame'], kind=e['kind']) for e in errors]
    if defect == 'line':
        assert errors[0]['kind'] == '字行位移不一致'


def test_jump_under_full_cover_is_allowed_visible_jump_is_not():
    rows = [dict(frame=i, paper=min(i, 20-i)/10, position=0 if i < 10 else 123, text='steady')
            for i in range(21)]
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


def test_skeleton_flash_even_under_opaque_cover():
    rows = [dict(frame=i, paper=min(i, 10, 22-i)/10, position=0, veil='steady', text='steady')
            for i in range(23)]
    rows[11]['veil'] = 'blank'
    assert transition(rows) == [dict(frame=11, kind='骨架單幀閃爍')]


def test_visible_text_flashes_under_fading_cover():
    rows = [dict(frame=i, paper=min(i, 20-i)/10, position=0,
                 text='old' if i < 10 else 'new') for i in range(21)]
    assert not transition(rows)
    rows[3]['text'] = 'blank'
    rows[19]['text'] = 'tinted'
    assert [e['frame'] for e in transition(rows) if e['kind'] == '換場正文單幀閃爍'] == [3, 19]


def test_unsampled_transition_cannot_pass():
    rows = [dict(frame=i, paper=min(i, 20-i)/10, position=0) for i in range(21)]
    with pytest.raises(ValueError, match='正文取樣'):
        transition(rows)


def test_transition_catches_rendered_shift_at_rest():
    rows = [dict(frame=i, paper=min(i, 20-i)/10, position=0, painted=0, text='steady')
            for i in range(21)]
    rows[-1]['painted'] = 1
    assert transition(rows) == [dict(frame=20, kind='換場位置跳變')]


def test_numeric_capture_checks_motion_without_images(tmp_path):
    rows = []
    for phase in ('fling', 'auto'):
        for pos in (0, 2, 2.5, 3, 3):
            rows.append(dict(frame=len(rows), phase=phase, position=pos,
                             painted=pos, target=pos, work=dict(rebuilt=1, laidOut=2)))
    path = tmp_path / 'frames.json'
    data = dict(rows=rows, mode='rhythm', size=[10, 20])
    path.write_text(json.dumps(data))
    assert not inspect(tmp_path, 'rhythm')['errors']
    with pytest.raises(ValueError, match='取樣模式不符'):
        inspect(tmp_path)
    rows[-1]['painted'] += 2
    path.write_text(json.dumps(data))
    assert inspect(tmp_path, 'rhythm')['errors'][-1]['kind'] == '停穩跳變'
    rows.pop(1)
    path.write_text(json.dumps(data))
    with pytest.raises(ValueError, match='幀序不完整'):
        inspect(tmp_path, 'rhythm')


def test_stream_keeps_only_flash_evidence(tmp_path):
    from io import BytesIO
    from smooth import stream_pixels

    def packet(i, image):
        png = BytesIO()
        image.save(png, format='PNG')
        row = dict(frame=i, phase='fling', painted=0, blocks=[[0, 0, 0, 64]])
        return (json.dumps(dict(row=row, length=png.tell())) + '\n').encode() + png.getvalue()

    page = pages()[0][1]
    clean = b''.join(packet(i, page) for i in range(5))
    stream_pixels(tmp_path, BytesIO(clean))
    assert not list(tmp_path.glob('*.png'))
    broken = page.copy()
    broken.paste((0, 0, 0, 0), (0, 0, 32, 64))
    stream_pixels(tmp_path, BytesIO(clean + packet(5, broken) + packet(6, page)))
    records = json.loads((tmp_path / 'pixels.json').read_text())
    assert '整段空白' in {e['kind'] for e in records[5]['issues']}
    assert '單幀閃爍' in {e['kind'] for e in records[6]['issues']}
    assert {p.stem for p in tmp_path.glob('*.png')} == {'3', '4', '5', '6'}
    with pytest.raises(ValueError, match='資料不完整'):
        stream_pixels(tmp_path, BytesIO(clean[:-1]))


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
