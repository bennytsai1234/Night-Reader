from __future__ import annotations

import hashlib
import json
import re
import sqlite3
import unicodedata

FORMAT_PRIORITY = {
    "epub": 100,
    "txt": 85,
    "cbz": 80,
    "azw3": 75,
    "azw": 74,
    "mobi": 70,
    "fb2": 65,
    "docx": 60,
    "pdf": 55,
}

REASON_LABELS = {
    "sha256": "文件完全相同（SHA-256）",
    "text_fingerprint": "规范化文本指纹相同",
    "title_author": "规范化书名与作者相同",
    "title_author_missing": "书名相同（作者缺失）",
}

AUTHOR_PREFIX_RE = re.compile(r"^(?:作者|著者|author)\s*[:：]?\s*", re.IGNORECASE)
AUTHOR_SUFFIX_RE = re.compile(r"\s*(?:著|编著|编|译|著绘|校注|点校|主编)$")
MISSING_AUTHOR_VALUES = {"unknown", "未知", "未知作者", "作者未知", "匿名"}
AI_TIE_MARGIN = 10.0


def normalize_identity_text(value: str) -> str:
    """NFKC + casefold, keep only letters/digits/CJK characters."""
    text = unicodedata.normalize("NFKC", value or "").casefold()
    return "".join(ch for ch in text if ch.isalnum())


def normalize_title(value: str) -> str:
    return normalize_identity_text(value)


def _normalize_author_part(value: str) -> str:
    text = unicodedata.normalize("NFKC", value or "").strip()
    text = AUTHOR_PREFIX_RE.sub("", text).strip()
    text = AUTHOR_SUFFIX_RE.sub("", text).strip()
    normalized = normalize_identity_text(text)
    if normalized in MISSING_AUTHOR_VALUES:
        return ""
    return normalized


def normalize_author(value: str) -> str:
    # Multiple authors are joined with separators; normalize each separately.
    parts = re.split(r"[、,，;；/&]+", value or "")
    normalized = [_normalize_author_part(part) for part in parts]
    normalized = sorted({p for p in normalized if p})
    return "|".join(normalized)


def book_metadata(book: dict) -> dict:
    raw = book.get("metadata")
    if isinstance(raw, dict):
        return raw
    if isinstance(raw, str) and raw.strip():
        try:
            value = json.loads(raw)
        except (TypeError, json.JSONDecodeError):
            return {}
        return value if isinstance(value, dict) else {}
    return {}


def book_signals(book: dict) -> dict:
    """Extract compact, deterministic quality signals stored in the book row."""
    meta = book_metadata(book)
    fmt = str(book.get("format") or "").lower()
    flags: set[str] = set()
    quality_raw = meta.get("quality_flags")
    if isinstance(quality_raw, (list, tuple)):
        flags.update(str(item) for item in quality_raw if item)
    elif isinstance(quality_raw, str) and quality_raw.strip():
        flags.add(quality_raw.strip())
    for key in ("ads", "has_ads", "ad_detected"):
        if meta.get(key):
            flags.add("ads")
    for key in ("garbled", "garbled_text", "mojibake"):
        if meta.get(key):
            flags.add("garbled")
    for key in ("truncated", "content_truncated"):
        if meta.get(key):
            flags.add("truncated")
    quality = meta.get("quality")
    if isinstance(quality, str) and quality.strip().lower() in (
        "bad",
        "poor",
        "corrupt",
        "truncated",
        "garbled",
    ):
        flags.add(f"quality_{quality.strip().lower()}")
    has_text = meta.get("has_text")
    word_count = max(0, int(book.get("word_count") or 0))
    if fmt != "cbz" and (has_text is False or word_count <= 0):
        flags.add("empty_content")
    encoding = str(meta.get("encoding_guess") or "").strip().lower()
    if encoding and encoding not in ("utf-8", "utf8", "ascii"):
        flags.add("legacy_encoding")
    sniffed = str(meta.get("sniffed_format") or "").strip().lower().lstrip(".")
    valid_epub = False
    if fmt == "epub":
        valid_epub = (not sniffed or sniffed == "epub") and has_text is not False
        if not valid_epub:
            flags.add("invalid_epub")
    chapter_count = meta.get("chapter_count")
    if not isinstance(chapter_count, int) or isinstance(chapter_count, bool):
        chapters = meta.get("chapters")
        chapter_count = len(chapters) if isinstance(chapters, list) else 0
    chapter_count = max(0, int(chapter_count or 0))
    latest_chapter = (
        meta.get("latest_chapter")
        or meta.get("last_chapter")
        or meta.get("latest_chapter_title")
        or ""
    )
    return {
        "format": fmt,
        "metadata": meta,
        "flags": sorted(flags),
        "has_text": has_text,
        "encoding": encoding,
        "valid_epub": valid_epub,
        "word_count": word_count,
        "chapter_count": chapter_count,
        "latest_chapter": str(latest_chapter or "").strip(),
        "cover": bool(book.get("cover_path") or book.get("cover_hash")),
        "category": str(book.get("category") or "").strip(),
        "intro": str(book.get("intro") or "").strip(),
        "author": str(book.get("author") or "").strip(),
        "status": str(book.get("status") or "unknown").strip().lower(),
        "file_size": max(0, int(book.get("file_size") or 0)),
    }


def score_book(book: dict) -> dict:
    """Deterministic copy-quality score used before any LLM tie-breaker.

    Components are intentionally small and explainable: content completeness,
    text quality, metadata completeness, format preference and integrity/size.
    Newer copies win only when deterministic scores tie.
    """
    signals = book_signals(book)
    meta = signals["metadata"]
    fmt = signals["format"]
    flags = set(signals["flags"])
    score = float(FORMAT_PRIORITY.get(fmt, 40))
    components: dict[str, float] = {"format": float(FORMAT_PRIORITY.get(fmt, 40))}

    content = 0.0
    if fmt != "cbz":
        content += min(signals["word_count"], 2_000_000) / 20000.0
        if signals["chapter_count"]:
            content += min(signals["chapter_count"], 2000) / 100.0
        if signals["latest_chapter"]:
            content += 5.0
    else:
        page_count = meta.get("page_count")
        try:
            page_count = max(0, int(page_count or 0))
        except (TypeError, ValueError):
            page_count = 0
        content += min(page_count, 2000) / 100.0
    components["content"] = round(content, 4)
    score += content

    quality = 0.0
    if signals["valid_epub"]:
        quality += 20.0
    if signals["has_text"] is True:
        quality += 10.0
    if "empty_content" in flags:
        quality -= 120.0
    if "garbled" in flags:
        quality -= 80.0
    if "truncated" in flags or "quality_truncated" in flags:
        quality -= 60.0
    if "invalid_epub" in flags:
        quality -= 60.0
    if "ads" in flags:
        quality -= 25.0
    if any(flag.startswith("quality_") for flag in flags):
        quality -= 40.0
    if "legacy_encoding" in flags:
        quality -= 8.0
    components["quality"] = round(quality, 4)
    score += quality

    metadata_score = 0.0
    if signals["cover"]:
        metadata_score += 8.0
    if signals["category"] and signals["category"] not in ("未分类", "其他"):
        metadata_score += 6.0
    if signals["intro"]:
        metadata_score += 8.0
    if signals["author"]:
        metadata_score += 6.0
    if signals["status"] in ("serializing", "completed"):
        metadata_score += 4.0
    if signals["word_count"] > 0:
        metadata_score += 4.0
    if book.get("converted_sha256") or book.get("converted_path"):
        metadata_score += 2.0
    components["metadata"] = round(metadata_score, 4)
    score += metadata_score

    integrity = 0.0
    if signals["file_size"] > 0:
        integrity += 3.0
    upload_state = str(book.get("upload_state") or "ready").lower()
    if upload_state in ("ready", "convertible"):
        integrity += 2.0
    elif upload_state == "conversion_failed":
        integrity -= 15.0
    if str(book.get("sha256") or "").strip():
        integrity += 2.0
    components["integrity"] = round(integrity, 4)
    score += integrity

    stamp = max(str(book.get("updated_at") or ""), str(book.get("created_at") or ""))
    return {
        "total": round(score, 4),
        "components": components,
        "flags": sorted(flags),
        "signals": signals,
        "newest": stamp,
    }


def quality_key(book: dict) -> tuple:
    return (
        score_book(book)["total"],
        max(str(book.get("updated_at") or ""), str(book.get("created_at") or "")),
        int(book.get("id") or 0),
    )


def rank_members(members: list[dict]) -> list[dict]:
    """Deterministic best-first ranking (does not honor primary_locked)."""
    return sorted(members, key=quality_key, reverse=True)


def select_primary(members: list[dict]) -> dict:
    locked = [m for m in members if m.get("primary_locked")]
    pool = locked or members
    return max(pool, key=quality_key)


def group_has_locked_primary(members: list[dict]) -> bool:
    return any(m.get("primary_locked") for m in members)


def is_ambiguous_group(members: list[dict], margin: float = AI_TIE_MARGIN) -> bool:
    if len(members) < 2 or group_has_locked_primary(members):
        return False
    ranked = rank_members(members)
    top = score_book(ranked[0])["total"]
    second = score_book(ranked[1])["total"]
    return (top - second) <= max(0.0, float(margin))


def recompute_duplicates(conn: sqlite3.Connection) -> dict:
    rows = [dict(r) for r in conn.execute("SELECT * FROM books").fetchall()]
    parent: dict[int, int] = {row["id"]: row["id"] for row in rows}

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb] = ra

    # Normalize once; rows with a missing author may bridge to the title group
    # only when every author-present copy of that title agrees on one author.
    normalized: dict[int, tuple[str, str]] = {}
    authors_by_title: dict[str, set[str]] = {}
    missing_author_titles: set[str] = set()
    for row in rows:
        nt = normalize_title(row.get("title") or "")
        na = normalize_author(row.get("author") or "")
        row["norm_title"] = nt
        row["norm_author"] = na
        normalized[row["id"]] = (nt, na)
        if len(nt) >= 2:
            if na:
                authors_by_title.setdefault(nt, set()).add(na)
            else:
                missing_author_titles.add(nt)

    key_owner: dict[str, int] = {}
    row_keys: dict[int, dict[str, str]] = {}
    for row in rows:
        nt, na = normalized[row["id"]]
        keys: dict[str, str] = {}
        sha = (row.get("sha256") or "").strip()
        if sha:
            keys["sha256"] = f"sha:{sha}"
        fp = (row.get("text_fingerprint") or "").strip()
        if fp:
            keys["text_fingerprint"] = f"fp:{fp}"
        if len(nt) >= 2:
            keys["title_author"] = f"ta:{nt}\x00{na}"
            title_authors = authors_by_title.get(nt)
            if nt in missing_author_titles and title_authors and len(title_authors) == 1:
                keys["title_author_missing"] = f"tam:{nt}"
        row_keys[row["id"]] = keys
        for k in keys.values():
            if k in key_owner:
                union(key_owner[k], row["id"])
            else:
                key_owner[k] = row["id"]

    groups: dict[int, list[dict]] = {}
    for row in rows:
        groups.setdefault(find(row["id"]), []).append(row)

    summary = {"duplicate_groups": 0, "duplicate_books": 0, "primary_books": 0}
    updates = []
    for members in groups.values():
        if len(members) == 1:
            row = members[0]
            updates.append((None, "[]", 1, None, row["norm_title"], row["norm_author"], row["id"]))
            summary["primary_books"] += 1
            continue
        summary["duplicate_groups"] += 1
        summary["duplicate_books"] += len(members)
        all_keys = sorted({k for row in members for k in row_keys[row["id"]].values()})
        group_id = "dup_" + hashlib.sha256("|".join(all_keys).encode("utf-8")).hexdigest()[:12]
        primary = select_primary(members)
        # Count collisions per key kind.
        counts: dict[str, dict[str, int]] = {}
        for row in members:
            for kind, key in row_keys[row["id"]].items():
                counts.setdefault(kind, {})[key] = counts.setdefault(kind, {}).get(key, 0) + 1
        for row in members:
            reasons = []
            for kind, key in row_keys[row["id"]].items():
                if counts[kind].get(key, 0) > 1:
                    reasons.append(kind)
            is_primary = 1 if row["id"] == primary["id"] else 0
            duplicate_of = None if is_primary else primary["id"]
            updates.append(
                (
                    group_id,
                    json.dumps(reasons, ensure_ascii=False),
                    is_primary,
                    duplicate_of,
                    row["norm_title"],
                    row["norm_author"],
                    row["id"],
                )
            )
    conn.executemany(
        "UPDATE books SET dup_group = ?, dup_reasons = ?, is_primary = ?, duplicate_of = ?, norm_title = ?, norm_author = ? WHERE id = ?",
        updates,
    )
    conn.commit()
    return summary


def duplicate_groups(conn: sqlite3.Connection) -> list[dict]:
    rows = [dict(r) for r in conn.execute("SELECT * FROM books WHERE dup_group IS NOT NULL ORDER BY dup_group, is_primary DESC, id").fetchall()]
    grouped: dict[str, list[dict]] = {}
    for row in rows:
        grouped.setdefault(row["dup_group"], []).append(row)
    result = []
    for group_id, members in grouped.items():
        members.sort(key=lambda m: (0 if m["is_primary"] else 1, tuple(-x if isinstance(x, (int, float)) else x for x in quality_key(m))))
        for m in members:
            reasons = _load_json_list(m.get("dup_reasons"))
            m["dup_reasons"] = reasons
            m["dup_reason_labels"] = [REASON_LABELS.get(r, r) for r in reasons]
            m["tags"] = _load_json_list(m.get("tags"))
        result.append({"group_id": group_id, "size": len(members), "primary_id": next((m["id"] for m in members if m["is_primary"]), members[0]["id"]), "books": members})
    result.sort(key=lambda g: g["group_id"])
    return result


def _load_json_list(raw) -> list:
    if isinstance(raw, list):
        return raw
    if not raw:
        return []
    try:
        val = json.loads(raw)
        return val if isinstance(val, list) else []
    except (TypeError, json.JSONDecodeError):
        return []
