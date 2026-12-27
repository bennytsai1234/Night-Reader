from __future__ import annotations

import json
import logging
import os
import shutil
import sqlite3
import threading
import time
import traceback
import uuid
from pathlib import Path, PurePosixPath
from typing import Callable

from .ai import classify_with_ai
from .archives import (
    ArchiveError,
    ArchiveLimitError,
    ArchiveToolMissingError,
    EncryptedArchiveError,
    archive_kind,
    extract_archive,
    is_zip_comic,
)
from .config import (
    CONVERTIBLE_FORMATS,
    DIRECT_UPLOAD_FORMATS,
    Settings,
    find_calibre_convert,
)
from .db import Database, row_to_dict, utcnow_iso
from .enrich import enrich_library
from .dedupe import (
    normalize_author,
    normalize_title,
    recompute_duplicates,
)
from .metadata import (
    BookMeta,
    extract_metadata,
    parse_filename,
    sha256_file,
    sniff_image_ext,
)
from .storage import gc_orphan_blobs, library_stats
from .taxonomy import UNCLASSIFIED, Taxonomy

logger = logging.getLogger(__name__)

BOOK_FORMAT_BY_EXT = {
    ".txt": "txt",
    ".epub": "epub",
    ".cbz": "cbz",
    ".mobi": "mobi",
    ".azw3": "azw3",
    ".azw": "azw",
    ".docx": "docx",
    ".fb2": "fb2",
    ".pdf": "pdf",
}

COVER_MIME = {
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "png": "image/png",
    "gif": "image/gif",
    "webp": "image/webp",
}

CACHE_VERSION = 1
_MAX_COVER_BYTES = 12 * 1024 * 1024


def detect_book_format(path: Path) -> str | None:
    suffix = path.suffix.lower()
    if suffix == ".zip":
        try:
            return "cbz" if is_zip_comic(path) else None
        except Exception:
            return None
    return BOOK_FORMAT_BY_EXT.get(suffix)


def is_within(path: Path, root: Path) -> bool:
    try:
        resolved = path.resolve()
        root_resolved = root.resolve()
        return os.path.commonpath([str(resolved), str(root_resolved)]) == str(root_resolved)
    except (OSError, ValueError):
        return False


def _dedupe_tags(tags: list[str], limit: int = 24) -> list[str]:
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


class Scanner:
    """Recursively scans configured folders and imports books into SQLite."""

    def __init__(
        self,
        db: Database,
        settings: Settings,
        taxonomy: Taxonomy,
        progress_cb: Callable[[dict], None] | None = None,
        ai_transport=None,
    ) -> None:
        self.db = db
        self.settings = settings
        self.taxonomy = taxonomy
        self.progress_cb = progress_cb
        self.ai_transport = ai_transport
        settings.ensure_dirs()
        self._data_dir = settings.data_dir.resolve()
        self._scan_roots: list[Path] = []
        self._run_started: float | None = None

    # ------------------------------------------------------------------
    # Scan orchestration
    # ------------------------------------------------------------------
    def run(self, scan_id: int, folder_ids: list[int] | None = None) -> dict:
        started = time.time()
        self._run_started = started
        report: dict = {
            "scan_id": scan_id,
            "started_at": utcnow_iso(),
            "finished_at": None,
            "duration_seconds": 0.0,
            "folders": [],
            "files_scanned": 0,
            "books_added": 0,
            "books_updated": 0,
            "books_unchanged": 0,
            "books_from_archives": 0,
            "archives": [],
            "skipped": [],
            "errors": [],
            "warnings": [],
            "books_removed": 0,
            "archive_cache_hits": 0,
            "ai_used": 0,
            "deleted_files": 0,
            "deleted_bytes": 0,
            "delete_errors": [],
            "delete_originals": bool(self.settings.delete_originals),
            "covers_generated": 0,
            "categories_filled": 0,
        }
        with self.db.connect() as conn:
            folders = [row_to_dict(r) for r in conn.execute("SELECT * FROM folders ORDER BY id")]
        if folder_ids:
            wanted = set(int(x) for x in folder_ids)
            folders = [f for f in folders if int(f["id"]) in wanted]
        self._scan_roots = [Path(f["path"]).resolve() for f in folders]

        candidates: list[tuple[Path, str, int]] = []
        self._emit({"phase": "preparing", "processed": 0, "total": 0, "current": ""})
        for folder in folders:
            root = Path(folder["path"])
            report["folders"].append(str(root))
            if not root.is_dir():
                report["errors"].append({"path": str(root), "error": "folder_missing"})
                continue
            self._collect_candidates(root, folder, candidates)
        report["files_scanned"] = len(candidates)
        total = len(candidates)
        book_candidates = [c for c in candidates if c[1] == "book"]
        archive_candidates = [c for c in candidates if c[1] == "archive"]
        processed = 0
        self._emit({"phase": "scanning", "processed": 0, "total": total, "current": ""})

        def on_book_processed(path_str: str) -> None:
            nonlocal processed
            processed += 1
            self._emit({"phase": "scanning", "processed": processed, "total": total, "current": path_str})

        use_parallel = (
            len(book_candidates) >= 4
            and int(self.settings.scan_workers or 1) > 1
            and not self.settings.ai_configured()
            and self.ai_transport is None
        )
        if use_parallel:
            from .parallel_scan import scan_books_parallel

            scan_books_parallel(self, book_candidates, report, on_processed=on_book_processed)
        else:
            from . import ingest

            for path, _kind, folder_id in book_candidates:
                self._emit(
                    {"phase": "scanning", "processed": processed, "total": total, "current": str(path)}
                )
                try:
                    ingest.import_book(
                        self,
                        path,
                        folder_id=folder_id,
                        source_path=path,
                        source_archive=None,
                        archive_chain=[],
                        report=report,
                        file_key=str(path.resolve()),
                    )
                except Exception as exc:  # keep scanning on per-file failures
                    logger.exception("scan failed for %s", path)
                    report["errors"].append({"path": str(path), "error": str(exc)})
                on_book_processed(str(path))

        for path, _kind, folder_id in archive_candidates:
            self._emit(
                {"phase": "scanning", "processed": processed, "total": total, "current": str(path)}
            )
            try:
                from . import ingest

                ingest.process_archive(self, path, folder_id, report)
            except Exception as exc:
                logger.exception("scan failed for %s", path)
                report["errors"].append({"path": str(path), "error": str(exc)})
            on_book_processed(str(path))

        self._emit(
            {"phase": "enriching", "processed": total, "total": total, "current": "整理封面与分类…"}
        )

        def enrich_progress(update: dict) -> None:
            self._emit(
                {
                    "phase": "enriching",
                    "processed": total,
                    "total": total,
                    "current": f"整理封面与分类 {update.get('processed', 0)}/{update.get('total', 0)}",
                    "enrich_processed": update.get("processed", 0),
                    "enrich_total": update.get("total", 0),
                }
            )

        try:
            enrich_stats = enrich_library(
                self.db, self.taxonomy, self.settings, progress_cb=enrich_progress
            )
        except Exception:
            logger.exception("enrichment failed")
            enrich_stats = {}
        report["covers_generated"] = int(enrich_stats.get("covers_generated") or 0)
        report["categories_filled"] = int(enrich_stats.get("categories_filled") or 0)
        report["enrich"] = enrich_stats

        if self.settings.auto_dedupe:
            self._emit({"phase": "deduplicating", "processed": 0, "total": 0, "current": "自动清理重复…"})

            def auto_dedupe_progress(update: dict) -> None:
                self._emit(
                    {
                        "phase": "deduplicating",
                        "processed": int(update.get("processed") or 0),
                        "total": int(update.get("total") or 0),
                        "current": "自动清理重复",
                    }
                )

            try:
                from .auto_dedupe import run_auto_dedupe

                report["auto_dedupe"] = run_auto_dedupe(
                    self.db, self.settings, dry_run=False, progress_cb=auto_dedupe_progress
                )
            except Exception as exc:
                logger.exception("auto dedupe failed")
                report["auto_dedupe_error"] = str(exc)

        self._emit({"phase": "deduplicating", "processed": total, "total": total, "current": ""})
        with self.db.connect() as conn:
            dup_summary = recompute_duplicates(conn)
            conn.execute(
                "UPDATE folders SET last_scanned_at=? WHERE id IN (%s)"
                % ",".join("?" for _ in folders),
                [utcnow_iso()] + [f["id"] for f in folders],
            ) if folders else None
            total_books = conn.execute("SELECT COUNT(*) FROM books").fetchone()[0]
            by_format = {
                row[0]: row[1]
                for row in conn.execute(
                    "SELECT format, COUNT(*) FROM books GROUP BY format ORDER BY format"
                )
            }
            gc_orphan_blobs(conn)
            conn.commit()
            storage_summary = library_stats(conn, self.db.path)
        report["duplicate_groups"] = dup_summary["duplicate_groups"]
        report["storage"] = {
            "blob_count": storage_summary.get("blobs"),
            "raw_bytes": storage_summary.get("raw_bytes"),
            "stored_bytes": storage_summary.get("stored_bytes"),
            "saved_bytes": storage_summary.get("saved_bytes"),
            "savings_percent": storage_summary.get("savings_percent"),
            "compression_ratio": storage_summary.get("compression_ratio"),
        }
        try:
            import shutil as _shutil

            _shutil.rmtree(self.settings.tmp_dir / "scan", ignore_errors=True)
            self.settings.tmp_dir.rmdir()
        except OSError:
            pass
        report["duplicate_books"] = dup_summary["duplicate_books"]
        report["total_books"] = int(total_books)
        report["by_format"] = by_format
        report["finished_at"] = utcnow_iso()
        report["duration_seconds"] = round(time.time() - started, 3)
        self._emit({"phase": "done", "processed": total, "total": total, "current": ""})
        return report

    def _emit(self, update: dict) -> None:
        if not self.progress_cb:
            return
        payload = dict(update)
        try:
            processed = payload.get("processed")
            total = payload.get("total")
            if isinstance(processed, (int, float)) and isinstance(total, (int, float)):
                payload["percent"] = round(processed * 100.0 / total, 1) if total else 0.0
                if self._run_started is not None:
                    elapsed = max(time.time() - self._run_started, 0.001)
                    payload["elapsed_seconds"] = round(elapsed, 1)
                    if processed > 0:
                        speed = processed / elapsed
                        payload["speed"] = round(speed, 2)
                        payload["eta_seconds"] = round(max(total - processed, 0) / speed, 1)
            self.progress_cb(payload)
        except Exception:
            logger.debug("progress callback failed", exc_info=True)


    def _collect_candidates(self, root: Path, folder: dict, out: list[tuple[Path, str, int]]) -> None:
        for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
            current = Path(dirpath)
            kept_dirs = []
            for name in sorted(dirnames):
                if name.startswith(".") or name == "__MACOSX":
                    continue
                child = current / name
                if is_within(child, self._data_dir):
                    continue
                kept_dirs.append(name)
            dirnames[:] = kept_dirs
            for name in sorted(filenames):
                if name.startswith(".") or name in {"Thumbs.db", "desktop.ini"}:
                    continue
                path = current / name
                try:
                    if not path.is_file():
                        continue
                except OSError:
                    continue
                if is_within(path, self._data_dir):
                    continue
                kind = archive_kind(path)
                if kind:
                    if kind == "zip" and is_zip_comic(path):
                        out.append((path.resolve(), "book", int(folder["id"])))
                    else:
                        out.append((path.resolve(), "archive", int(folder["id"])))
                    continue
                if path.suffix.lower() in BOOK_FORMAT_BY_EXT:
                    fmt = detect_book_format(path)
                    if fmt:
                        out.append((path.resolve(), "book", int(folder["id"])))

    # ------------------------------------------------------------------
    # Single book import
    # ------------------------------------------------------------------
    def _extract_tree(
        self,
        archive_path: Path,
        *,
        out_base: Path,
        dest: Path,
        depth: int,
        chain: list[str],
        top_source: Path,
        ctx: "_ArchiveContext",
    ) -> None:
        kind = archive_kind(archive_path) or "unknown"
        member_label = "/".join(chain) if chain else None
        try:
            result = extract_archive(
                archive_path,
                dest,
                max_files=self.settings.max_extract_files,
                max_bytes=self.settings.max_extract_bytes,
                max_entries=self.settings.max_archive_entries,
            )
        except EncryptedArchiveError as exc:
            self._record_archive_skip(
                ctx, top_source, member_label, kind, depth, "password_protected", exc, skipped=True
            )
            return
        except ArchiveLimitError as exc:
            self._record_archive_skip(
                ctx, top_source, member_label, kind, depth, "limit_exceeded", exc, skipped=True
            )
            return
        except ArchiveToolMissingError as exc:
            self._record_archive_skip(
                ctx, top_source, member_label, kind, depth, "extract_tool_missing", exc, skipped=False
            )
            return
        except ArchiveError as exc:
            self._record_archive_skip(
                ctx, top_source, member_label, kind, depth, "extract_failed", exc, skipped=False
            )
            return

        ctx.archives.append(
            {
                "path": str(top_source),
                "member": member_label,
                "kind": kind,
                "depth": depth,
                "status": "extracted",
                "files": len(result.files),
                "bytes": result.total_bytes,
            }
        )
        for extracted in result.files:
            extracted = Path(extracted)
            rel_in_dest = extracted.relative_to(dest).as_posix()
            nested_kind = archive_kind(extracted)
            is_comic = False
            if nested_kind == "zip":
                try:
                    is_comic = is_zip_comic(extracted)
                except Exception:
                    is_comic = False
            if nested_kind and not is_comic:
                nested_chain = chain + [rel_in_dest]
                if depth >= self.settings.max_archive_depth:
                    ctx.skipped.append(
                        {
                            "path": str(top_source),
                            "member": "/".join(nested_chain),
                            "reason": "nested_too_deep",
                            "kind": nested_kind,
                            "depth": depth + 1,
                            "max_depth": self.settings.max_archive_depth,
                        }
                    )
                    continue
                nested_sha = sha256_file(extracted)
                nested_dest = out_base / "nested" / nested_sha[:16] / str(len(ctx.archives))
                nested_dest.mkdir(parents=True, exist_ok=True)
                self._extract_tree(
                    extracted,
                    out_base=out_base,
                    dest=nested_dest,
                    depth=depth + 1,
                    chain=nested_chain,
                    top_source=top_source,
                    ctx=ctx,
                )
                continue
            fmt = detect_book_format(extracted)
            if fmt:
                ctx.entries.append(
                    {
                        "rel": extracted.relative_to(out_base).as_posix(),
                        "chain": list(chain),
                        "format": fmt,
                    }
                )

    def _record_archive_skip(
        self,
        ctx: "_ArchiveContext",
        top_source: Path,
        member_label: str | None,
        kind: str,
        depth: int,
        reason: str,
        exc: Exception,
        *,
        skipped: bool,
    ) -> None:
        ctx.archives.append(
            {
                "path": str(top_source),
                "member": member_label,
                "kind": kind,
                "depth": depth,
                "status": "skipped" if skipped else "failed",
                "reason": reason,
                "message": str(exc),
            }
        )
        ctx.skipped.append(
            {
                "path": str(top_source),
                "member": member_label,
                "reason": reason,
                "kind": kind,
                "depth": depth,
                "message": str(exc),
            }
        )
        if depth == 1:
            ctx.top_ok = False


class _ArchiveContext:
    def __init__(self) -> None:
        self.entries: list[dict] = []
        self.archives: list[dict] = []
        self.skipped: list[dict] = []
        self.warnings: list[dict] = []
        self.top_ok: bool = True


class ScanAlreadyRunning(Exception):
    pass


class ScanManager:
    """Runs scans synchronously or in a background thread, tracking progress."""

    def __init__(
        self,
        db: Database,
        settings: Settings,
        taxonomy: Taxonomy,
        ai_transport=None,
    ) -> None:
        self.db = db
        self.settings = settings
        self.taxonomy = taxonomy
        self.ai_transport = ai_transport
        self._lock = threading.Lock()
        self._state_lock = threading.Lock()
        self._current: dict | None = None
        self._thread: threading.Thread | None = None

    def current(self) -> dict | None:
        with self._state_lock:
            return dict(self._current) if self._current else None

    def _set_current(self, state: dict) -> None:
        with self._state_lock:
            self._current = dict(state)

    def _on_progress(self, update: dict) -> None:
        with self._state_lock:
            if not self._current:
                return
            state = dict(self._current)
            state.update(update)
            state["status"] = "running"
            self._current = state

    def is_running(self) -> bool:
        return self._lock.locked()

    def start(self, folder_ids: list[int] | None = None, sync: bool = False) -> dict:
        if not self._lock.acquire(blocking=False):
            raise ScanAlreadyRunning("扫描进行中")
        try:
            folder_ids = [int(x) for x in folder_ids] if folder_ids else None
            started_at = utcnow_iso()
            with self.db.connect() as conn:
                if folder_ids:
                    rows = conn.execute(
                        "SELECT id FROM folders WHERE id IN (%s)" % ",".join("?" for _ in folder_ids),
                        folder_ids,
                    ).fetchall()
                    found = {int(r[0]) for r in rows}
                    missing = [x for x in folder_ids if x not in found]
                    if missing:
                        raise ValueError(f"文件夹不存在: {missing}")
                cur = conn.execute(
                    "INSERT INTO scans (started_at, status, folder_ids) VALUES (?, ?, ?)",
                    (started_at, "running", json.dumps(folder_ids or [])),
                )
                scan_id = int(cur.lastrowid)
                conn.commit()
            self._set_current(
                {
                    "scan_id": scan_id,
                    "status": "running",
                    "phase": "queued",
                    "processed": 0,
                    "total": 0,
                    "current": "",
                    "started_at": started_at,
                }
            )
        except Exception:
            self._lock.release()
            raise

        if sync:
            return self._run(scan_id, folder_ids)
        try:
            thread = threading.Thread(
                target=self._run,
                args=(scan_id, folder_ids),
                daemon=True,
                name=f"pc-library-scan-{scan_id}",
            )
            self._thread = thread
            thread.start()
        except Exception:
            self._lock.release()
            raise
        return {"scan_id": scan_id, "status": "running", "started_at": started_at}

    def _run(self, scan_id: int, folder_ids: list[int] | None) -> dict:
        try:
            scanner = Scanner(
                self.db,
                self.settings,
                self.taxonomy,
                progress_cb=self._on_progress,
                ai_transport=self.ai_transport,
            )
            report = scanner.run(scan_id, folder_ids)
            finished_at = utcnow_iso()
            with self.db.connect() as conn:
                conn.execute(
                    "UPDATE scans SET status=?, finished_at=?, report_json=? WHERE id=?",
                    (
                        "completed",
                        finished_at,
                        json.dumps(report, ensure_ascii=False, default=str),
                        scan_id,
                    ),
                )
                conn.commit()
            state = {"scan_id": scan_id, "status": "completed", "report": report}
            self._set_current(state)
            return state
        except Exception as exc:
            logger.exception("scan %s failed", scan_id)
            finished_at = utcnow_iso()
            error_report = {"scan_id": scan_id, "error": str(exc)}
            try:
                with self.db.connect() as conn:
                    conn.execute(
                        "UPDATE scans SET status=?, finished_at=?, report_json=?, error=? WHERE id=?",
                        (
                            "failed",
                            finished_at,
                            json.dumps(error_report, ensure_ascii=False),
                            str(exc),
                            scan_id,
                        ),
                    )
                    conn.commit()
            except Exception:
                logger.exception("could not persist failed scan state")
            state = {"scan_id": scan_id, "status": "failed", "error": str(exc)}
            self._set_current(state)
            return state
        finally:
            self._lock.release()


def sha256_file_bytes(data: bytes) -> str:
    import hashlib

    return hashlib.sha256(data).hexdigest()
