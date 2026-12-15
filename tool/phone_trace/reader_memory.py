"""量 1080×2424 Android 模擬器連捲時與停穩後，夜讀和 Dart 的記憶體用量。

開啟本地文字書正文，指定 ANDROID_SERIAL。每輪往返快滑 180 秒，停下後再量 30 秒。
--rounds 在同一個夜讀程序重複量測，觀察停穩後的用量是否繼續增加。
"""
import argparse
import csv
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.request import build_opener, ProxyHandler

PACKAGE = 'com.inkpage.reader.debug'


def adb(*args):
    return subprocess.check_output(
        ['adb', '-s', os.environ['ANDROID_SERIAL'], *args], timeout=15,
    )


def shell(cmd):
    return adb('shell', cmd).decode().replace('\r\n', '\n').strip()


def parse_memory(raw, pid):
    if raw.splitlines()[:1] != [pid]:
        raise RuntimeError('測試期間夜讀已結束或重新啟動')
    # 只提供交換總量時，唯有總量為零才能確定分攤量也為零。
    totals = re.search(
        r'TOTAL PSS:\s+(\d+)\s+TOTAL RSS:\s+(\d+)\s+'
        r'TOTAL SWAP (?:PSS:\s+(\d+)|\(KB\):[ \t]+0[ \t]*$)', raw, re.M,
    )
    native = re.search(r'^\s*Native Heap\s+(?:\d+\s+){6}(\d+)', raw, re.M)
    if not totals or not native:
        raise ValueError('無法讀取 Android 記憶體總量或原生配置量')
    return (*map(int, totals.groups(default='0')), int(native[1]))


def record(folder, seconds, pid, call):
    isolate = next(i['id'] for i in call('getVM')['isolates'] if i['name'] == 'main')

    def screenshot(name):
        (folder / f'{name}.png').write_bytes(adb('exec-out', 'screencap', '-p'))

    def sample(phase):
        raw = shell(f'pidof {PACKAGE}; dumpsys meminfo {pid}')
        pss, rss, swap, native = parse_memory(raw, pid)
        heap = call('getMemoryUsage?isolateId=' + isolate)
        elapsed = round(time.monotonic() - start, 2)
        row = [elapsed, phase, gestures, pss, rss, swap, heap['heapUsage'] / 1024,
               heap['externalUsage'] / 1024, heap['heapCapacity'] / 1024, native]
        writer.writerow(row)
        log.flush()
        print(f'{elapsed:6.1f} 秒 {phase} {gestures} 次，App 按比例分攤 {pss/1024:.1f} MiB，'
              f'原生配置 {native/1024:.1f} MiB，Dart 已用 {heap["heapUsage"]/1048576:.1f} MiB',
              flush=True)
        return raw

    with (folder / 'memory.tsv').open('x', newline='', encoding='utf-8') as log:
        writer = csv.writer(log, delimiter='\t')
        writer.writerow(['seconds', 'phase', 'swipes', 'pss_KiB', 'rss_KiB', 'swapPss_KiB',
                         'dartUsed_KiB', 'dartExternal_KiB', 'dartCapacity_KiB', 'nativeAlloc_KiB'])
        start = time.monotonic()
        gestures = 0
        screenshot('start')
        (folder / 'start.txt').write_text(sample('起點'), encoding='utf-8')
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
            final = sample('停穩')
        (folder / 'end.txt').write_text(final, encoding='utf-8')
        screenshot('end')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('--seconds', type=int, default=180)
    parser.add_argument('--rounds', type=int, default=1)
    args = parser.parse_args()
    if args.seconds < 10:
        parser.error('至少量 10 秒')
    if args.rounds < 1:
        parser.error('至少量一輪')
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

        for i in range(1, args.rounds + 1):
            folder = args.folder
            if args.rounds > 1:
                folder = folder / f'round-{i}'
                folder.mkdir()
            print(f'第 {i}/{args.rounds} 輪，夜讀程序 {pid}', flush=True)
            record(folder, args.seconds, pid, call)
    finally:
        failed = sys.exc_info()[0] is not None
        try:
            adb('forward', '--remove', f'tcp:{local}')
        except subprocess.SubprocessError:
            if not failed:
                raise


if __name__ == '__main__':
    main()
