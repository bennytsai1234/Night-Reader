"""各風格的頁面、卡片、玻璃鈕實際底色與 CIELAB 明度差（從截圖取像素）。

    python -I layers.py <shots 根目錄> <輸出 .json>

取樣點：我的頁（s07）頁面底色取左上 (4, 140)；卡片取第一張分組卡內 (30, 100)
（JSON 找最大的卡片底色）；頁首圓鈕取右上鈕中心。數字是邏輯像素，乘 3 取像素。
"""
import json
import os
import sys

from PIL import Image


def lab_l(rgb):
    def lin(c):
        c /= 255
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    r, g, b = (lin(v) for v in rgb)
    y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    f = y ** (1 / 3) if y > 216 / 24389 else (24389 / 27 * y + 16) / 116
    return 116 * f - 16


def main(root, out):
    rows = []
    for folder in sorted(os.listdir(root)):
        if not (folder.startswith('style-') or folder.startswith('default-')):
            continue
        p = os.path.join(root, folder)
        if not os.path.isdir(p):
            continue
        png = [f for f in os.listdir(p) if f.startswith('s07_mine') and f.endswith('.png')]
        js = [f for f in os.listdir(p) if f.startswith('s07_mine') and f.endswith('.json')]
        if not png or not js:
            continue
        im = Image.open(os.path.join(p, png[0])).convert('RGB')
        d = json.load(open(os.path.join(p, js[0]), encoding='utf-8'))
        width = d['meta']['size'][0]
        cards = [n for n in d['nodes'] if n['kind'] in ('box', 'material') and n.get('color')
                 and 300 < n['rect'][2] < width and n['rect'][3] > 80]
        card = cards[0]['rect'] if cards else [16, 93, 361, 100]
        buttons = [n for n in d['nodes'] if n['kind'] == 'tappable' and abs(n['rect'][2] - 44) < 1 and n['rect'][1] < 100]
        btn = buttons[-1]['rect'] if buttons else [333, 35, 44, 44]

        def px(x, y):
            return im.getpixel((int(x * 3), int(y * 3)))
        page = px(4, card[1] + 20)
        cardc = px(card[0] + 6, card[1] + 6)
        shelf = [f for f in os.listdir(p) if f.startswith('s01_shelf') and f.endswith('.png')]
        # 書架頁首左鈕（16,35,44,44）圓心往右 13，避開圖示
        glass = Image.open(os.path.join(p, shelf[0])).convert('RGB').getpixel((int(25 * 3), int(57 * 3))) if shelf else page
        lp, lc, lg = lab_l(page), lab_l(cardc), lab_l(glass)
        rows.append({'set': folder, 'page': '#%02X%02X%02X' % page, 'card': '#%02X%02X%02X' % cardc,
                     'glass': '#%02X%02X%02X' % glass, 'L_page': round(lp, 1), 'L_card': round(lc, 1),
                     'L_glass': round(lg, 1), 'dL_card': round(lc - lp, 1), 'dL_glass': round(lg - lp, 1)})
        print(rows[-1])
    json.dump(rows, open(out, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2])
