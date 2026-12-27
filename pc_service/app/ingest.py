from __future__ import annotations

import json
import logging
import shutil
import sqlite3
import uuid
from pathlib import Path, PurePosixPath

from .archives import archive_kind, extract_archive, is_zip_comic
from .config import DIRECT_UPLOAD_FORMATS, find_calibre_convert
from .covers import generate_cover
from .db import row_to_dict, utcnow_iso
from .dedupe import normalize_author, normalize_title
from .metadata import BookMeta, extract_metadata, parse_filename, sha256_file, sniff_image_ext
from .originals import delete_original, record_deletion, verify_book_committed
from .prepare import path_hints
from .scanner import (
    BOOK_FORMAT_BY_EXT,
    CACHE_VERSION,
    COVER_MIME,
    UNCLASSIFIED,
    _ArchiveContext,
    _dedupe_tags,
    detect_book_format,
)
from .storage import blob_exists, get_blob_info, put_blob, store_file
from .taxonomy import Taxonomy

logger = logging.getLogger(__name__)

_MAX_COVER_BYTES = 12 * 1024 * 1024


def store_cover_blob(conn: sqlite3.Connection, data: bytes | None) -> tuple[str | None, str | None]:
    if not data or len(data) > _MAX_COVER_BYTES:
        return None, None
    ext = sniff_image_ext(data)
    if not ext:
        return None, None
    blob = put_blob(conn, data, "cover")
    return blob["hash"], COVER_MIME.get(ext, "application/octet-stream")


def refresh_upload_state(
    scanner,
    conn: sqlite3.Connection,
    fmt: str,
    existing: dict | None = None,
    *,
    allow_previous_conversion: bool = False,
) -> tuple[str, str, str | None, int | None]:
    if fmt in DIRECT_UPLOAD_FORMATS:
        return "ready", "", None, None
    if allow_previous_conversion and existing:
        conv_sha = existing.get("converted_sha256")
        if conv_sha and blob_exists(conn, conv_sha):
            return "ready", "已转换为 EPUB", conv_sha, int(existing.get("converted_size") or 0)
    if find_calibre_convert(scanner.settings):
        return "convertible", "可用 Calibre 转换为 EPUB 后上传", None, None
    return "needs_conversion", "需转换/不可上传：未找到 Calibre ebook-convert", None, None


def _delete_direct_original(
    scanner,
    conn: sqlite3.Connection,
    path: Path,
    file_key: str,
    digest: str,
    size: int,
    report: dict,
) -> None:
    if not verify_book_committed(conn, file_key, digest):
        return
    roots = list(getattr(scanner, "_scan_roots", []) or [])
    ok, error = delete_original(path, roots, scanner.settings.data_dir)
    record_deletion(report, path=path, size=size, ok=ok, error=error)


def import_book(
    scanner,
    path: Path,
    *,
    folder_id: int | None,
    source_path: Path | str,
    source_archive: str | None,
    archive_chain: list[str],
    report: dict,
    file_key: str | None = None,
) -> str:
    path = Path(path)
    fmt = detect_book_format(path)
    if not fmt:
        return "ignored"
    try:
        stat = path.stat()
    except OSError as exc:
        report["errors"].append({"path": str(path), "error": f"stat_failed: {exc}"})
        return "error"
    actual_file_path = file_key or str(path.resolve())
    source_path_str = str(Path(source_path).resolve())
    direct = source_archive is None
    taxonomy: Taxonomy = scanner.taxonomy
    now = utcnow_iso()

    with scanner.db.connect() as conn:
        existing = row_to_dict(
            conn.execute("SELECT * FROM books WHERE file_path=?", (actual_file_path,)).fetchone()
        )
        if (
            existing
            and direct
            and blob_exists(conn, existing.get("sha256"))
            and int(existing["file_size"] or 0) == stat.st_size
            and abs(float(existing["file_mtime"] or 0) - stat.st_mtime) < 1e-6
        ):
            upload_state, upload_note, conv_sha, conv_size = refresh_upload_state(
                scanner, conn, fmt, existing, allow_previous_conversion=True
            )
            conn.execute(
                """UPDATE books SET folder_id=?, source_path=?, source_archive=?, archive_chain=?,
                       upload_state=?, upload_note=?, converted_path=NULL, converted_sha256=?,
                       converted_size=?, updated_at=? WHERE id=?""",
                (
                    folder_id, source_path_str, source_archive,
                    json.dumps(archive_chain, ensure_ascii=False), upload_state, upload_note,
                    conv_sha, conv_size, now, existing["id"],
                ),
            )
            conn.commit()
            report["books_unchanged"] += 1
            if scanner.settings.delete_originals and direct:
                _delete_direct_original(
                    scanner, conn, path, actual_file_path,
                    str(existing.get("sha256") or ""), stat.st_size, report,
                )
            return "unchanged"

        blob = store_file(conn, path, fmt)
        digest = blob["hash"]
        if (
            existing
            and existing.get("sha256") == digest
            and blob_exists(conn, digest)
            and int(existing["file_size"] or 0) == int(blob["raw_size"])
        ):
            upload_state, upload_note, conv_sha, conv_size = refresh_upload_state(
                scanner, conn, fmt, existing, allow_previous_conversion=True
            )
            conn.execute(
                """UPDATE books SET folder_id=?, source_path=?, source_archive=?, archive_chain=?,
                       file_size=?, file_mtime=?, upload_state=?, upload_note=?, converted_path=NULL,
                       converted_sha256=?, converted_size=?, updated_at=? WHERE id=?""",
                (
                    folder_id, source_path_str, source_archive,
                    json.dumps(archive_chain, ensure_ascii=False), int(blob["raw_size"]),
                    stat.st_mtime, upload_state, upload_note, conv_sha, conv_size, now,
                    existing["id"],
                ),
            )
            conn.commit()
            report["books_unchanged"] += 1
            if scanner.settings.delete_originals and direct:
                _delete_direct_original(
                    scanner, conn, path, actual_file_path, digest, int(blob["raw_size"]), report,
                )
            return "unchanged"

        try:
            meta = extract_metadata(
                path, fmt, status_keywords=taxonomy.status_keywords, known_terms=taxonomy.known_terms
            )
        except Exception as exc:
            logger.warning("metadata extraction failed for %s: %s", path, exc)
            fname = parse_filename(path, taxonomy.status_keywords, taxonomy.known_terms)
            meta = BookMeta(
                title=fname["title"] or path.stem,
                author=fname["author"],
                status=fname["status"],
                tags=list(fname["tags"]),
                metadata={
                    "filename_tags": fname["tags"],
                    "filename_status": fname["status"],
                    "status_hints": [],
                    "metadata_error": str(exc),
                    "has_text": False,
                    "word_count_source": "unknown",
                },
            )
            report["warnings"].append(
                {"path": str(path), "reason": "metadata_error", "message": str(exc)}
            )

        if not meta.metadata:
            meta.metadata = {}
        meta.metadata["filename_tags"] = list(meta.metadata.get("filename_tags") or meta.tags)
        meta.metadata["archive_chain"] = list(archive_chain)
        meta.metadata["original_extension"] = "".join(path.suffixes).lower()
        meta.metadata["sniffed_format"] = fmt
        meta.metadata["storage_blob"] = digest

        subjects = list(meta.metadata.get("subjects") or [])
        filename_tags = list(meta.metadata.get("filename_tags") or [])
        classification = taxonomy.classify(
            meta.title, meta.author, meta.intro, subjects=subjects,
            filename_tags=filename_tags, path_hints=path_hints(actual_file_path),
        )
        category = classification.category
        category_source = classification.category_source
        tags = _dedupe_tags(list(classification.tags) + list(meta.tags))

        meta_status = taxonomy.detect_book_status(
            list(meta.metadata.get("status_hints") or [])
        )
        if meta_status == "unknown":
            meta_status = taxonomy.detect_book_status([path.stem] + filename_tags)
        status = meta_status
        status_source = "unknown"
        if meta_status != "unknown":
            metadata_hints = taxonomy.detect_book_status(
                list(meta.metadata.get("status_hints") or [])
            )
            status_source = "metadata" if metadata_hints != "unknown" else "filename"

        category_locked = bool(existing and existing["category_locked"])
        status_locked = bool(existing and existing["status_locked"])
        if (
            not category_locked
            and category == UNCLASSIFIED
            and scanner.settings.ai_configured()
        ):
            from .ai import classify_with_ai

            ai_result = classify_with_ai(
                meta.title, meta.author, meta.intro, meta.metadata, taxonomy,
                scanner.settings, transport=getattr(scanner, "ai_transport", None),
            )
            if ai_result:
                category = ai_result["category"]
                category_source = "ai"
                if ai_result.get("tags"):
                    tags = _dedupe_tags(tags + list(ai_result["tags"]))
                if status == "unknown" and ai_result.get("status") and not status_locked:
                    status = ai_result["status"]
                    status_source = "ai"
                report["ai_used"] = int(report.get("ai_used") or 0) + 1

        if category == UNCLASSIFIED and category_source == "default":
            category = taxonomy.fallback_category()
            category_source = "fallback"

        if category_locked and existing:
            category = existing["category"]
            category_source = existing.get("category_source") or "manual"
        if status_locked and existing:
            status = existing["status"]
            status_source = existing.get("status_source") or "manual"
        if category == UNCLASSIFIED and category_source == "default":
            tags = _dedupe_tags(tags)

        same_content = bool(existing and existing.get("sha256") == digest)
        upload_state, upload_note, conv_sha, conv_size = refresh_upload_state(
            scanner, conn, fmt, existing, allow_previous_conversion=same_content
        )
        cover_data = meta.cover
        if not cover_data:
            cover_data = generate_cover(meta.title or path.stem, meta.author, category, seed=actual_file_path)
        cover_hash, cover_mime = store_cover_blob(conn, cover_data)
        metadata_json = json.dumps(meta.metadata, ensure_ascii=False, default=str)
        norm_title = normalize_title(meta.title)
        norm_author = normalize_author(meta.author)
        original_ext = "".join(path.suffixes).lower()
        values = (
            folder_id, meta.title or path.stem, meta.author or "", meta.intro or "",
            cover_mime, cover_hash, int(meta.word_count or 0), status, int(status_locked),
            status_source, category, int(category_locked), category_source,
            json.dumps(tags, ensure_ascii=False), fmt, original_ext, actual_file_path,
            source_path_str, source_archive, json.dumps(archive_chain, ensure_ascii=False),
            int(blob["raw_size"]), stat.st_mtime, digest, meta.text_fingerprint,
            norm_title, norm_author, metadata_json, upload_state, upload_note,
            conv_sha, conv_size,
        )
        if existing:
            conn.execute(
                """UPDATE books SET folder_id=?, title=?, author=?, intro=?,
                       cover_path=NULL, cover_mime=?, cover_hash=?, word_count=?,
                       status=?, status_locked=?, status_source=?, category=?, category_locked=?,
                       category_source=?, tags=?, format=?, original_ext=?, file_path=?,
                       source_path=?, source_archive=?, archive_chain=?, file_size=?, file_mtime=?,
                       sha256=?, text_fingerprint=?, norm_title=?, norm_author=?, metadata=?,
                       upload_state=?, upload_note=?, converted_path=NULL, converted_sha256=?,
                       converted_size=?, updated_at=? WHERE id=?""",
                (*values, now, existing["id"]),
            )
            outcome = "updated"
            report["books_updated"] += 1
        else:
            conn.execute(
                """INSERT INTO books (
                       folder_id, title, author, intro, cover_path, cover_mime, cover_hash,
                       word_count, status, status_locked, status_source, category, category_locked,
                       category_source, tags, format, original_ext, file_path, source_path,
                       source_archive, archive_chain, file_size, file_mtime, sha256,
                       text_fingerprint, norm_title, norm_author, metadata, upload_state,
                       upload_note, converted_path, converted_sha256, converted_size,
                       created_at, updated_at
                   ) VALUES (?, ?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?,
                             ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, ?)""",
                (*values, now, now),
            )
            outcome = "added"
            report["books_added"] += 1
        conn.commit()
        if scanner.settings.delete_originals and direct:
            _delete_direct_original(
                scanner, conn, path, actual_file_path, digest, int(blob["raw_size"]), report,
            )
        return outcome


def _archive_cache_key(scanner) -> str:
    settings = scanner.settings
    return json.dumps(
        {
            "version": CACHE_VERSION,
            "max_archive_depth": settings.max_archive_depth,
            "max_extract_bytes": settings.max_extract_bytes,
            "max_extract_files": settings.max_extract_files,
            "max_archive_entries": settings.max_archive_entries,
        },
        sort_keys=True,
    )


def _load_archive_cache(
    conn: sqlite3.Connection, archive_key: str, archive_sha: str, cache_key: str
) -> dict | None:
    row = conn.execute(
        "SELECT * FROM archive_cache WHERE archive_path=?", (archive_key,)
    ).fetchone()
    if row is None:
        return None
    if row["archive_sha256"] != archive_sha or row["cache_key"] != cache_key:
        return None
    try:
        cached_report = json.loads(row["report_json"])
        entries = json.loads(row["entries_json"])
    except (TypeError, json.JSONDecodeError):
        return None
    if not isinstance(entries, list):
        return None
    for entry in entries:
        if not isinstance(entry, dict) or not entry.get("file_key"):
            return None
        book = conn.execute(
            "SELECT sha256 FROM books WHERE file_path=?", (entry["file_key"],)
        ).fetchone()
        if book is None or not blob_exists(conn, book["sha256"]):
            return None
    return {"report": cached_report, "entries": entries}


def _save_archive_cache(
    conn: sqlite3.Connection,
    archive_key: str,
    archive_sha: str,
    cache_key: str,
    ctx: _ArchiveContext,
    entries: list[dict],
) -> None:
    report_part = {
        "archives": ctx.archives,
        "skipped": ctx.skipped,
        "warnings": ctx.warnings,
    }
    conn.execute(
        """INSERT OR REPLACE INTO archive_cache
           (archive_path, archive_sha256, cache_key, report_json, entries_json, updated_at)
           VALUES (?, ?, ?, ?, ?, ?)""",
        (
            archive_key, archive_sha, cache_key,
            json.dumps(report_part, ensure_ascii=False),
            json.dumps(entries, ensure_ascii=False),
            utcnow_iso(),
        ),
    )


def _delete_archive_original(
    scanner,
    conn: sqlite3.Connection,
    archive_path: Path,
    entries: list[dict],
    report: dict,
    *,
    all_ok: bool,
) -> None:
    if not scanner.settings.delete_originals or not all_ok or not entries:
        return
    for entry in entries:
        row = conn.execute(
            "SELECT sha256 FROM books WHERE file_path=?", (entry["file_key"],)
        ).fetchone()
        if row is None or not row["sha256"] or not blob_exists(conn, row["sha256"]):
            return
    try:
        size = archive_path.stat().st_size
    except OSError:
        size = 0
    roots = list(getattr(scanner, "_scan_roots", []) or [])
    ok, error = delete_original(archive_path, roots, scanner.settings.data_dir)
    record_deletion(report, path=archive_path, size=size, ok=ok, error=error)


def process_archive(scanner, archive_path: Path, folder_id: int | None, report: dict) -> None:
    archive_path = Path(archive_path).resolve()
    archive_key = str(archive_path)
    sha = sha256_file(archive_path)
    cache_key = _archive_cache_key(scanner)

    with scanner.db.connect() as conn:
        cached = _load_archive_cache(conn, archive_key, sha, cache_key)
        if cached is not None:
            for entry in cached["entries"]:
                conn.execute(
                    "UPDATE books SET folder_id=? WHERE file_path=?",
                    (folder_id, entry["file_key"]),
                )
            conn.commit()
            if scanner.settings.delete_originals:
                _delete_archive_original(
                    scanner, conn, archive_path, cached["entries"], report, all_ok=True
                )
    if cached is not None:
        part = cached["report"]
        report["archives"].extend(part.get("archives", []))
        report["skipped"].extend(part.get("skipped", []))
        report["warnings"].extend(part.get("warnings", []))
        report["books_from_archives"] += len(cached["entries"])
        report["archive_cache_hits"] = int(report.get("archive_cache_hits") or 0) + 1
        return

    scan_tmp = scanner.settings.tmp_dir / "scan"
    temp_root = scan_tmp / f"archive-{sha[:12]}-{uuid.uuid4().hex[:8]}"
    temp_root.mkdir(parents=True, exist_ok=True)
    ctx = _ArchiveContext()
    try:
        try:
            scanner._extract_tree(
                archive_path,
                out_base=temp_root,
                dest=temp_root,
                depth=1,
                chain=[],
                top_source=archive_path,
                ctx=ctx,
            )
        except Exception as exc:
            logger.exception("archive processing failed for %s", archive_path)
            ctx.top_ok = False
            ctx.archives.append(
                {
                    "path": archive_key, "member": None,
                    "kind": archive_kind(archive_path), "depth": 1,
                    "status": "failed", "reason": "extract_failed", "message": str(exc),
                }
            )
            report["errors"].append({"path": archive_key, "error": str(exc)})
        report["archives"].extend(ctx.archives)
        report["skipped"].extend(ctx.skipped)
        report["warnings"].extend(ctx.warnings)
        if not ctx.top_ok:
            return
        entries: list[dict] = []
        all_ok = not ctx.skipped
        for entry in ctx.entries:
            rel = PurePosixPath(entry["rel"])
            book_path = temp_root.joinpath(*rel.parts)
            if not book_path.is_file():
                all_ok = False
                report["skipped"].append(
                    {"path": archive_key, "member": entry["rel"], "reason": "extracted_file_missing"}
                )
                continue
            file_key = f"{archive_key}!/{entry['rel']}"
            try:
                outcome = import_book(
                    scanner,
                    book_path,
                    folder_id=folder_id,
                    source_path=archive_path,
                    source_archive=archive_key,
                    archive_chain=list(entry.get("chain") or []),
                    report=report,
                    file_key=file_key,
                )
                if outcome in ("added", "updated", "unchanged"):
                    report["books_from_archives"] += 1
                    entries.append(
                        {
                            "file_key": file_key,
                            "rel": entry["rel"],
                            "chain": list(entry.get("chain") or []),
                            "format": entry.get("format"),
                        }
                    )
                else:
                    all_ok = False
            except Exception as exc:
                all_ok = False
                logger.exception("import failed for extracted book %s", book_path)
                report["errors"].append({"path": str(book_path), "error": str(exc)})
        keep = {e["file_key"] for e in entries}
        with scanner.db.connect() as conn:
            rows = conn.execute(
                "SELECT id, file_path FROM books WHERE source_archive=?", (archive_key,)
            ).fetchall()
            stale = [int(r["id"]) for r in rows if r["file_path"] not in keep]
            for sid in stale:
                conn.execute("DELETE FROM books WHERE id=?", (sid,))
            report["books_removed"] += len(stale)
            _save_archive_cache(conn, archive_key, sha, cache_key, ctx, entries)
            conn.commit()
            _delete_archive_original(
                scanner, conn, archive_path, entries, report,
                all_ok=all_ok and len(entries) == len(ctx.entries),
            )
    finally:
        shutil.rmtree(temp_root, ignore_errors=True)
        try:
            scan_tmp.rmdir()
            scanner.settings.tmp_dir.rmdir()
        except OSError:
            pass
