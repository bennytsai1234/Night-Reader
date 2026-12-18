"""把 website_shots_test 拍的畫面轉成網站用的檔案。

    python -I tool/website_preview/shots.py [名稱 ...]

- `<Linux 用 .local，其他平台用系統暫存>/night-reader-screens/web/<名稱>.png` → `website/shots/<名稱>.webp`
  （手機縮成 2/3、寬 786；平板縮成寬 1000）
- `<Linux 用 .local，其他平台用系統暫存>/night-reader-screens/web-clips/<名稱>/f0000.png…` →
  `website/clips/<名稱>.mp4`（30 fps、H.264、寬 786）與
  `website/shots/<名稱>.webp`（最後一格，當短片載入前的封面）

沒給名稱就全部轉。要有 ffmpeg 與 Pillow。
"""

import os
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
SRC = (ROOT / ".local" if sys.platform == "linux" else Path(tempfile.gettempdir())) / "night-reader-screens"
SHOTS = ROOT / "website" / "shots"
CLIPS = ROOT / "website" / "clips"


def width_for(image: Image.Image) -> int:
    # 手機 1179 寬縮成 786；平板 1600 寬縮成 1000。
    return 786 if image.width < 1400 else 1000


def save_webp(png: Path, out: Path) -> None:
    image = Image.open(png).convert("RGB")
    w = width_for(image)
    h = round(image.height * w / image.width)
    image.resize((w, h), Image.LANCZOS).save(out, "WEBP", quality=82, method=6)
    print(f"{out.relative_to(ROOT)}  {out.stat().st_size // 1024} KB")


def clip_frames(folder: Path) -> list[Path]:
    frames = list(folder.glob("f*.png"))
    expected = [folder / f"f{i:04d}.png" for i in range(len(frames))]
    if not frames or set(frames) != set(expected):
        raise ValueError(f"{folder} 需要從 f0000.png 開始的連續畫面")
    # 舊版只有連號圖。新版先寫 0，整段完成後才寫入總格數。
    count = folder / "frames.txt"
    if count.exists() and count.read_text(encoding="utf-8").strip() != str(len(frames)):
        raise ValueError(f"{folder} 未拍完或格數不符")
    return expected


def save_clip(folder: Path, frames: list[Path]) -> None:
    out = CLIPS / f"{folder.name}.mp4"
    with tempfile.TemporaryDirectory(dir=CLIPS) as tmp:
        video = Path(tmp) / out.name
        result = subprocess.run(
            [
                "ffmpeg", "-loglevel", "error", "-xerror", "-progress", "pipe:1",
                "-framerate", "30", "-i", str(folder / "f%04d.png"),
                "-vf", "scale=786:-2:flags=lanczos", "-c:v", "libx264",
                "-pix_fmt", "yuv420p", "-crf", "24", "-preset", "slow",
                "-movflags", "+faststart", str(video),
            ],
            check=True, stdout=subprocess.PIPE, text=True,
        )
        progress = dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)
        if int(progress.get("frame", 0)) != len(frames):
            raise ValueError(f"{folder} 轉檔格數不符")
        video.replace(out)
    print(f"{out.relative_to(ROOT)}  {out.stat().st_size // 1024} KB  {len(frames)} 格")
    save_webp(frames[-1], SHOTS / f"{folder.name}.webp")


def main(names: list[str]) -> None:
    stills = {p.stem: p for p in sorted((SRC / "web").glob("*.png"))}
    clips = {p.name: p for p in sorted((SRC / "web-clips").glob("*")) if p.is_dir()}
    available = stills.keys() | clips.keys()
    selected = set(names) or available
    if not selected or selected - available:
        raise ValueError(f"找不到拍攝素材：{sorted(selected - available) or SRC}")
    sequences = {p: clip_frames(p) for name, p in clips.items() if name in selected}
    SHOTS.mkdir(parents=True, exist_ok=True)
    CLIPS.mkdir(parents=True, exist_ok=True)
    for name, png in stills.items():
        if name in selected and name not in clips:
            save_webp(png, SHOTS / f"{name}.webp")
    for folder, frames in sequences.items():
        save_clip(folder, frames)


if __name__ == "__main__":
    os.chdir(ROOT)
    main(sys.argv[1:])
