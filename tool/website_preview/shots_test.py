"""網站轉檔先驗整批，短片要和最後一格封面相符。"""
import subprocess

import pytest
from PIL import Image

import shots


@pytest.fixture
def source(tmp_path, monkeypatch):
    root = tmp_path / "網站 素材"
    monkeypatch.setattr(shots, "ROOT", root)
    monkeypatch.setattr(shots, "SRC", root / "input")
    monkeypatch.setattr(shots, "SHOTS", root / "shots")
    monkeypatch.setattr(shots, "CLIPS", root / "clips")
    still = shots.SRC / "web"
    still.mkdir(parents=True)
    Image.new("RGB", (32, 8), "green").save(still / "still.png")
    folder = shots.SRC / "web-clips" / "book open"
    folder.mkdir(parents=True)
    return folder


@pytest.mark.parametrize(("indices", "names"), [
    ((0, 2), []),
    ((1, 2), ["still", "book open"]),
    ((), ["still", "book open"]),
    ((0, 1), ["still", "book open", "typo"]),
], ids=["gap", "nonzero-start", "empty", "unknown-name"])
def test_invalid_batch_writes_nothing(source, indices, names):
    for i in indices:
        Image.new("RGB", (32, 8), "red").save(source / f"f{i:04d}.png")
    with pytest.raises(ValueError):
        shots.main(names)
    assert not list(shots.SHOTS.glob("*"))
    assert not list(shots.CLIPS.glob("*"))


def test_clip_uses_both_frames_and_last_frame_as_cover(source):
    for i, color in enumerate(["red", "blue"]):
        Image.new("RGB", (32, 8), color).save(source / f"f{i:04d}.png")
    shots.main(["book open"])
    assert not (shots.SHOTS / "still.webp").exists()
    pixels = subprocess.check_output([
        "ffmpeg", "-v", "error", "-i", str(shots.CLIPS / "book open.mp4"),
        "-vf", "scale=1:1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-",
    ])
    assert len(pixels) == 6
    assert pixels[0] > 240 and pixels[2] < 15
    assert pixels[3] < 15 and pixels[5] > 240
    with Image.open(shots.SHOTS / "book open.webp") as cover:
        assert cover.width == 786
        red, _, blue = cover.convert("RGB").getpixel((0, 0))
        assert red < 15 and blue > 240


@pytest.mark.parametrize("count", ["", "0", "3"])
def test_incomplete_clip_preserves_previous_output(source, count):
    for i in range(2):
        Image.new("RGB", (32, 8), "red").save(source / f"f{i:04d}.png")
    (source / "frames.txt").write_text(count)
    shots.CLIPS.mkdir()
    previous = shots.CLIPS / "book open.mp4"
    previous.write_bytes(b"previous")
    with pytest.raises(ValueError):
        shots.main(["book open"])
    assert previous.read_bytes() == b"previous"
