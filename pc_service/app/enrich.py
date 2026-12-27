from __future__ import annotations

"""Backfill covers and categories for books already in the library."""

import json
import logging
from concurrent.futures import ThreadPoolExecutor
from typing import Callable

from .ai import classify_with_ai
from .covers import generate_cover
from .db import Database, utcnow_iso
from .prepare import dedupe_tags, path_hints
from .storage import put_blob
from .taxonomy import UNCLASSIFIED, Taxonomy

logger = logging.getLogger(__name__)

_BATCH = 100


def _json_list(raw) -> list:
    if isinstance(raw, list):
        return raw
    try:
        value = json.loads(raw or "[]")
        return value if isinstance(value, list) else []
    except (TypeError, json.JSONDecodeError):
        return []


def enrich_library(
    db: Database,
    taxonomy: Taxonomy,
    settings=None,
    *,
    progress_cb: Callable[[dict], None] | None = None,
    use_ai: bool = False,
    ai_transport=None,
) -> dict:
    """Ensure every book has a cover and a valid category; safe to rerun."""
    stats = {
        "books_checked": 0,
        "covers_generated": 0,
        "categories_filled": 0,
        "ai_classified": 0,
        "covers_missing": 0,
        "categories_missing": 0,
    }
    with db.connect() as conn:
        rows = conn.execute(
            "SELECT id, title, author, intro, cover_hash, category, category_locked, "
            "category_source, tags, metadata, file_path, source_path FROM books ORDER BY id"
        ).fetchall()
        blob_hashes = {str(r[0]) for r in conn.execute("SELECT hash FROM blobs")}
    total = len(rows)

    def emit(processed: int, current: str = "") -> None:
        if progress_cb:
            try:
                progress_cb(
                    {
                        "phase": "enriching",
                        "processed": processed,
                        "total": total,
                        "current": current,
                    }
                )
            except Exception:
                logger.debug("enrich progress callback failed", exc_info=True)

    ai_candidates: list[dict] = []
    pending_updates: list[dict] = []
    for index, row in enumerate(rows, start=1):
        book = dict(row)
        meta = {}
        try:
            meta = json.loads(book.get("metadata") or "{}")
            if not isinstance(meta, dict):
                meta = {}
        except (TypeError, json.JSONDecodeError):
            meta = {}
        category = book.get("category") or UNCLASSIFIED
        category_source = book.get("category_source") or "default"
        locked = bool(book.get("category_locked"))
        tags = _json_list(book.get("tags"))
        changed = False

        if not locked and (category in ("", UNCLASSIFIED) or category_source in ("default", "fallback")):
            classification = taxonomy.classify(
                book.get("title") or "",
                book.get("author") or "",
                book.get("intro") or "",
                subjects=list(meta.get("subjects") or []),
                filename_tags=list(meta.get("filename_tags") or []),
                path_hints=path_hints(book.get("file_path") or "") + path_hints(book.get("source_path") or ""),
            )
            rules_category = classification.category
            rules_source = classification.category_source
            if rules_category != UNCLASSIFIED:
                category = rules_category
                category_source = rules_source
                tags = dedupe_tags(tags + list(classification.tags))
                stats["categories_filled"] += 1
                changed = True
            elif use_ai and settings is not None and settings.ai_configured():
                fallback = taxonomy.fallback_category()
                if category != fallback or category_source != "fallback":
                    category = fallback
                    category_source = "fallback"
                    stats["categories_filled"] += 1
                    changed = True
                ai_candidates.append(book)
            else:
                fallback = taxonomy.fallback_category()
                if category != fallback or category_source != "fallback":
                    category = fallback
                    category_source = "fallback"
                    stats["categories_filled"] += 1
                    changed = True

        cover_hash = book.get("cover_hash") or ""
        needs_cover = not cover_hash or cover_hash not in blob_hashes
        if needs_cover:
            cover_hash = ""
        cover_data = None
        if needs_cover:
            cover_data = generate_cover(
                book.get("title") or "未命名",
                book.get("author") or "",
                category,
                seed=book.get("file_path") or book.get("title") or "",
            )
            stats["covers_generated"] += 1
            changed = True
        if changed:
            pending_updates.append(
                {
                    "id": book["id"],
                    "category": category,
                    "category_source": category_source,
                    "category_locked": int(locked),
                    "tags": json.dumps(tags, ensure_ascii=False),
                    "cover_data": cover_data,
                }
            )
        if category in ("", UNCLASSIFIED):
            stats["categories_missing"] += 1
        if needs_cover:
            stats["covers_missing"] += 1
        stats["books_checked"] = index
        if index % _BATCH == 0 or index == total:
            _flush(db, pending_updates)
            pending_updates = []
            emit(index, book.get("file_path") or "")
    _flush(db, pending_updates)

    if ai_candidates and settings is not None and settings.ai_configured():
        def run_ai(book: dict):
            try:
                meta = json.loads(book.get("metadata") or "{}")
                if not isinstance(meta, dict):
                    meta = {}
                return book, classify_with_ai(
                    book.get("title") or "",
                    book.get("author") or "",
                    book.get("intro") or "",
                    meta,
                    taxonomy,
                    settings,
                    transport=ai_transport,
                )
            except Exception:
                logger.debug("AI classification failed for book %s", book.get("id"), exc_info=True)
                return book, None

        workers = max(1, min(4, len(ai_candidates)))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            for book, result in pool.map(run_ai, ai_candidates):
                if not result or not result.get("category"):
                    continue
                with db.connect() as conn:
                    row = conn.execute(
                        "SELECT category_locked FROM books WHERE id=?", (book["id"],)
                    ).fetchone()
                    if row is None or int(row["category_locked"] or 0):
                        continue
                    tags = _json_list(
                        conn.execute("SELECT tags FROM books WHERE id=?", (book["id"],)).fetchone()["tags"]
                    )
                    conn.execute(
                        "UPDATE books SET category=?, category_source='ai', tags=?, updated_at=? WHERE id=?",
                        (
                            result["category"],
                            json.dumps(dedupe_tags(tags + list(result.get("tags") or [])), ensure_ascii=False),
                            utcnow_iso(),
                            book["id"],
                        ),
                    )
                    conn.commit()
                    stats["ai_classified"] += 1

    with db.connect() as conn:
        stats["covers_missing"] = int(
            conn.execute(
                "SELECT COUNT(*) FROM books WHERE cover_hash IS NULL OR cover_hash=''"
            ).fetchone()[0]
        )
        stats["categories_missing"] = int(
            conn.execute(
                "SELECT COUNT(*) FROM books WHERE category IN ('', ?)", (UNCLASSIFIED,)
            ).fetchone()[0]
        )
    emit(total)
    return stats


def _flush(db: Database, updates: list[dict]) -> None:
    if not updates:
        return
    now = utcnow_iso()
    with db.connect() as conn:
        for item in updates:
            cover_hash = None
            cover_mime = None
            if item.get("cover_data"):
                blob = put_blob(conn, item["cover_data"], "cover")
                cover_hash = blob["hash"]
                cover_mime = "image/png"
            if cover_hash:
                conn.execute(
                    "UPDATE books SET category=?, category_source=?, tags=?, cover_path=NULL, "
                    "cover_hash=?, cover_mime=?, updated_at=? WHERE id=?",
                    (
                        item["category"], item["category_source"], item["tags"],
                        cover_hash, cover_mime, now, item["id"],
                    ),
                )
            else:
                conn.execute(
                    "UPDATE books SET category=?, category_source=?, tags=?, updated_at=? WHERE id=?",
                    (item["category"], item["category_source"], item["tags"], now, item["id"]),
                )
        conn.commit()
