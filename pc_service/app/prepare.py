from __future__ import annotations

"""Shared metadata finalisation helpers used by sequential and parallel scans."""

import re
from pathlib import Path, PurePosixPath

from .covers import generate_cover
from .metadata import BookMeta
from .taxonomy import UNCLASSIFIED, Taxonomy

_BRACKET_RE = re.compile(r"[\[【(（]([^\[\]【】()（）]{1,40})[\]】)）]")
_DRIVE_RE = re.compile(r"^[A-Za-z]:$")
_CJK_HINT_RE = re.compile("[" + "".join(chr(lo) + "-" + chr(hi) for lo, hi in [(0x3400, 0x9FFF)]) + "]")


def dedupe_tags(tags: list[str], limit: int = 24) -> list[str]:
    result: list[str] = []
    seen: set[str] = set()
    for tag in tags:
        if not isinstance(tag, str):
            continue
        clean = " ".join(tag.strip().split())
        if not clean:
            continue
        key = clean.casefold()
        if key in seen:
            continue
        seen.add(key)
        result.append(clean)
        if len(result) >= limit:
            break
    return result


def path_hints(path_value: str) -> list[str]:
    """Directory names and bracketed filename annotations as classifier hints."""
    raw = str(path_value or "")
    parts = [p for p in re.split(r"!.?[/\\]|[/\\]", raw) if p]
    hints: list[str] = []
    for part in parts[:-1]:
        part = part.strip()
        if not part or _DRIVE_RE.match(part) or len(part) < 2:
            continue
        # Only CJK-looking directory names carry genre signals; ASCII system
        # paths (temp dirs, user folders) would otherwise match short rules.
        if not _CJK_HINT_RE.search(part):
            continue
        hints.append(part[:80])
    filename = parts[-1] if parts else ""
    for match in _BRACKET_RE.finditer(filename):
        hint = match.group(1).strip()
        if hint:
            hints.append(hint[:80])
    # De-duplicate while preserving order.
    result: list[str] = []
    seen: set[str] = set()
    for hint in hints:
        key = hint.casefold()
        if key not in seen:
            seen.add(key)
            result.append(hint)
        if len(result) >= 24:
            break
    return result


def stem_for_path(path_value: str, fallback: str = "") -> str:
    raw = str(path_value or "")
    if "!/" in raw:
        raw = raw.rsplit("!/", 1)[1]
    try:
        stem = PurePosixPath(raw.replace("\\", "/")).stem
    except Exception:
        stem = ""
    return stem or fallback


def finalize_meta(
    taxonomy: Taxonomy,
    meta: BookMeta,
    *,
    path_value: str,
    fallback_path: Path,
    fmt: str,
    archive_chain: list[str],
    digest: str,
    existing: dict | None = None,
) -> dict:
    """Fill classification/status/cover and return DB-ready metadata fields."""
    if meta.metadata is None:
        meta.metadata = {}
    metadata = dict(meta.metadata)
    metadata["filename_tags"] = list(metadata.get("filename_tags") or meta.tags)
    metadata["archive_chain"] = list(archive_chain)
    metadata["original_extension"] = "".join(fallback_path.suffixes).lower()
    metadata["sniffed_format"] = fmt
    metadata["storage_blob"] = digest

    subjects = list(metadata.get("subjects") or [])
    filename_tags = list(metadata.get("filename_tags") or [])
    classification = taxonomy.classify(
        meta.title,
        meta.author,
        meta.intro,
        subjects=subjects,
        filename_tags=filename_tags,
        path_hints=path_hints(path_value),
    )
    category = classification.category
    category_source = classification.category_source
    if category == UNCLASSIFIED:
        category = taxonomy.fallback_category()
        category_source = "fallback"
    tags = dedupe_tags(list(classification.tags) + list(meta.tags))

    status_hints = list(metadata.get("status_hints") or [])
    meta_status = taxonomy.detect_book_status(status_hints)
    if meta_status == "unknown":
        meta_status = taxonomy.detect_book_status([stem_for_path(path_value, fallback_path.stem)] + filename_tags)
    status = meta_status
    status_source = "unknown"
    if meta_status != "unknown":
        metadata_hints = taxonomy.detect_book_status(status_hints)
        status_source = "metadata" if metadata_hints != "unknown" else "filename"

    title = meta.title or fallback_path.stem or "未命名"
    cover = meta.cover
    if not cover:
        cover = generate_cover(title, meta.author, category, seed=path_value or title)

    return {
        "title": title,
        "author": meta.author or "",
        "intro": meta.intro or "",
        "word_count": int(meta.word_count or 0),
        "status": status,
        "status_source": status_source,
        "category": category,
        "category_source": category_source,
        "tags": tags,
        "metadata": metadata,
        "text_fingerprint": meta.text_fingerprint,
        "cover": cover,
        "fmt": fmt,
    }
