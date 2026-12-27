from __future__ import annotations

"""Deterministic generated covers for books without embedded artwork."""

import hashlib
import io
import os
import re
from functools import lru_cache
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

COVER_WIDTH = 480
COVER_HEIGHT = 640

# Ink-on-paper palettes chosen deterministically from the book title.
_PALETTES = (
    ((28, 43, 58), (241, 234, 221), (196, 150, 82)),
    ((47, 62, 55), (243, 239, 224), (181, 128, 72)),
    ((66, 45, 42), (245, 236, 222), (198, 146, 95)),
    ((38, 48, 72), (238, 235, 226), (186, 143, 93)),
    ((55, 42, 63), (242, 236, 229), (190, 152, 110)),
    ((35, 55, 62), (236, 240, 232), (168, 134, 84)),
    ((72, 51, 34), (247, 240, 226), (154, 106, 66)),
    ((44, 44, 48), (240, 236, 228), (178, 140, 92)),
)

_FONT_CANDIDATES = (
    "C:/Windows/Fonts/msyh.ttc",
    "C:/Windows/Fonts/msyhbd.ttc",
    "C:/Windows/Fonts/simhei.ttf",
    "C:/Windows/Fonts/simsun.ttc",
    "C:/Windows/Fonts/Deng.ttf",
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
    "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    "/System/Library/Fonts/PingFang.ttc",
)


@lru_cache(maxsize=16)
def _font(size: int, bold: bool = False) -> ImageFont.ImageFont:
    candidates = list(_FONT_CANDIDATES)
    if bold:
        candidates = [
            "C:/Windows/Fonts/msyhbd.ttc",
            "C:/Windows/Fonts/simhei.ttf",
        ] + candidates
    for raw in candidates:
        path = Path(raw)
        if not path.is_file():
            continue
        try:
            return ImageFont.truetype(str(path), size)
        except Exception:
            continue
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def _wrap(text: str, font: ImageFont.ImageFont, max_width: int, max_lines: int) -> list[str]:
    clean = " ".join(str(text or "").replace("\n", " ").split())
    if not clean:
        return []
    # Prefer CJK-friendly per-character wrapping; keep Latin words together.
    tokens = re.findall(r"[A-Za-z0-9]+|[^\sA-Za-z0-9]", clean)
    lines: list[str] = []
    current = ""
    for token in tokens:
        candidate = token if not current else current + token
        try:
            width = font.getlength(candidate)
        except Exception:
            width = len(candidate) * 12
        if width <= max_width or not current:
            current = candidate
        else:
            lines.append(current)
            current = token
            if len(lines) >= max_lines:
                break
    if current and len(lines) < max_lines:
        lines.append(current)
    if len(lines) == max_lines and tokens:
        last = lines[-1]
        if len(last) > 1:
            lines[-1] = last[:-1] + "…"
    return lines


def generate_cover(title: str, author: str = "", category: str = "", *, seed: str | None = None) -> bytes:
    """Render a deterministic PNG cover (480x640) for a book."""
    key = (seed if seed is not None else f"{title or ''}|{author or ''}").encode("utf-8")
    digest = hashlib.sha256(key).digest()
    bg, paper, accent = _PALETTES[digest[0] % len(_PALETTES)]
    accent = tuple(max(0, min(255, c + (digest[1] % 17) - 8)) for c in accent)

    image = Image.new("RGB", (COVER_WIDTH, COVER_HEIGHT), bg)
    draw = ImageDraw.Draw(image)

    # Subtle vertical panel to give the cover depth without heavy work.
    margin = 34
    draw.rectangle((margin, margin, COVER_WIDTH - margin, COVER_HEIGHT - margin), fill=paper)
    draw.rectangle((margin, margin, margin + 14, COVER_HEIGHT - margin), fill=accent)
    draw.rectangle((margin, margin, COVER_WIDTH - margin, margin + 8), fill=accent)

    title_text = str(title or "").strip() or "未命名"
    author_text = str(author or "").strip()
    category_text = str(category or "").strip()

    title_font = _font(42 if len(title_text) <= 10 else 34, bold=True)
    max_text_width = COVER_WIDTH - margin * 2 - 64
    lines = _wrap(title_text, title_font, max_text_width, 5)
    y = 150
    for line in lines:
        try:
            bbox = draw.textbbox((0, 0), line, font=title_font)
            line_height = bbox[3] - bbox[1]
        except Exception:
            line_height = 48
        draw.text((margin + 46, y), line, font=title_font, fill=bg)
        y += line_height + 18

    if author_text:
        author_font = _font(26)
        author_lines = _wrap(author_text, author_font, max_text_width, 2)
        y = max(y + 24, 430)
        for line in author_lines[:2]:
            draw.text((margin + 46, y), line, font=author_font, fill=(92, 84, 74))
            y += 34

    if category_text:
        badge_font = _font(20)
        badge = category_text.split("/")[-1][:12]
        try:
            badge_width = int(badge_font.getlength(badge))
        except Exception:
            badge_width = len(badge) * 20
        bx = margin + 46
        by = COVER_HEIGHT - margin - 54
        draw.rectangle((bx, by, bx + badge_width + 28, by + 36), fill=accent)
        draw.text((bx + 14, by + 7), badge, font=badge_font, fill=paper)

    brand_font = _font(18)
    draw.text((COVER_WIDTH - margin - 62, COVER_HEIGHT - margin - 34), "夜读", font=brand_font, fill=(130, 120, 106))

    buf = io.BytesIO()
    image.save(buf, format="PNG", optimize=False)
    return buf.getvalue()
