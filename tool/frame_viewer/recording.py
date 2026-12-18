"""錄影頁與並排頁共用的原始畫面檢查。"""
import os


def checked_rgba(folder, meta):
    """每格有一筆主執行緒時間，少掉或多出整格也要攔下。"""
    path = os.path.join(folder, 'frames.rgba')
    width, height = meta['width'], meta['height']
    count = len(meta['costs'])
    expected = width * height * 4 * count
    actual = os.path.getsize(path)
    if min(width, height, count) <= 0 or actual != expected:
        raise ValueError(f'{path} 與量測不符，{width}×{height} 共 {count} 格應有 {expected} 位元組，實際 {actual}')
    return path
