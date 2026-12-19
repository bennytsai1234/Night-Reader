"""巡檢收尾：每一步淺色、深色都要有取樣，跳變寫進總覽，缺取樣不能算通過。"""
import json
from pathlib import Path
import sys

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import collect  # noqa: E402

SIZE = (393.0, 852.0)


def record(y0, y1, alpha=1.0):
    return ['fill', '底', 0.0, y0, 393.0, y1, 0.0, 0.0, SIZE[0], SIZE[1], alpha, None, False,
            False, 1.0]


def write_step(path, pops, tap_ms):
    """一段 11 幀的取樣；[pops] 為 True 時第 5 幀一幀冒出一大塊。"""
    path.mkdir(parents=True)
    frames = [{'f': -1}]
    for i in range(11):
        frame = {'f': i}
        if pops and i == 5:
            frame['set'] = {'1': record(100, 500)}
        frames.append(frame)
    (path / 'samples.json').write_text(json.dumps({
        'dpr': 3.0, 'size': list(SIZE), 'phases': ['動畫'] * 11, 'moving': [True] * 11,
        'mismatch': {'position': 0, 'alpha': 0, 'types': {}}, 'frames': frames}))
    (path / 'meta.json').write_text(json.dumps({
        'costs': [1] * 11, 'phases': ['動畫'] * 11, 'moving': [True] * 11, 'tapMs': tap_ms}))


def survey(root, monkeypatch, pops=True):
    samples = root / 'samples'
    samples.mkdir(parents=True)
    monkeypatch.setattr(collect, 'ROOT', str(root))
    monkeypatch.setattr(collect, 'SAMPLES', str(samples))
    step = dict(key='tabs01', label='切換', area='tabs')
    rows = [dict(step, mode=mode) for mode in ('light', 'dark')]
    (samples / 'survey-manifest.jsonl').write_text(''.join(json.dumps(r) + '\n' for r in rows))
    for mode, tap in (('light', 0), ('dark', 7.001)):
        write_step(samples / f'tabs01-{mode}', pops, tap)
    return step


def test_jumps_reach_the_overview(tmp_path, monkeypatch, capsys):
    step = survey(tmp_path, monkeypatch)
    collect.check_area('tabs', [step])
    out = capsys.readouterr().out
    assert 'JUMP tabs/tabs01-light 過程跳變 一幀冒出 第 5 格' in out
    assert 'JUMP tabs/tabs01-dark 過程跳變 一幀冒出 第 5 格' in out
    rows = collect.overview()
    assert rows == json.loads((tmp_path / 'overview.json').read_text(encoding='utf-8'))
    assert rows[0]['area'] == 'tabs'
    assert rows[0]['light']['responseMs'] == 1
    assert rows[0]['dark']['responseMs'] == 8.001
    assert rows[0]['light']['jumps'] and rows[0]['dark']['jumps']


def test_blind_frames_are_printed_per_step(tmp_path, monkeypatch, capsys):
    # 畫面在變（圖層有動）但取樣值沒變的幀，是數值看不到的，每步都要印出來。
    step = survey(tmp_path, monkeypatch)
    collect.check_area('tabs', [step])
    out = capsys.readouterr().out
    assert 'SAMPLES tabs/tabs01-light 數值看不到的幀=10/11' in out
    assert 'SAMPLES tabs/tabs01-dark 數值看不到的幀=10/11' in out


def test_smooth_step_has_no_jumps(tmp_path, monkeypatch, capsys):
    step = survey(tmp_path, monkeypatch, pops=False)
    collect.check_area('tabs', [step])
    assert 'JUMP' not in capsys.readouterr().out
    rows = collect.overview()
    assert rows[0]['light']['jumps'] == [] and rows[0]['dark']['jumps'] == []


@pytest.mark.parametrize('problem', ['samples', 'meta', 'timeout'])
def test_missing_evidence_fails(tmp_path, monkeypatch, problem):
    step = survey(tmp_path, monkeypatch)
    dark = tmp_path / 'samples' / 'tabs01-dark'
    if problem == 'samples':
        (dark / 'samples.json').unlink()
    elif problem == 'meta':
        (dark / 'meta.json').unlink()
    else:
        (tmp_path / 'samples' / 'survey-manifest.jsonl').write_text(
            json.dumps(dict(step, mode='dark', timedOut=True)) + '\n')
    with pytest.raises(ValueError, match='缺少完整'):
        collect.check_area('tabs', [step])


def test_each_requested_step_needs_both_modes(tmp_path):
    for mode in ('light', 'dark'):
        (tmp_path / f'tabs-{mode}.log').write_text(
            f'SURVEY tabs/tabs01 「切換」 {mode} 格數=30\nSURVEY_DONE tabs/tabs01\n', encoding='utf-8')
    collect.check_coverage(tmp_path, ['tabs'], 'tabs01')
    with pytest.raises(ValueError, match='tabs99'):
        collect.check_coverage(tmp_path, ['tabs'], 'tabs01,tabs99')
    (tmp_path / 'tabs-dark.log').write_text('')
    with pytest.raises(ValueError, match='未完成'):
        collect.check_coverage(tmp_path, ['tabs'], '')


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
    for name in ('run_all.sh', 'collect.py', 'jumps.py', 'overview.py'):
        shutil.copy(tool / name, runner)
    shutil.copy(tool.parent / 'test_resources.sh', runner.parent)
    flutter = tmp_path / 'flutter'
    flutter.write_text('#!/bin/sh\necho "$@"\necho "SURVEY tabs/tabs01 「切換」 $SURVEY_MODE 格數=30"\necho "SURVEY_DONE tabs/tabs01"\n', encoding='utf-8')
    flutter.chmod(0o755)
    env = dict(PATH=f"{tmp_path}:{os.environ['PATH']}", NR_SURVEY_ROOT=str(tmp_path))
    for flag in (None, 'FRAME_GC', 'FRAME_CPU'):
        options = {flag: '1'} if flag else {}
        result = subprocess.run(['bash', str(runner / 'run_all.sh'), '--metrics', 'tabs'],
                                env=dict(env, SURVEY_ONLY='tabs01', **options),
                                capture_output=True, text=True, timeout=10)
        assert result.returncode == 0, result
        root = Path((tmp_path / '.local/last-survey').read_text(encoding='utf-8').strip())
        for theme in ('light', 'dark'):
            log = (root / f'logs/tabs-{theme}.log').read_text(encoding='utf-8')
            assert ('--enable-vmservice' in log.splitlines()[0].split()) == bool(flag)
    outputs = []
    for selected, success in [('tabs01', True), ('tabs01,tabs99', False)]:
        result = subprocess.run(['bash', str(runner / 'run_all.sh'), '--metrics'],
                                env=dict(env, SURVEY_ONLY=selected), capture_output=True,
                                text=True, timeout=10)
        assert (result.returncode == 0) == success, result
        assert result.stdout.count(" 開始 ") == 2
        if not success:
            assert 'tabs99' in result.stderr
        outputs.append(Path((tmp_path / '.local/last-survey').read_text(encoding='utf-8').strip()))
    assert outputs[0] != outputs[1]
    assert all((out / 'logs/tabs-light.log').exists() for out in outputs)
    # 巡檢（不加 --metrics）的步驟沒有取樣：要報缺、不能通過。
    result = subprocess.run(['bash', str(runner / 'run_all.sh'), 'tabs'],
                            env=dict(env, SURVEY_ONLY='tabs01'), capture_output=True,
                            text=True, timeout=10)
    assert result.returncode != 0, result
    assert '沒有全部完成' in result.stdout


def test_filter_preserves_order_and_separates_shared_prefixes():
    areas = ['launch', 'launch2', 'download', 'mine', 'mine2']
    assert collect.selected_areas(areas, 'minez01, launch02,download07b') == [
        'launch2', 'download', 'mine2']
    assert collect.selected_areas(areas, 'mine07,mine08,launch01') == ['launch', 'mine']
    for invalid in ['minez01', ', ', 'x01']:
        with pytest.raises(ValueError):
            collect.selected_areas(['mine'], invalid)


def test_coverage_rejects_duplicate_steps(tmp_path):
    for mode in ('light', 'dark'):
        (tmp_path / f'tabs-{mode}.log').write_text(
            f'SURVEY tabs/tabs01 「切換」 {mode} 格數=30\nSURVEY_DONE tabs/tabs01\n' * 2, encoding='utf-8')
    with pytest.raises(ValueError, match='重複'):
        collect.check_coverage(tmp_path, ['tabs'], '')


def test_manifest_keeps_distinct_style_names(tmp_path, monkeypatch):
    monkeypatch.setattr(collect, 'SAMPLES', str(tmp_path))
    rows = [dict(key='mine07', mode='light', label='淺色風格：選素色'),
            dict(key='mine07', mode='dark', label='深色風格：選紙墨')]
    (tmp_path / 'survey-manifest.jsonl').write_text(
        ''.join(json.dumps(row) + '\n' for row in rows))
    assert collect.manifest()[0]['label'] == '淺色風格：選素色／深色風格：選紙墨'


@pytest.mark.parametrize('invalid', ['timeout', 'mode', 'empty', 'cut', 'missing', 'order', 'area'])
def test_bad_metrics_even_with_matching_keys(tmp_path, invalid):
    for mode in ('light', 'dark'):
        steps = ['tabs/tabs01', 'tabs/tabs02']
        rows = [f'SURVEY {key} 「切換」 {mode} 格數=30' for key in steps]
        if invalid == 'area':
            rows.append(f'SURVEY shelf/shelf99 「切換」 {mode} 格數=30')
        if invalid == 'timeout':
            rows[0] += ' 停不下來'
        if invalid == 'mode' and mode == 'dark':
            rows[0] = rows[0].replace('dark', 'light')
        if invalid == 'empty':
            rows[0] = rows[0].replace('30', '0')
        if invalid == 'missing':
            rows.pop()
        if invalid == 'order' and mode == 'dark':
            rows.reverse()
            steps.reverse()
        if invalid != 'cut':
            rows.append('SURVEY_DONE ' + ' '.join(steps))
        (tmp_path / f'tabs-{mode}.log').write_bytes('\r\n'.join(rows).encode())
    with pytest.raises(ValueError):
        collect.check_coverage(tmp_path, ['tabs'], '')


def test_overview_matches_recorded_steps_and_lengths(tmp_path):
    for mode in ('light', 'dark'):
        (tmp_path / f'tabs-{mode}.log').write_text(
            f'SURVEY tabs/tabs01 「切換」 {mode} 格數=2\nSURVEY_DONE tabs/tabs01\n', encoding='utf-8')
    row = dict(area='tabs', key='tabs01', light=dict(costs=[1, 2]), dark=dict(costs=[2, 3]))
    collect.check_coverage(tmp_path, ['tabs'], '', [row])
    for rows in [[], [row, row], [dict(row, dark=dict(costs=[2]))]]:
        with pytest.raises(ValueError, match='總覽'):
            collect.check_coverage(tmp_path, ['tabs'], '', rows)
