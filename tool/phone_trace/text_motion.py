"""在 1080×2424 模擬器的純色正文頁比較小數、整數位移。需 numpy、Pillow。

ANDROID_SERIAL 指定模擬器，NR_PACKAGE 指定夜讀套件。在長章中段停妥後執行。
每次移動後等畫面靜止再取樣，只量字行相對位置和灰階，幀間隔另用 scene.sh。
"""
import math
import os
import subprocess
import time
from io import BytesIO

import numpy as np
from PIL import Image


def device(*args):
    serial = os.environ['ANDROID_SERIAL']
    if not serial.startswith('emulator-'):
        raise SystemExit('請指定 Android 模擬器')
    return subprocess.check_output(['adb', '-s', serial, *args], timeout=15)


def move(action, y):
    device('shell', 'input', 'touchscreen', 'motionevent', action, '550', str(y))


def capture():
    time.sleep(0.1)
    with Image.open(BytesIO(device('exec-out', 'screencap', '-p'))) as image:
        if image.size != (1080, 2424):
            raise SystemExit('需要 1080×2424 的直向畫面')
        return np.array(image.convert('L'), dtype=np.int16)[:, 60:1000]


def text_rows(reference):
    # 只比完整的行，保留筆畫上下各兩列空白，避開頂端、底部資訊和裁切邊界。
    background = np.median(reference[290:1940])
    ink = np.any(np.abs(reference - background) > 12, axis=1)
    borders = np.flatnonzero(np.diff(ink.astype(int))) + 1
    if ink[0]:
        borders = borders[1:]
    rows = [(a - 2, b + 2) for a, b in zip(borders[::2], borders[1::2])
            if 292 <= a and b <= 1938 and b - a >= 20]
    if len(rows) < 8:
        raise SystemExit('可比對的正文太少，請在純色長章中段重測')
    return rows


def compare(reference, current, rows, distance):
    # 同一行對照原圖，找誤差最小的整數位移。逐行對準後仍有差異才算字形變動。
    shifts = range(round(distance) - 2, round(distance) + 3)
    errors = np.array([
        [np.abs(reference[a:b] - current[a - s:b - s]).sum() for a, b in rows]
        for s in shifts
    ])
    total = errors.sum(axis=1)
    best = int(total.argmin())
    offsets = errors.argmin(axis=0) + shifts.start
    return (shifts[best], total[best], offsets.min(), offsets.max(),
            np.count_nonzero(errors.min(axis=0)))


def main():
    package = os.environ.get('NR_PACKAGE', 'com.inkpage.reader.debug')
    windows = device('shell', 'dumpsys', 'window').decode(errors='replace')
    if not any('mCurrentFocus=' in line and package + '/' in line for line in windows.splitlines()):
        raise SystemExit('請先開啟指定的夜讀正文頁')
    start = 1440
    move('DOWN', 1700)
    try:
        move('MOVE', 1510)
        move('MOVE', start)
        reference = capture()
        rows = text_rows(reference)
        print('mode step requested observed absDiff minShift maxShift changedRows totalRows')
        for mode in ('fraction', 'round'):
            for k in range(33):
                ideal = k * 1.3125
                distance = ideal if mode == 'fraction' else math.floor(ideal + 0.5)
                move('MOVE', start - distance)
                data = compare(reference, capture(), rows, distance)
                print(mode, k, distance, *data, len(rows), flush=True)
                if abs(data[0] - distance) > 1 or (k == 0 and data[1] != 0):
                    raise SystemExit('手勢未跟上或基準已變，本輪無效')
        move('MOVE', start)
        if compare(reference, capture(), rows, 0)[:2] != (0, 0):
            raise SystemExit('未回到相同文字，本輪無效')
    finally:
        move('UP', start)


if __name__ == '__main__':
    main()
