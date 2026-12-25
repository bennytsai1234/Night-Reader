"""照上次量到的時間把測試檔分成幾份，讓每份花的時間差不多。

    ... | python3 .github/scripts/test_shards.py <第幾份> <共幾份>
        標準輸入是這次要跑的測試檔，輸出是分給這一份的，都以 NUL 分隔；久的排前面，
        免得最後剩一個久的檔獨自跑。
    python3 .github/scripts/test_shards.py --update <test-times 產物的資料夾>
        用幾次 CI 的 test-times-* 重寫 test_seconds.json。

每一台各自算，算出來的分法必須一樣才不會漏檔，所以只看要跑的檔和提交的紀錄，不看會變的
快取。紀錄過時只影響平均：沒記到的檔（新檔，或執行不到 KEEP 秒的）都當成 DEFAULT 秒，
記了但已經刪掉的檔不影響。
"""

import json
import math
import re
import statistics
import sys
from pathlib import Path

SECONDS = Path(__file__).with_name("test_seconds.json")
DEFAULT = 0.5  # 沒記到的檔平均執行幾秒
KEEP = 2.0  # 執行超過幾秒才記
LOAD = 1.9  # 每個檔固定要的編譯與載入，換算成執行秒數
# 檔少時每份湊到這麼多再開下一份，其餘的份沒有檔、立刻讓出機器。這個量比 Analyze
# 早跑完，不會拖慢整次。
AT_LEAST = 20


def split(files: list[str], total: int, seconds: dict[str, float]) -> list[list[str]]:
    """每次把剩下最久的檔放進目前最輕的一份。"""
    shards: list[list[str]] = [[] for _ in range(total)]
    loads = [0.0] * min(total, math.ceil(len(files) / AT_LEAST))
    cost = {name: LOAD + seconds.get(name, DEFAULT) for name in files}
    for name in sorted(cost, key=lambda name: (-cost[name], name)):
        lightest = loads.index(min(loads))
        shards[lightest].append(name)
        loads[lightest] += cost[name]
    return shards


def measured(folder: Path) -> dict[str, float]:
    """每個測試檔執行幾秒（各次的中位數），不含編譯與載入。"""
    runs: dict[str, list[float]] = {}
    for report in folder.rglob("*.json"):
        suites, started, spent = {}, {}, {}
        for line in report.read_text(encoding="utf-8").splitlines():
            if not line.startswith("{"):
                continue
            event = json.loads(line)
            if event["type"] == "suite":
                path = event["suite"]["path"]
                suites[event["suite"]["id"]] = re.sub(r"^.*?/(?=test/)", "", path)
            elif event["type"] == "testStart":
                started[event["test"]["id"]] = event
            elif event["type"] == "testDone" and not event["hidden"]:
                start = started[event["testID"]]
                name = suites[start["test"]["suiteID"]]
                spent[name] = spent.get(name, 0) + event["time"] - start["time"]
        for name, milliseconds in spent.items():
            runs.setdefault(name, []).append(milliseconds / 1000)
    return {name: statistics.median(values) for name, values in runs.items()}


def main() -> None:
    if sys.argv[1] == "--update":
        times = measured(Path(sys.argv[2]))
        short = [value for value in times.values() if value < KEEP]
        kept = {n: round(v, 1) for n, v in sorted(times.items()) if v >= KEEP}
        SECONDS.write_text(json.dumps(kept, indent=1) + "\n", encoding="utf-8")
        average = statistics.mean(short) if short else 0
        print(f"{len(times)} 個檔，記下 {len(kept)} 個，其餘平均 {average:.1f} 秒")
        return
    shard, total = int(sys.argv[1]), int(sys.argv[2])
    files = [name for name in sys.stdin.buffer.read().decode().split("\0") if name]
    seconds = json.loads(SECONDS.read_text(encoding="utf-8"))
    mine = split(files, total, seconds)[shard - 1]
    sys.stdout.buffer.write("".join(name + "\0" for name in mine).encode())


if __name__ == "__main__":
    main()
