from __future__ import annotations

"""Parallel book preparation + batched SQLite writes for fast library scans."""

import hashlib
import json
import logging
import os
import shutil
import time
import uuid
from concurrent.futures import FIRST_COMPLETED, ProcessPoolExecutor, wait
from pathlib import Path

from .config import Settings
from .db import Database, row_to_dict, utcnow_iso
from .dedupe import normalize_author, normalize_title
from .metadata import (
    BookMeta,
    decode_text_bytes,
    extract_metadata,
    parse_filename,
    sha256_file,
    sniff_image_ext,
)
from .originals import delete_original, record_deletion, verify_book_committed
from .prepare import finalize_meta
from .storage import TEXT_CODEC_FORMATS, blob_exists, compress_blob, put_blob, put_blob_payload
from .taxonomy import Taxonomy

logger = logging.getLogger(__name__)

COVER_MIME = {
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "png": "image/png",
    "gif": "image/gif",
    "webp": "image/webp",
}
_MAX_COVER_BYTES = 12 * 1024 * 1024
_BATCH_BOOKS = 60
_BATCH_BYTES = 64 * 1024 * 1024

_W_TAXONOMY: Taxonomy | None = None
_W_TMP_DIR: Path | None = None
_W_ZSTD_LEVEL = 4
_W_CACHE_DIR: Path | None = None


def _init_worker(taxonomy_path: str, tmp_dir: str, zstd_level: int) -> None:
    global _W_TAXONOMY, _W_TMP_DIR, _W_ZSTD_LEVEL
    _W_TAXONOMY = Taxonomy.load(Path(taxonomy_path))
    global _W_CACHE_DIR
    _W_TMP_DIR = Path(tmp_dir)
    _W_TMP_DIR.mkdir(parents=True, exist_ok=True)
    _W_CACHE_DIR = _W_TMP_DIR / "cache"
    _W_CACHE_DIR.mkdir(parents=True, exist_ok=True)
    _W_ZSTD_LEVEL = int(zstd_level)


def _cache_file(digest: str) -> Path | None:
    if _W_CACHE_DIR is None:
        return None
    return _W_CACHE_DIR / f"{digest}.json"


def _read_cache(digest: str) -> dict | None:
    path = _cache_file(digest)
    if path is None or not path.is_file():
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None
    return data if isinstance(data, dict) and data.get("title") is not None else None


def _write_cache(digest: str, payload: dict) -> None:
    path = _cache_file(digest)
    if path is None:
        return
    try:
        tmp = path.with_suffix(f".{os.getpid()}.tmp")
        tmp.write_text(json.dumps(payload, ensure_ascii=False, default=str), encoding="utf-8")
        tmp.replace(path)
    except OSError:
        pass


def _claim_content(digest: str) -> tuple[str, dict | None]:
    """Return ("hit", cached) for duplicate content, or ("owner", None) to process."""
    cached = _read_cache(digest)
    if cached is not None:
        return "hit", cached
    cache_dir = _W_CACHE_DIR
    if cache_dir is None:
        return "owner", None
    lock = cache_dir / f"{digest}.lock"
    try:
        fd = os.open(str(lock), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        os.close(fd)
        return "owner", None
    except FileExistsError:
        mode, cached = _wait_for_cache(digest, lock)
        return mode, cached
    except OSError:
        return "owner", None


def _wait_for_cache(digest: str, lock: Path) -> tuple[str, dict | None]:
    deadline = time.time() + 20.0
    while time.time() < deadline:
        time.sleep(0.05)
        cached = _read_cache(digest)
        if cached is not None:
            return "hit", cached
        try:
            if lock.exists() and time.time() - lock.stat().st_mtime > 25.0:
                break
        except OSError:
            pass
    return "owner", None


def _prepare_duplicate(task: dict, digest: str, cached: dict, taxonomy: Taxonomy, stat) -> dict:
    path = Path(task["path"])
    fmt = task["fmt"]
    logical = task["logical_path"]
    fname = parse_filename(path, taxonomy.status_keywords, taxonomy.known_terms)
    meta_dict = dict(cached.get("metadata") or {})
    meta_dict["filename_tags"] = fname["tags"]
    meta_dict["filename_status"] = fname["status"]
    head_status = cached.get("head_status") or ""
    meta_dict["status_hints"] = ([head_status] if head_status else []) + list(fname["tags"])
    head_title = str(meta_dict.get("head_title") or "")
    head_author = str(meta_dict.get("head_author") or "")
    head_intro = str(meta_dict.get("head_intro") or "")
    meta = BookMeta(
        title=head_title or fname["title"] or path.stem,
        author=head_author or fname["author"] or "",
        intro=head_intro,
        status=fname["status"],
        tags=list(fname["tags"]),
        word_count=int(cached.get("word_count") or 0),
        text_fingerprint=cached.get("text_fingerprint"),
        metadata=meta_dict,
    )
    final = finalize_meta(
        taxonomy,
        meta,
        path_value=logical,
        fallback_path=path,
        fmt=fmt,
        archive_chain=list(task.get("archive_chain") or []),
        digest=digest,
    )
    cover = final.pop("cover", None)
    return {
        "ok": True,
        "path": str(path),
        "file_key": logical,
        "fmt": fmt,
        "folder_id": task.get("folder_id"),
        "source_path": task.get("source_path") or str(path),
        "source_archive": task.get("source_archive"),
        "archive_chain": list(task.get("archive_chain") or []),
        "digest": digest,
        "codec": cached.get("codec") or "zstd",
        "raw_size": int(cached.get("raw_size") or stat.st_size),
        "stored_size": int(cached.get("stored_size") or 0),
        "payload_path": None,
        "reused": True,
        "original_ext": "".join(path.suffixes).lower(),
        "mtime": float(stat.st_mtime),
        "cover": cover,
        "warning": None,
        **final,
    }


def _prepare_task(task: dict) -> dict:
    """Runs in a worker process: read, hash, metadata, classify, cover, compress."""
    path = Path(task["path"])
    fmt = task["fmt"]
    logical = task["logical_path"]
    warning = None
    payload_path = None
    try:
        stat = path.stat()
        taxonomy = _W_TAXONOMY
        if taxonomy is None:
            raise RuntimeError("worker taxonomy not initialized")
        raw_data: bytes | None = None
        text: str | None = None
        cache_state = "none"
        cache_owner = False
        if fmt == "txt":
            raw_data = path.read_bytes()
            digest = hashlib.sha256(raw_data).hexdigest()
            cache_state, cached = _claim_content(digest)
            if cache_state == "hit" and cached is not None:
                return _prepare_duplicate(task, digest, cached, taxonomy, stat)
            cache_owner = cache_state == "owner"
            text = decode_text_bytes(raw_data)
        else:
            digest = sha256_file(path)
        try:
            meta = extract_metadata(
                path,
                fmt,
                status_keywords=taxonomy.status_keywords,
                known_terms=taxonomy.known_terms,
                raw_data=raw_data,
                text=text,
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
            warning = {"path": str(path), "reason": "metadata_error", "message": str(exc)}
        final = finalize_meta(
            taxonomy,
            meta,
            path_value=logical,
            fallback_path=path,
            fmt=fmt,
            archive_chain=list(task.get("archive_chain") or []),
            digest=digest,
        )
        cover = final.pop("cover", None)
        codec = "store"
        stored_size = int(stat.st_size)
        if fmt in TEXT_CODEC_FORMATS:
            if raw_data is None:
                raw_data = path.read_bytes()
            codec, payload = compress_blob(raw_data, fmt, zstd_level=_W_ZSTD_LEVEL)
            stored_size = len(payload)
            if codec != "store":
                tmp_root = _W_TMP_DIR or Path(task["tmp_dir"])
                tmp_root.mkdir(parents=True, exist_ok=True)
                target = tmp_root / f"blob-{uuid.uuid4().hex}.part"
                target.write_bytes(payload)
                payload_path = str(target)
            raw_data = None
        if fmt == "txt" and cache_owner:
            base_meta = dict(meta.metadata or {})
            _write_cache(
                digest,
                {
                    "title": meta.title,
                    "author": meta.author,
                    "intro": meta.intro,
                    "word_count": int(meta.word_count or 0),
                    "text_fingerprint": meta.text_fingerprint,
                    "status": meta.status,
                    "head_status": base_meta.get("head_status") or "",
                    "metadata": base_meta,
                    "codec": codec,
                    "raw_size": int(stat.st_size),
                    "stored_size": int(stored_size),
                },
            )
        return {
            "ok": True,
            "path": str(path),
            "file_key": logical,
            "fmt": fmt,
            "folder_id": task.get("folder_id"),
            "source_path": task.get("source_path") or str(path),
            "source_archive": task.get("source_archive"),
            "archive_chain": list(task.get("archive_chain") or []),
            "digest": digest,
            "codec": codec,
            "raw_size": int(stat.st_size),
            "stored_size": int(stored_size),
            "payload_path": payload_path,
            "original_ext": "".join(path.suffixes).lower(),
            "mtime": float(stat.st_mtime),
            "cover": cover,
            "warning": warning,
            **final,
        }
    except Exception as exc:  # keep scanning on per-file failures
        logger.exception("fast scan prepare failed for %s", path)
        if payload_path:
            try:
                Path(payload_path).unlink(missing_ok=True)
            except OSError:
                pass
        return {"ok": False, "path": str(path), "file_key": logical, "error": str(exc)}


def _store_cover(conn, data: bytes | None) -> tuple[str | None, str | None]:
    if not data or len(data) > _MAX_COVER_BYTES:
        return None, None
    ext = sniff_image_ext(data)
    if not ext:
        return None, None
    blob = put_blob(conn, data, "cover")
    return blob["hash"], COVER_MIME.get(ext, "application/octet-stream")


def _delete_direct(scanner, conn, item: dict, report: dict) -> None:
    if not scanner.settings.delete_originals:
        return
    file_key = item["file_key"]
    digest = item["digest"]
    if not verify_book_committed(conn, file_key, digest):
        report.setdefault("delete_errors", []).append(
            {"path": item["path"], "error": "commit_verification_failed"}
        )
        return
    roots = list(getattr(scanner, "_scan_roots", []) or [])
    ok, error = delete_original(Path(item["path"]), roots, scanner.settings.data_dir)
    record_deletion(
        report, path=item["path"], size=item.get("raw_size", 0), ok=ok, error=error
    )


def _write_batch(scanner, items: list[dict], report: dict, existing_rows: dict) -> None:
    from . import ingest

    if not items:
        return
    to_delete: list[dict] = []
    temp_paths: list[Path] = []
    now = utcnow_iso()
    with scanner.db.connect() as conn:
        for item in items:
            if item.get("payload_path"):
                temp_paths.append(Path(item["payload_path"]))
            existing = existing_rows.get(item["file_key"])
            fmt = item["fmt"]
            digest = item["digest"]
            raw_size = int(item.get("raw_size") or 0)
            locks = {}
            if existing:
                locks["category_locked"] = bool(existing.get("category_locked"))
                locks["status_locked"] = bool(existing.get("status_locked"))
            same_content = bool(
                existing
                and existing.get("sha256") == digest
                and blob_exists(conn, digest)
                and int(existing.get("file_size") or 0) == raw_size
            )
            if same_content:
                upload_state, upload_note, conv_sha, conv_size = ingest.refresh_upload_state(
                    scanner, conn, fmt, existing, allow_previous_conversion=True
                )
                conn.execute(
                    """UPDATE books SET folder_id=?, source_path=?, source_archive=?, archive_chain=?,
                           file_size=?, file_mtime=?, upload_state=?, upload_note=?, converted_path=NULL,
                           converted_sha256=?, converted_size=?, updated_at=? WHERE id=?""",
                    (
                        item.get("folder_id"), item.get("source_path"), item.get("source_archive"),
                        "[]", raw_size, float(item.get("mtime") or 0), upload_state, upload_note,
                        conv_sha, conv_size, now, existing["id"],
                    ),
                )
                report["books_unchanged"] += 1
                to_delete.append(item)
                continue

            if not blob_exists(conn, digest):
                if item["codec"] == "store":
                    payload = Path(item["path"]).read_bytes()
                    if len(payload) != raw_size:
                        raise IOError(f"source size changed during scan: {item['path']}")
                    put_blob_payload(conn, digest, "store", raw_size, payload)
                elif item.get("payload_path"):
                    payload = Path(item["payload_path"]).read_bytes()
                    put_blob_payload(conn, digest, item["codec"], raw_size, payload)
                else:
                    # Duplicate content reused from another worker whose blob
                    # has not been committed yet: compress from source here.
                    payload = Path(item["path"]).read_bytes()
                    codec2, payload = compress_blob(
                        payload, item.get("fmt") or "", zstd_level=scanner.settings.zstd_level
                    )
                    put_blob_payload(conn, digest, codec2, raw_size, payload)
                payload = None
            cover_hash, cover_mime = _store_cover(conn, item.get("cover"))
            category = item["category"]
            category_source = item["category_source"]
            status = item["status"]
            status_source = item["status_source"]
            if locks.get("category_locked") and existing:
                category = existing["category"]
                category_source = existing.get("category_source") or "manual"
            if locks.get("status_locked") and existing:
                status = existing["status"]
                status_source = existing.get("status_source") or "manual"
            upload_state, upload_note, conv_sha, conv_size = ingest.refresh_upload_state(
                scanner, conn, fmt, existing, allow_previous_conversion=False
            )
            metadata_json = _json_dumps(item["metadata"])
            norm_title = normalize_title(item["title"])
            norm_author = normalize_author(item["author"])
            values = (
                item.get("folder_id"), item["title"], item.get("author") or "",
                item.get("intro") or "", cover_mime, cover_hash, int(item.get("word_count") or 0),
                status, int(locks.get("status_locked") or 0), status_source,
                category, int(locks.get("category_locked") or 0), category_source,
                _json_dumps(item.get("tags") or []), fmt, item.get("original_ext") or "",
                item["file_key"], item.get("source_path"), item.get("source_archive"),
                _json_dumps(item.get("archive_chain") or []), raw_size,
                float(item.get("mtime") or 0), digest, item.get("text_fingerprint"),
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
                existing_rows[item["file_key"]] = {
                    "id": None,
                    "sha256": digest,
                    "file_size": raw_size,
                    "file_mtime": float(item.get("mtime") or 0),
                    "category_locked": 0,
                    "status_locked": 0,
                }
                report["books_added"] += 1
            to_delete.append(item)
        conn.commit()
        for item in to_delete:
            _delete_direct(scanner, conn, item, report)
    for tmp in temp_paths:
        try:
            tmp.unlink(missing_ok=True)
        except OSError:
            pass


def _json_dumps(value) -> str:
    import json

    return json.dumps(value, ensure_ascii=False, default=str)


def scan_books_parallel(
    scanner,
    candidates: list[tuple[Path, str, int]],
    report: dict,
    *,
    on_processed,
) -> None:
    """Scan direct book files using a bounded process pool and batched commits."""
    settings: Settings = scanner.settings
    db: Database = scanner.db
    if not candidates:
        return
    from .scanner import detect_book_format
    with db.connect() as conn:
        existing_rows = {
            row["file_path"]: row_to_dict(row)
            for row in conn.execute("SELECT * FROM books")
        }
        blob_hashes = {str(r[0]) for r in conn.execute("SELECT hash FROM blobs")}

    unchanged_fast: list[dict] = []
    tasks: list[dict] = []
    tmp_root = settings.tmp_dir / "scan" / "parallel"
    tmp_root.mkdir(parents=True, exist_ok=True)
    shutil.rmtree(tmp_root / "cache", ignore_errors=True)
    for path, _kind, folder_id in candidates:
        logical = str(Path(path).resolve())
        try:
            stat = path.stat()
        except OSError as exc:
            report["errors"].append({"path": str(path), "error": f"stat_failed: {exc}"})
            on_processed(str(path))
            continue
        existing = existing_rows.get(logical)
        if (
            existing
            and existing.get("sha256") in blob_hashes
            and int(existing.get("file_size") or 0) == stat.st_size
            and abs(float(existing.get("file_mtime") or 0) - stat.st_mtime) < 1e-6
        ):
            unchanged_fast.append(
                {
                    "path": str(path),
                    "file_key": logical,
                    "folder_id": folder_id,
                    "source_path": str(path),
                    "source_archive": None,
                    "archive_chain": [],
                    "digest": existing["sha256"],
                    "raw_size": stat.st_size,
                    "mtime": stat.st_mtime,
                    "existing": existing,
                }
            )
            continue
        fmt = detect_book_format(path)
        if not fmt:
            on_processed(str(path))
            continue
        tasks.append(
            {
                "path": str(path),
                "logical_path": logical,
                "fmt": fmt,
                "folder_id": folder_id,
                "source_path": str(path),
                "source_archive": None,
                "archive_chain": [],
                "tmp_dir": str(tmp_root),
            }
        )

    def flush_unchanged(batch_items: list[dict]) -> None:
        if not batch_items:
            return
        from . import ingest

        now = utcnow_iso()
        with db.connect() as conn:
            for item in batch_items:
                existing = item["existing"]
                fmt = Path(item["path"]).suffix.lower().lstrip(".")
                upload_state, upload_note, conv_sha, conv_size = ingest.refresh_upload_state(
                    scanner, conn, fmt, existing, allow_previous_conversion=True
                )
                conn.execute(
                    """UPDATE books SET folder_id=?, source_path=?, source_archive=?, archive_chain=?,
                           upload_state=?, upload_note=?, converted_path=NULL, converted_sha256=?,
                           converted_size=?, updated_at=? WHERE id=?""",
                    (
                        item.get("folder_id"), item.get("source_path"), None, "[]",
                        upload_state, upload_note, conv_sha, conv_size, now, existing["id"],
                    ),
                )
                report["books_unchanged"] += 1
            conn.commit()
            for item in batch_items:
                _delete_direct(scanner, conn, item, report)
        for item in batch_items:
            on_processed(item["path"])

    def flush_batch(buffer: list[dict]) -> None:
        if not buffer:
            return
        batch = buffer[:]
        buffer.clear()
        try:
            _write_batch(scanner, batch, report, existing_rows)
        except Exception as exc:
            logger.exception("batch write failed for %d books", len(batch))
            for item in batch:
                report["errors"].append({"path": item.get("path") or item.get("file_key"), "error": str(exc)})
                if item.get("payload_path"):
                    try:
                        Path(item["payload_path"]).unlink(missing_ok=True)
                    except OSError:
                        pass

    for start in range(0, len(unchanged_fast), 500):
        flush_unchanged(unchanged_fast[start:start + 500])
    unchanged_fast.clear()
    workers = max(1, min(int(settings.scan_workers or 1), len(tasks))) if tasks else 0
    if tasks and workers > 1:
        batch: list[dict] = []
        batch_bytes = 0
        pending = set()
        iterator = iter(tasks)
        window = max(workers * 2, 4)
        with ProcessPoolExecutor(
            max_workers=workers,
            initializer=_init_worker,
            initargs=(str(settings.taxonomy_path), str(tmp_root), int(settings.zstd_level)),
        ) as executor:
            def fill():
                while len(pending) < window:
                    try:
                        task = next(iterator)
                    except StopIteration:
                        return
                    pending.add(executor.submit(_prepare_task, task))

            fill()
            while pending:
                done, _ = wait(pending, return_when=FIRST_COMPLETED)
                for fut in done:
                    pending.discard(fut)
                    try:
                        result = fut.result()
                    except Exception as exc:
                        logger.exception("worker future failed")
                        result = {"ok": False, "path": "?", "error": str(exc)}
                    if not result.get("ok"):
                        report["errors"].append(
                            {"path": result.get("path") or "", "error": result.get("error") or "worker_failed"}
                        )
                    else:
                        if result.get("warning"):
                            report["warnings"].append(result["warning"])
                        batch.append(result)
                        batch_bytes += int(result.get("stored_size") or 0) + len(result.get("cover") or b"")
                    on_processed(result.get("path") or "")
                    if len(batch) >= _BATCH_BOOKS or batch_bytes >= _BATCH_BYTES:
                        flush_batch(batch)
                        batch_bytes = 0
                fill()
            flush_batch(batch)
    elif tasks:
        _init_worker(str(settings.taxonomy_path), str(tmp_root), int(settings.zstd_level))
        for task in tasks:
            result = _prepare_task(task)
            if not result.get("ok"):
                report["errors"].append(
                    {"path": result.get("path") or "", "error": result.get("error") or "failed"}
                )
            else:
                if result.get("warning"):
                    report["warnings"].append(result["warning"])
                buffer = [result]
                _write_batch(scanner, buffer, report, existing_rows)
            on_processed(result.get("path") or "")
    try:
        tmp_root.rmdir()
    except OSError:
        pass
