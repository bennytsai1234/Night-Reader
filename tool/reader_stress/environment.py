"""每輪共用的環境記錄。比較跨版本結果時只核對排版環境，不含提交號。"""
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import sys


def fingerprint():
    sdk = json.loads(subprocess.check_output(['flutter', '--version', '--machine']))
    fonts = [Path('C:/Windows/Fonts/msjh.ttc'), Path('C:/Windows/Fonts/msjhbd.ttc')]
    if not fonts[0].is_file():
        fonts = [Path('/usr/share/fonts/opentype/noto') / f'NotoSansCJK-{weight}.ttc'
                 for weight in ('Regular', 'Bold')]
    fonts.extend(sorted(Path('assets/fonts').glob('NightReaderPunct-*.ttf')))
    info = dict(system=platform.system(), machine=platform.machine(),
                flutter=sdk['frameworkRevision'], engine=sdk['engineRevision'],
                dart=sdk['dartSdkVersion'], python=platform.python_version(),
                fonts={p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in fonts if p.is_file()})
    info['fingerprint'] = hashlib.sha256(json.dumps(info, sort_keys=True).encode()).hexdigest()
    info['revision'] = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    return info


if __name__ == '__main__':
    info = fingerprint()
    Path(sys.argv[1]).write_text(json.dumps(info, indent=2), encoding='utf-8')
    print(info['fingerprint'])
