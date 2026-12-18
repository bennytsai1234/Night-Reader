"""兩種輸出都要找得到同一次閃爍，缺幀不能算通過。"""
import json
from pathlib import Path
import sys

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import make_pages as pages


def capture(root, monkeypatch):
    rec = root / 'tmp'
    rec.mkdir(parents=True)
    monkeypatch.setattr(pages, 'REC', str(rec))
    monkeypatch.setattr(pages, 'PAGES', str(root / 'pages'))
    step = dict(key='tabs01', label='切換', area='tabs')
    (rec / 'survey-manifest.jsonl').write_text(json.dumps(step) + '\n')
    for mode in ('light', 'dark'):
        path = rec / f'tabs01-{mode}'
        path.mkdir()
        meta = dict(width=16, height=16, costs=[1]*11, phases=['動畫']*11)
        meta['tapMs'] = 0 if mode == 'light' else 7.001
        (path / 'meta.json').write_text(json.dumps(meta))
        (path / 'frames.rgba').write_bytes(b''.join(
            bytes([255 if i == 5 else 0]*3 + [255])*256 for i in range(11)))
    return step


def test_same_flash_without_building_viewer(tmp_path, monkeypatch):
    calls, results = [], []
    monkeypatch.setattr(pages.subprocess, 'run', lambda *args, **kw: calls.append(args))
    for viewer in (False, True):
        root = tmp_path / str(viewer)
        step = capture(root, monkeypatch)
        pages.build_area('tabs', [step], viewer=viewer)
        assert len(calls) == int(viewer)
        pages.overview()
        rows = json.loads((root / 'pages/overview.json').read_text())
        assert rows[0]['light']['responseMs'] == 1
        assert rows[0]['dark']['responseMs'] == 8.001
        assert rows[0]['light']['jumps'] and rows[0]['dark']['jumps']
        assert not list(root.rglob('frames.rgba'))
        results.append(rows)
    assert results[0] == results[1]


@pytest.mark.parametrize('problem', ['missing', 'truncated', 'timeout'])
def test_missing_evidence_fails(tmp_path, monkeypatch, problem):
    step = capture(tmp_path, monkeypatch)
    path = tmp_path / 'tmp/tabs01-dark/frames.rgba'
    if problem == 'missing':
        path.unlink()
    elif problem == 'truncated':
        path.write_bytes(path.read_bytes()[:-1024])
    else:
        step.update(timedOut=True, mode='dark')
        (tmp_path / 'tmp/survey-manifest.jsonl').write_text(json.dumps(step))
    with pytest.raises(ValueError, match='缺少完整'):
        pages.build_area('tabs', [step], viewer=False)


def test_each_requested_step_needs_both_modes(tmp_path):
    for mode in ('light', 'dark'):
        (tmp_path / f'tabs-{mode}.log').write_text('SURVEY tabs/tabs01 sample\n')
    pages.check_coverage(tmp_path, ['tabs'], 'tabs01')
    with pytest.raises(ValueError, match='tabs99'):
        pages.check_coverage(tmp_path, ['tabs'], 'tabs01,tabs99')
    (tmp_path / 'tabs-dark.log').write_text('')
    with pytest.raises(ValueError, match='淺深色'):
        pages.check_coverage(tmp_path, ['tabs'], '')


@pytest.mark.skipif(sys.platform != 'linux', reason='Linux shell entry point')
def test_batch_isolated_and_missing_key_rejected():
    from tempfile import TemporaryDirectory
    with TemporaryDirectory(dir="/var/tmp") as folder:
        check_batch(Path(folder))


def check_batch(tmp_path):
    import os
    import shutil
    import subprocess

    tool = Path(__file__).resolve().parent
    runner = tmp_path / 'tool/animation_survey'
    runner.mkdir(parents=True)
    (runner.parent / 'frame_viewer').mkdir()
    shutil.copy(tool.parent / 'frame_viewer/diagnose.py', runner.parent / 'frame_viewer')
    for name in ('run_all.sh', 'make_pages.py', 'jumps.py'):
        shutil.copy(tool / name, runner)
    shutil.copy(tool.parent / 'test_resources.sh', runner.parent)
    flutter = tmp_path / 'flutter'
    flutter.write_text('#!/bin/sh\necho "SURVEY tabs/tabs01 sample"\n')
    flutter.chmod(0o755)
    env = dict(PATH=f"{tmp_path}:{os.environ['PATH']}", NR_SURVEY_ROOT=str(tmp_path))
    outputs = []
    for selected, success in [('tabs01', True), ('tabs01,tabs99', False)]:
        result = subprocess.run(['bash', str(runner / 'run_all.sh'), '--metrics'],
                                env=dict(env, SURVEY_ONLY=selected), capture_output=True,
                                text=True, timeout=10)
        assert (result.returncode == 0) == success, result
        assert result.stdout.count(" 開始 ") == 2
        if not success:
            assert 'tabs99' in result.stderr
        outputs.append(Path((tmp_path / '.local/last-survey').read_text().strip()))
    assert outputs[0] != outputs[1]
    assert all((out / 'logs/tabs-light.log').exists() for out in outputs)


def stream_metrics(path):
    from io import BytesIO
    raw = path / 'frames.rgba'
    data = raw.read_bytes()
    stream = bytearray(b'RGBA1 16 16\n')
    previous = None
    for offset in range(0, len(data), 1024):
        frame = data[offset:offset + 1024]
        stream.extend(b'\0' if frame == previous else b'\1' + frame)
        previous = frame
    pixels = pages.jumps.read_pixels(BytesIO(stream))
    data = pages.jumps.metrics(pixels)
    raw.unlink()
    meta = path / 'meta.json'
    meta.write_text(json.dumps(dict(json.loads(meta.read_text()), pixelMetrics=data)))
    return data


def test_stream_and_recording_agree(tmp_path, monkeypatch):
    step = capture(tmp_path, monkeypatch)
    for mode in ('light', 'dark'):
        path = tmp_path / f'tmp/tabs01-{mode}'
        expected = pages.jumps.analyze(path)
        stream_metrics(path)
        assert expected and pages.jumps.analyze(path) == expected
    pages.build_area('tabs', [step], viewer=False)
    pages.overview()
    rows = json.loads((tmp_path / 'pages/overview.json').read_text())
    assert rows[0]['light']['jumps'] == rows[0]['dark']['jumps'] != []


def test_stream_rejects_missing_pixels_and_metrics(tmp_path, monkeypatch):
    capture(tmp_path, monkeypatch)
    path = tmp_path / 'tmp/tabs01-light'
    raw = path / 'frames.rgba'
    pixels = raw.read_bytes()
    raw.write_bytes(pixels[:-1])
    with pytest.raises(ValueError, match='缺少完整像素'):
        stream_metrics(path)
    raw.write_bytes(pixels[:-1024])
    stream_metrics(path)
    with pytest.raises(ValueError, match='缺少完整幀資料'):
        pages.jumps.analyze(path)


@pytest.mark.parametrize('key, invalid', [
    ('nudge', 'false'), ('step', True), ('area', 1.01),
    ('skip', -1), ('area', float('nan')), ('step', float('inf')),
])
def test_bad_metric_cannot_hide_a_flash(tmp_path, monkeypatch, key, invalid):
    capture(tmp_path, monkeypatch)
    path = tmp_path / 'tmp/tabs01-light'
    stream_metrics(path)
    meta = path / 'meta.json'
    data = json.loads(meta.read_text())
    data['pixelMetrics'][key][5] = invalid
    meta.write_text(json.dumps(data))
    with pytest.raises(ValueError, match='像素數值錯誤'):
        pages.jumps.analyze(path)


def test_filter_preserves_order_and_separates_shared_prefixes():
    areas = ['launch', 'launch2', 'download', 'mine', 'mine2']
    assert pages.selected_areas(areas, 'minez01, launch02,download07b') == [
        'launch2', 'download', 'mine2']
    assert pages.selected_areas(areas, 'mine07,mine08,launch01') == ['launch', 'mine']
    for invalid in ['minez01', ', ', 'x01']:
        with pytest.raises(ValueError):
            pages.selected_areas(['mine'], invalid)


def test_coverage_rejects_duplicate_steps(tmp_path):
    for mode in ('light', 'dark'):
        (tmp_path / f'tabs-{mode}.log').write_text('SURVEY tabs/tabs01 sample\n' * 2)
    with pytest.raises(ValueError, match='重複'):
        pages.check_coverage(tmp_path, ['tabs'], '')


def test_manifest_keeps_distinct_style_names(tmp_path, monkeypatch):
    monkeypatch.setattr(pages, 'REC', str(tmp_path))
    rows = [dict(key='mine07', mode='light', label='淺色風格：選素色'),
            dict(key='mine07', mode='dark', label='深色風格：選紙墨')]
    (tmp_path / 'survey-manifest.jsonl').write_text(
        ''.join(json.dumps(row) + '\n' for row in rows))
    assert pages.manifest()[0]['label'] == '淺色風格：選素色／深色風格：選紙墨'


@pytest.mark.parametrize('invalid', [b'1 1\n', b'RGBA1 1 1\n\0', b'RGBA1 1 1\n\2',
                                     b'RGBA1 1 1\n\1abc', b'RGBA1 1 1\n\1abcd\3'])
def test_reject_invalid_stream(invalid):
    from io import BytesIO
    with pytest.raises(ValueError):
        list(pages.jumps.read_pixels(BytesIO(invalid)))
