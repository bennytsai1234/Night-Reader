"""量 1080×2424 Android 模擬器連捲時與停穩後，夜讀和 Dart 的記憶體用量。

開啟本地文字書正文，指定 ANDROID_SERIAL。預設往返快滑 180 秒，停下後再量 30 秒。
"""
import argparse
import csv
import json
import os
from pathlib import Path
import re
import subprocess
import time
from urllib.request import build_opener, ProxyHandler

PACKAGE = 'com.inkpage.reader.debug'


def adb(*args):
    return subprocess.check_output(
        ['adb', '-s', os.environ['ANDROID_SERIAL'], *args], timeout=15,
    )


def shell(cmd):
    return adb('shell', cmd).decode().strip()


def record(folder, seconds, pid, call):
    isolate = next(i['id'] for i in call('getVM')['isolates'] if i['name'] == 'main')

    def screenshot(name):
        (folder / f'{name}.png').write_bytes(adb('exec-out', 'screencap', '-p'))

    def sample(phase):
        raw = shell(f'pidof {PACKAGE}; dumpsys meminfo {pid} | grep "TOTAL PSS:"')
        if raw.splitlines()[:1] != [pid]:
            raise RuntimeError('測試期間夜讀已結束或重新啟動')
        pss, rss, swap = [int(v) for v in re.findall(r':\s+(\d+)', raw)]
        heap = call('getMemoryUsage?isolateId=' + isolate)
        elapsed = round(time.monotonic() - start, 2)
        row = [elapsed, phase, gestures, pss, rss, swap, heap['heapUsage'] / 1024,
               heap['externalUsage'] / 1024, heap['heapCapacity'] / 1024]
        writer.writerow(row)
        log.flush()
        print(f'{elapsed:6.1f} 秒 {phase} {gestures} 次，App 按比例分攤 {pss/1024:.1f} MiB，'
              f'Dart 已用 {heap["heapUsage"]/1048576:.1f} MiB', flush=True)

    with (folder / 'memory.tsv').open('x', newline='', encoding='utf-8') as log:
        writer = csv.writer(log, delimiter='\t')
        writer.writerow(['seconds', 'phase', 'swipes', 'pss_KiB', 'rss_KiB', 'swapPss_KiB',
                         'dartUsed_KiB', 'dartExternal_KiB', 'dartCapacity_KiB'])
        start = time.monotonic()
        gestures = 0
        screenshot('start')
        sample('起點')
        next_at = 10
        while time.monotonic() - start < seconds:
            y1, y2 = (1830, 600) if (gestures // 10) % 2 == 0 else (600, 1830)
            shell(f'input swipe 540 {y1} 540 {y2} 132')
            time.sleep(.36)
            gestures += 1
            if time.monotonic() - start >= next_at:
                sample('捲動')
                if next_at % 60 == 0:
                    screenshot(f'minute{next_at // 60}')
                next_at += 10
        stop = time.monotonic()
        for sec in [2, 10, 30]:
            time.sleep(max(0, stop + sec - time.monotonic()))
            sample('停穩')
        screenshot('end')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--seconds', type=int, default=180)
    args = parser.parse_args()
    if args.seconds < 10:
        parser.error('至少量 10 秒')
    if not re.fullmatch(r'emulator-\d+', os.getenv('ANDROID_SERIAL', '')):
        parser.error('請指定 Android 模擬器序號 ANDROID_SERIAL')
    if shell('getprop ro.kernel.qemu') != '1' or not shell('wm size').endswith('1080x2424'):
        parser.error('需要 1080×2424 的 Android 模擬器')
    if PACKAGE not in shell('dumpsys window | grep mCurrentFocus'):
        parser.error('請先在夜讀 profile 版開啟文字書')
    pid = shell(f'pidof {PACKAGE}')
    if not pid.isdigit():
        parser.error('找不到夜讀程序')
    log = shell(f'logcat --pid={pid} -d -s flutter')
    matches = re.findall(r'Dart VM service is listening on http://127\.0\.0\.1:(\d+)/(\S+)', log)
    if not matches:
        parser.error('請重啟夜讀 profile 版再回到正文')
    remote, path = matches[-1]
    args.folder.mkdir(parents=True, exist_ok=False)
    local = int(adb('forward', 'tcp:0', 'tcp:' + remote))
    try:
        opener = build_opener(ProxyHandler({}))

        def call(method):
            url = f'http://127.0.0.1:{local}/{path}{method}'
            with opener.open(url, timeout=5) as result:
                return json.load(result)['result']

        record(args.folder, args.seconds, pid, call)
    finally:
        adb('forward', '--remove', f'tcp:{local}')


if __name__ == '__main__':
    main()
