import sys, glob, os
from PIL import Image, ImageDraw
src, pattern, out, cols = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
files = sorted(glob.glob(os.path.join(src, pattern)))
W = 260
ims = []
for f in files:
    im = Image.open(f).convert('RGB'); h = int(im.height * W / im.width)
    ims.append((os.path.basename(f), im.resize((W, h))))
H = max(i.height for _, i in ims) + 18
rows = (len(ims) + cols - 1) // cols
sheet = Image.new('RGB', (cols * (W + 6), rows * H), (128, 128, 128))
d = ImageDraw.Draw(sheet)
for k, (n, im) in enumerate(ims):
    x, y = (k % cols) * (W + 6), (k // cols) * H
    sheet.paste(im, (x, y + 18)); d.text((x + 2, y + 2), n[:40], fill=(255, 255, 0))
sheet.save(out); print(out, len(ims))
