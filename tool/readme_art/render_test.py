from PIL import Image

import render


def test_six_seconds_with_repeated_frames(tmp_path, monkeypatch):
    monkeypatch.setattr(render, 'OUT', tmp_path)
    red = Image.new('RGB', (4, 4), 'red')
    blue = Image.new('RGB', (4, 4), 'blue')
    render.save(red, [red] * 77 + [blue] * 103, 'loop')
    with Image.open(tmp_path / 'loop.webp') as image:
        elapsed = 0
        first_blue = None
        for index in range(image.n_frames):
            image.seek(index)
            image.load()
            if first_blue is None and image.getpixel((0, 0))[:3] == (0, 0, 255):
                first_blue = elapsed
            elapsed += image.info['duration']
        assert first_blue == round(77000 / 30)
        assert elapsed == 6000
