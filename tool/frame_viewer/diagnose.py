"""一段錄影的診斷：哪幾格卡、為什麼、該用哪一招（ADR 0036、0037 的流暢策略）。

    from diagnose import diagnose
    diagnose(meta)  # meta 是 FRAME_RECORD 的 meta.json（test/support/frame_budget.dart）

每一格先分三類：點下去（點下去那一下與之後畫出的第一格）、靜止中（畫面沒在變，再重也
看不出來）、動畫中（畫面在變）。點下去那一下與動畫中都要在上限內；動畫中超過的格子照
量到的工作歸成一種原因，相鄰、原因相同的接成一段。判斷照下面的順序，先對上的算：

1. 動畫中同步讀寫檔（`syncIo`）。
2. 回收記憶體撐破一格：有舊生區回收（`gcOld`，錄影開 FRAME_GC 才有），扣掉就在上限內。
3. 資料在動畫中途回來：幀前的工作（計時器、資料回來後的處理，`before`）本身就超過上限；
   同一格接著的重建通常就是資料放進畫面引起的，一起算這個原因。
4. 動畫中重建整組內容：重建 100 個以上（動畫自己的元件每格一～十幾個）。
5. 動畫中每格重新排版：排版 50 個以上。
6. 動畫中每格重畫很多：重畫 100 個以上。
7. 其他：每格的固定工作偏重，數字看不出是誰。

門檻照書源管理的實際錄影定的（2026-12-08）：重建、排版、重畫各自超過門檻的格子都是
那一格最主要的工作。只用標準函式庫。
"""

TAP = 'tap'

CAUSES = {
    TAP: ('點下去那一下太重',
          '點下去要輕：先畫出有反應的第一格，重的工作挪到之後畫面靜止的時候做（策略一）'),
    'io': ('動畫中同步讀寫檔', '改成非同步，或挪到畫面靜止的時候'),
    'gc': ('回收記憶體撐破一格', '確認這段動畫有開「動畫中暫停記憶體回收」（低延遲模式，ADR 0036）'),
    'data': ('資料在動畫中途回來',
             '資料先排隊，等動畫播完、畫面靜止再放進去（策略三：等靜止再放）'),
    'rebuild': ('動畫中重建整組內容',
                '在動畫開始前的靜止時間建好，動畫中只播不建（策略一＋二）'),
    'layout': ('動畫中每格重新排版',
               '改成只平移、裁切或改透明度，不改尺寸（策略五：只平移裁切）'),
    'paint': ('動畫中每格重畫很多',
              '動的部分只改位置、透明度，或隔成獨立圖層，不重畫底下的內容'),
    'other': ('每格的固定工作偏重', '數字看不出是誰：用 FRAME_ATTRIBUTE=2 量這一段，看哪個元件最花時間'),
}

REBUILD_MANY = 100
LAYOUT_MANY = 50
PAINT_MANY = 100


def _at(meta, key, i, default=0):
    values = meta.get(key)
    return values[i] if values and i < len(values) else default


def cause_of(meta, i):
    """動畫中超過上限的第 i 格的原因（[CAUSES] 的鍵）。"""
    limit = meta['limitMs']
    total = meta['costs'][i]
    if _at(meta, 'syncIo', i):
        return 'io'
    gc = _at(meta, 'gcOld', i)
    if gc and total - gc <= limit:
        return 'gc'
    before = _at(meta, 'before', i)
    if before > limit:
        return 'data'
    if _at(meta, 'rebuilt', i) >= REBUILD_MANY:
        return 'rebuild'
    if _at(meta, 'laidOut', i) >= LAYOUT_MANY:
        return 'layout'
    if _at(meta, 'painted', i) >= PAINT_MANY:
        return 'paint'
    return 'other'


def response_ms(meta):
    """操作與第一格合計，缺任一項就無法判定。先還原微秒再相加。"""
    tap = meta.get('tapMs')
    if tap is None or not meta['costs']:
        return None
    return (round(tap * 1000) + round(meta['costs'][0] * 1000)) / 1000


def diagnose(meta):
    """回傳 {'tap': …或 None, 'runs': [...], 'over': 動畫中超過上限的格數}。

    tap：點下去那一下（`tapMs`）加上之後的第一格；兩者合起來超過上限才列。
    runs：動畫中超過上限、原因相同的相鄰格子，每段 {start, end, count, minMs, maxMs,
    cause, title, fix, rebuilt, laidOut, painted, before, phase}（數字取這段的最大值）。
    """
    limit = meta['limitMs']
    costs = meta['costs']
    tap = None
    total = response_ms(meta)
    tap_ms = meta.get('tapMs')
    if total is not None and total > limit:
        title, fix = CAUSES[TAP]
        tap = {'tapMs': tap_ms, 'firstMs': costs[0], 'rebuilt': _at(meta, 'rebuilt', 0),
               'title': title, 'fix': fix}
    runs = []
    over = 0
    for i in range(1, len(costs)):
        if not meta['moving'][i] or costs[i] <= limit:
            continue
        over += 1
        cause = cause_of(meta, i)
        last = runs[-1] if runs else None
        if last and last['cause'] == cause and last['end'] == i - 1:
            run = last
        else:
            title, fix = CAUSES[cause]
            run = {'start': i, 'end': i, 'count': 0, 'minMs': costs[i], 'maxMs': costs[i],
                   'cause': cause, 'title': title, 'fix': fix,
                   'rebuilt': 0, 'laidOut': 0, 'painted': 0, 'before': 0,
                   'phase': _at(meta, 'phases', i, '')}
            runs.append(run)
        run['end'] = i
        run['count'] += 1
        run['minMs'] = min(run['minMs'], costs[i])
        run['maxMs'] = max(run['maxMs'], costs[i])
        for key in ('rebuilt', 'laidOut', 'painted', 'before'):
            run[key] = max(run[key], _at(meta, key, i))
    return {'tap': tap, 'runs': runs, 'over': over}
