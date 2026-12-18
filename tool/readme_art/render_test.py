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


def test_pixel_stream_handles_binary_newlines_and_different_sizes():
    from io import BytesIO
    pixels = b'P6\n1 1\n255\n\x0a\x00\xffP6\n2 1\n255\n' + b'\x01\x02\x03' * 2
    frames = render.read_clip(BytesIO(pixels), (1, 1))
    assert [f.getpixel((0, 0)) for f in frames] == [(10, 0, 255), (1, 2, 3)]


def test_reject_truncated_pixels():
    from io import BytesIO
    import pytest
    with pytest.raises(ValueError, match='不完整'):
        render.read_clip(BytesIO(b'P6\n1 1\n255\nxx'), (1, 1))
