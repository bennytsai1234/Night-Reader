"""用替身驗證場景和整輪都會傳回判讀失敗，無需裝置。"""
import os
from pathlib import Path
import shutil
import subprocess

import pytest


@pytest.mark.parametrize('batch', [False, True])
@pytest.mark.parametrize('status', [0, 17])
def test_scene_status(tmp_path, batch, status):
    for name in ('scene.sh', 'emulator_round.sh', 'trace.cfg'):
        shutil.copy(Path(__file__).with_name(name), tmp_path)
    for name, body in {
        'adb': 'case "$*" in *pidof*) exit 1;; *perfetto*--background*) cat >/dev/null;; esac',
        'sleep': ':',
        'emulator_throttle.sh': ':',
        'analyze': 'echo Downloading; echo 明顯; echo 輕微; '
                   'if [ "$RESULT" != 0 ]; then echo 判讀失敗 >&2; fi; exit "$RESULT"',
    }.items():
        script = tmp_path / name
        script.write_text('#!/usr/bin/env bash\n' + body + '\n')
        script.chmod(0o755)
    (tmp_path / 'r-menu.txt').touch()
    env = dict(PATH=f"{tmp_path}:{os.environ['PATH']}", PY='analyze',
               NR_CPU='', OUT=str(tmp_path), NR_STEPS=str(tmp_path), RESULT=str(status))
    resolved = subprocess.check_output(['bash', '-c', 'command -v adb'], env=env, text=True)
    assert Path(resolved.strip()) == tmp_path / 'adb'
    args = ['emulator_round.sh', '1', 'r-menu'] if batch else ['scene.sh', 'r-menu', 'r-menu.txt']
    result = subprocess.run(['bash', *args], cwd=tmp_path, env=env,
                            text=True, capture_output=True, timeout=10)
    assert result.returncode == status, result
    if status:
        assert '判讀失敗' in result.stderr
    else:
        assert '明顯' in result.stdout and 'Downloading' not in result.stdout
