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
    for name in ('run_all.sh', 'make_pages.py', 'jumps.py'):
        shutil.copy(tool / name, runner)
    shutil.copy(tool.parent / 'test_resources.sh', runner.parent)
    flutter = tmp_path / 'flutter'
    flutter.write_text('#!/bin/sh\necho "SURVEY tabs/tabs01 sample"\n')
    flutter.chmod(0o755)
    env = dict(PATH=f"{tmp_path}:{os.environ['PATH']}", NR_SURVEY_ROOT=str(tmp_path))
    outputs = []
    for selected, success in [('tabs01', True), ('tabs01,tabs99', False)]:
        result = subprocess.run(['bash', str(runner / 'run_all.sh'), '--metrics', 'tabs'],
                                env=dict(env, SURVEY_ONLY=selected), capture_output=True,
                                text=True, timeout=10)
        assert (result.returncode == 0) == success, result
        if not success:
            assert 'tabs99' in result.stderr
        outputs.append(Path((tmp_path / '.local/last-survey').read_text().strip()))
    assert outputs[0] != outputs[1]
    assert all((out / 'logs/tabs-light.log').exists() for out in outputs)
