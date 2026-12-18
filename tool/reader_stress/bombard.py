"""固定成本閱讀調查。結束碼只表示證據是否完整，發現留在 JSON。"""
import json
from pathlib import Path
import sys

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
from quality import checked, frame_image, movement


def common_shift(before, after):
    """文件原點會重設，改用同章同段的上緣。保留段落間相對位移。"""
    tops = {(c, b): y for c, b, y, _ in before}
    shifts = [y - tops[c, b] for c, b, y, _ in after if (c, b) in tops]
    checked(shifts, '兩次畫面沒有共同段落')
    return min(shifts), max(shifts)


def reopen(folder):
    data = json.loads((folder / 'reopen.json').read_text(encoding='utf-8'))
    scale, records = data['scale'], data['samples']
    checked(data['cost'] in (2, 20) and scale == 2.625, '重開條件錯誤')
    background = Image.new('RGB', (1050, 1575), 'white')
    result = {}
    for case in ['indent', 'body']:
        before = records[f'{case}-before']
        expected = frame_image(folder, f'{case}-before', background)
        items = {}
        for action in ['exit', 'scalar', 'full', 'again']:
            name = f'{case}-{action}'
            current = records[name]
            low, high = common_shift(before['blocks'], current['blocks'])
            defect = movement(expected, frame_image(folder, name, background), 0)
            # 繪製對齊已在段落座標裡。扣掉前後對齊量才是位置換算本身的差。
            delta = current['alignment'] - before['alignment']
            items[action] = dict(physical=[low, high],
                                 logical=[low/scale-delta, high/scale-delta],
                                 ink=defect and defect['observed'],
                                 location=current['location'])
        result[case] = dict(anchor=records[f'{case}-saved'], tops=before['tops'],
                            baseline=before['location'], samples=items)
    return result


def inspect(folder):
    return dict(reopen=reopen(folder))


if __name__ == '__main__':
    print(json.dumps(inspect(Path(sys.argv[1])), ensure_ascii=False, indent=2))
