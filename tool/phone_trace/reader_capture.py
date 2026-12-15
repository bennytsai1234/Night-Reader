"""emulator_round.sh 的正文快滑流程。由書架冷啟動，第一本須停在參考圖的書首。

沿用 scene.sh 的 ANDROID_SERIAL、NR_PACKAGE、OUT、PY 和 NR_STEPS。
python3 需 Pillow，PY 需 perfetto。NR_CPU=1 只做函式取樣，不能混入驗收。
"""
import argparse
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from reader_memory import adb, shell

HERE = Path(__file__).resolve().parent


def body(png):
    from PIL import Image
    with Image.open(BytesIO(png)) as image:
        if image.size != (1080, 2424):
            raise ValueError('步驟只適用 1080×2424 模擬器')
        # 狀態列和頁尾會顯示時間或電量，只比正文。
        pixels = image.crop((0, 132, 1080, 2334)).convert('RGB')
        if all(lo == hi for lo, hi in pixels.getextrema()):
            raise ValueError('參考圖或實際正文是空白')
        return hashlib.sha256(pixels.tobytes()).hexdigest()


def capture_plan(cpu):
    if cpu:
        yield 'r-forward', 'r-forward', 10000
        return
    for i in range(1, 4):
        for name in ('r-forward', 'r-scroll'):
            yield name, f'{name}-{i}', 8500


def check_process(package, pid):
    if shell(f'pidof {package}') != pid:
        raise RuntimeError('錄製時夜讀程序已更換')
    if package + '/' not in shell('dumpsys window | grep mCurrentFocus'):
        raise RuntimeError('前景不是夜讀')


def return_to_start(package, pid, reference, image):
    for _ in range(15):
        check_process(package, pid)
        shell('for i in 1 2 3 4 5 6 7; do input swipe 540 600 540 1900 90; sleep 0.58; done')
        time.sleep(2.8)
        png = adb('exec-out', 'screencap', '-p')
        image.write_bytes(png)
        if body(png) == reference:
            return
    raise RuntimeError(f'正文無法對齊書首，最後畫面存於 {image}')


def version(package):
    apk = shell(f'pm path {package}').partition('\n')[0].removeprefix('package:')
    if not re.fullmatch(r'/[A-Za-z0-9_./~+=-]+\.apk', apk):
        raise RuntimeError('缺少已安裝的 APK')
    digest = shell(f'sha256sum {apk}').partition(' ')[0]
    if not re.fullmatch('[0-9a-f]{64}', digest):
        raise RuntimeError('無法核對 APK 指紋')
    return digest


def record(reference, out, package, python, cpu):
    steps = Path(os.environ.get('NR_STEPS', HERE / 'steps-emulator'))

    def check():
        subprocess.run([HERE / 'emulator_throttle.sh', 'check'], check=True)

    def scene(kind, name, duration, sample=False):
        print(f'錄製 {name}', flush=True)
        env = dict(os.environ, OUT=str(out), NR_PACKAGE=package, PY=python,
                   NR_CPU='1' if sample else '')
        with (out / f'{name}.log').open('x') as log:
            subprocess.run([HERE / 'scene.sh', name, steps / f'{kind}.txt', str(duration)],
                           env=env, stdout=log, stderr=subprocess.STDOUT, check=True)

    check()
    apk = version(package)
    out.mkdir(parents=True, exist_ok=False)
    scene('v-cold8', 'cold', 18000)
    if body((out / 'scene-cold.png').read_bytes()) != reference:
        raise RuntimeError('第一本書沒有停在參考圖的書首')
    pid = shell(f'pidof {package}')
    if not pid.isdigit():
        raise RuntimeError('找不到唯一的夜讀程序')
    boot = shell('cat /proc/sys/kernel/random/boot_id')
    conditions = dict(apk_sha256=apk, body_sha256=reference, pid=pid,
                      boot_sha256=hashlib.sha256(boot.encode()).hexdigest(),
                      sdk=shell('getprop ro.build.version.sdk'),
                      display=shell('dumpsys display | grep mActiveSfDisplayMode'),
                      gpu=shell('dumpsys SurfaceFlinger | grep "^GLES"'),
                      density=shell('wm density'), cpu_sampling=cpu)
    (out / 'conditions.json').write_text(json.dumps(conditions, indent=2), encoding='utf-8')
    for kind, name, duration in capture_plan(cpu):
        check()
        return_to_start(package, pid, reference, out / f'before-{name}.png')
        check_process(package, pid)
        scene(kind, name, duration, sample=cpu)
        check_process(package, pid)
    check()
    if version(package) != apk or shell('cat /proc/sys/kernel/random/boot_id') != boot:
        raise RuntimeError('錄製期間 APK 已變更或裝置已重新啟動')
    if cpu:
        with (out / 'slow-steps.tsv').open('x') as output:
            subprocess.run([python, HERE / 'cpu_frames.py', out / 'scene-r-forward.pftrace',
                            out / 'scene-r-forward.cpu.json', '--phases'], check=True, stdout=output)
        return 0
    return subprocess.run([python, HERE / 'reader_raster_report.py', out, out / 'report']).returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('reference', type=Path)
    args = parser.parse_args()
    if not re.fullmatch('emulator-[0-9]+', os.environ.get('ANDROID_SERIAL', '')):
        parser.error('ANDROID_SERIAL 必須指定模擬器')
    package = os.environ.get('NR_PACKAGE', '')
    if not re.fullmatch(r'[A-Za-z0-9_.]+', package) or not os.environ.get('OUT'):
        parser.error('需指定 NR_PACKAGE 和全新目錄 OUT')
    try:
        return record(body(args.reference.read_bytes()), Path(os.environ['OUT']).resolve(),
                      package, os.environ.get('PY', 'python3'), os.environ.get('NR_CPU') == '1')
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f'無法驗收：{error}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
