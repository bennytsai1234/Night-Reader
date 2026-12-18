"""每輪共用的環境記錄。比較跨版本結果時只核對排版環境，不含提交號。"""
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import sys


def fingerprint():
    sdk = json.loads(subprocess.check_output(['flutter', '--version', '--machine']))
    info = dict(system=platform.system(), machine=platform.machine(),
                flutter=sdk['frameworkRevision'], engine=sdk['engineRevision'],
                dart=sdk['dartSdkVersion'], python=platform.python_version())
    info['base'] = hashlib.sha256(json.dumps(info, sort_keys=True).encode()).hexdigest()
    info['revision'] = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    return info


if __name__ == '__main__':
    info = fingerprint()
    Path(sys.argv[1]).write_text(json.dumps(info, indent=2), encoding='utf-8')
    print(info['base'])
