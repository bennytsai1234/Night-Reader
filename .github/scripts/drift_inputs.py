"""印出 Drift 產生檔檢查用到的全部輸入的雜湊；內容完全相同時，檢查結果也相同。

    python3 .github/scripts/drift_inputs.py           印雜湊
    python3 .github/scripts/drift_inputs.py --list    列出算進去的檔

從掛著 *.g.dart 的檔開始，沿匯入關係找到底：Drift 讀欄位型別時會跟著解析到這些檔。
檔裡每個引號括住的 .dart 路徑都當成匯入（條件匯入、part 都在內），寧可多算。
專案檔以外的輸入只有套件（pubspec 與 third_party/）和 Flutter 版本（寫在 ci.yml）。
"""

import hashlib
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath
from posixpath import normpath

QUOTED_DART = re.compile(r"""['"]([^'"\n]+\.dart)['"]""")
# 不看匯入關係、改了就要重新產生的檔。build.yaml 目前沒有，加了就要算。
ALWAYS = re.compile(
    r"""^(pubspec\.(yaml|lock)|(.*/)?build(\..+)?\.yaml|.*\.(drift|moor)"""
    r"""|third_party/.*|\.github/workflows/ci\.yml|\.github/scripts/drift_inputs\.py)$"""
)


def main() -> None:
    listed = subprocess.run(
        ["git", "ls-files", "-z"], check=True, capture_output=True
    ).stdout.decode()
    files = {name for name in listed.split("\0") if name}
    package = re.search(
        r"^name:\s*(\S+)", Path("pubspec.yaml").read_text(encoding="utf-8"), re.M
    )[1]

    imports: dict[str, set[str]] = {}
    for name in files:
        if not name.endswith(".dart") or name.startswith("third_party/"):
            continue
        targets = set()
        for uri in QUOTED_DART.findall(Path(name).read_text(encoding="utf-8")):
            if uri.startswith(f"package:{package}/"):
                targets.add("lib/" + uri.split("/", 1)[1])
            elif ":" not in uri:
                targets.add(normpath(str(PurePosixPath(name).parent / uri)))
        imports[name] = targets

    generated = {name for name in imports if name.endswith(".g.dart")}
    pending = [
        name
        for name, targets in imports.items()
        if name in generated or targets & generated
    ]
    if not pending:
        sys.exit("找不到任何 Drift 產生檔")
    inputs = {name for name in files if ALWAYS.match(name)}
    while pending:
        name = pending.pop()
        if name in inputs:
            continue
        inputs.add(name)
        pending.extend(imports.get(name, set()) & files)

    if "--list" in sys.argv[1:]:
        print("\n".join(sorted(inputs)))
        return
    digest = hashlib.sha256()
    for name in sorted(inputs):
        content = hashlib.sha256(Path(name).read_bytes()).hexdigest()
        digest.update(f"{name}\0{content}\n".encode())
    print(digest.hexdigest())


if __name__ == "__main__":
    main()
