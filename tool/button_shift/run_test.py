"""報表要保留失敗步驟，不能讓缺測看起來像零位移。"""
import json
from pathlib import Path
import runpy

import pytest

report = runpy.run_path(str(Path(__file__).with_name('run.py')))['report']
step = dict(area='reader', key='reader01', label='翻頁', timeout=False, drag=False,
            presses=1, frames=10, items=[])


def record(root, *steps):
    folder = root / 'app'
    folder.mkdir()
    (folder / 'steps.jsonl').write_text(
        ''.join(json.dumps(s) + '\n' for s in steps), encoding='utf-8')


@pytest.mark.parametrize('bad', [
    dict(step, timeout=True), dict(step, frames=0),
    dict(area='reader', key='reader01', missed='未選到'),
])
def test_incomplete_still_writes_tables(tmp_path, bad):
    record(tmp_path, bad)
    assert report(tmp_path) == 1
    assert 'reader01' in (tmp_path / 'actions.tsv').read_text(encoding='utf-8')
    assert (tmp_path / 'positions.tsv').exists()
    assert (tmp_path / 'shifts.tsv').exists()


def test_empty_session_and_missing_area(tmp_path):
    record(tmp_path)
    assert report(tmp_path) == 1
    (tmp_path / 'app/steps.jsonl').write_text(json.dumps(step), encoding='utf-8')
    assert report(tmp_path, {'app': ['reader', 'tabs']}) == 1
    assert report(tmp_path, {'app': ['reader'], 'marks': ['reader']}) == 1


def test_drag_navigation_and_motion_are_not_failures(tmp_path):
    item = dict(name='下一頁', pressed=True, start=[1, 2], axes=[1, 0], end=[1, 0], peak=3)
    record(tmp_path, step, dict(step, key='drag', drag=True, frames=0),
           dict(step, key='back', presses=0, frames=0), dict(step, key='tap', items=[item]))
    (tmp_path / 'app/replay.log').write_text(
        'SHIFT_DONE reader/reader01 reader/drag reader/back reader/tap\n', encoding='utf-8')
    assert report(tmp_path, {'app': ['reader']}) == 0
    assert '下一頁' in (tmp_path / 'shifts.tsv').read_text(encoding='utf-8')


def test_only_requested_images_required(tmp_path):
    record(tmp_path, dict(step, images=[0, 10]))
    assert report(tmp_path) == 0
    assert '.png' not in (tmp_path / 'actions.tsv').read_text(encoding='utf-8')
    assert report(tmp_path, shots={'reader02'}) == 1
    assert report(tmp_path, shots={'reader01'}) == 1
    for frame in [0, 10]:
        (tmp_path / f'app/reader01-{frame}.png').touch()
    assert report(tmp_path, shots={'reader01'}) == 1
    for frame in [0, 10]:
        (tmp_path / f'app/reader01-{frame}.png').write_bytes(b'png')
    assert report(tmp_path, shots={'reader01'}) == 0


def test_truncated_record_preserves_reports(tmp_path):
    record(tmp_path, step)
    target = tmp_path / 'actions.tsv'
    target.write_bytes(b'previous')
    with (tmp_path / 'app/steps.jsonl').open('a') as f:
        f.write('{')
    assert report(tmp_path) == 1
    assert target.read_bytes() == b'previous'


def test_missing_peak_even_when_unlisted(tmp_path):
    item = dict(name='文字', pressed=True, start=[0, 0], axes=[1, 0], end=[1, 0], peak=4)
    record(tmp_path, dict(step, images=[0, 10], items=[item]))
    for frame in [0, 10]:
        (tmp_path / f'app/reader01-{frame}.png').write_bytes(b'png')
    assert report(tmp_path, shots={'reader01'}) == 1


@pytest.mark.parametrize('platform', ['linux', 'darwin', 'win32'])
def test_replay_uses_workspace_lock(tmp_path, monkeypatch, platform):
    from unittest.mock import patch
    import sys

    replay = runpy.run_path(str(Path(__file__).with_name('run.py')))['replay']
    monkeypatch.setattr(sys, 'platform', platform)
    monkeypatch.delenv('FLUTTER_TEST_WALL', raising=False)
    shell = 'bash'
    if platform == 'win32':
        shell = tmp_path / 'Git' / 'bin' / 'bash.exe'
        shell.parent.mkdir(parents=True)
        shell.touch()
        monkeypatch.setattr('shutil.which', lambda _: str(tmp_path / 'Git' / 'cmd' / 'git.exe'))
    with patch('subprocess.Popen') as start:
        proc = start.return_value.__enter__.return_value
        proc.stdout = ['測試失敗\n']
        proc.returncode = 41
        assert replay(tmp_path / 'app', ['tabs'], False, False, '') == 41
        command = start.call_args.args[0]
        assert command[:2] == [str(shell), 'tool/flutter_test.sh']
        assert command[-1] == 'test/animation_survey/tabs_survey_test.dart'
        wall = start.call_args.kwargs['env'].get('FLUTTER_TEST_WALL')
        assert wall == (None if platform == 'linux' else '0')


@pytest.mark.parametrize('keys', [
    ['reader01'], ['reader02', 'reader01'], ['reader01', 'reader01', 'reader02'],
])
def test_replay_requires_exact_steps(tmp_path, keys):
    record(tmp_path, *(dict(step, key=k) for k in keys))
    (tmp_path / 'app/replay.log').write_text(
        'SHIFT_DONE reader/reader01 reader/reader02\r\n', encoding='utf-8')
    assert report(tmp_path, {'app': ['reader']}) == 1
    assert report(tmp_path) == 1


def test_only_historical_report_can_omit_completion(tmp_path):
    record(tmp_path, step)
    assert report(tmp_path, {'app': ['reader']}) == 1
    assert report(tmp_path) == 0


@pytest.mark.parametrize('log', [
    'SHIFT_START reader\nSHIFT reader/reader01\n',
    'SHIFT_START reader tabs\nSHIFT_DONE reader/reader01 reader/reader02\n',
    'SHIFT_START reader\nSHIFT_DONE reader/reader01\nSHIFT_DONE reader/reader02\n',
])
def test_incomplete_new_replay_not_treated_as_historical(tmp_path, log):
    record(tmp_path, step, dict(step, key='reader02'))
    (tmp_path / 'app/replay.log').write_text(log, encoding='utf-8')
    assert report(tmp_path) == 1


def test_missed_note_is_not_an_extra_step(tmp_path, capsys):
    record(tmp_path, step, dict(area='reader', key='reader01', missed='字級 小、大'))
    (tmp_path / 'app/replay.log').write_text(
        'SHIFT_START reader\nSHIFT_DONE reader/reader01\n', encoding='utf-8')
    assert report(tmp_path, {'app': ['reader']}) == 1
    assert '操作缺漏' not in capsys.readouterr().err
