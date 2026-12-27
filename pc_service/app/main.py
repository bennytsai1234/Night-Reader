from __future__ import annotations

import json
import logging
import mimetypes
import os
import re
import sqlite3
import time
from pathlib import Path
from typing import Any

from fastapi import Body, FastAPI, Request
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles

from . import __version__
from .auto_dedupe import DedupeAlreadyRunning, DedupeManager, dedupe_status
from .config import DIRECT_UPLOAD_FORMATS, Settings, network_diagnostics
from .converter import ConversionError, convert_book_to_epub
from .db import Database, row_to_dict, utcnow_iso
from .dedupe import normalize_author, normalize_title, recompute_duplicates
from .pages import render_transfer_error, render_transfer_page
from .scanner import ScanAlreadyRunning, ScanManager, is_within
from .taxonomy import UNCLASSIFIED, Taxonomy
from .storage import (
    blob_exists,
    compact_database,
    get_blob_bytes,
    iter_blob_range,
    library_stats,
    snapshot_database,
    validate_library_file,
)
from .transfer import (
    TransferError,
    RangeNotSatisfiable,
    _tags_list,
    consume_token_for_download,
    create_transfer_token,
    lookup_active_transfer,
    make_qr_svg,
    parse_range_header,
    public_book_summary,
    resolve_upload_info,
)

logger = logging.getLogger(__name__)

PACKAGE_DIR = Path(__file__).resolve().parent
STATIC_DIR = PACKAGE_DIR / "static"
VALID_STATUSES = ("unknown", "serializing", "completed")
VALID_SORTS = {
    "title": "title COLLATE NOCASE",
    "author": "author COLLATE NOCASE",
    "word_count": "word_count",
    "added_at": "created_at",
    "updated_at": "updated_at",
    "file_size": "file_size",
    "category": "category COLLATE NOCASE",
    "status": "status",
}
UPLOAD_LABELS = {
    "ready": "可上传",
    "convertible": "可转换后上传",
    "needs_conversion": "需转换/不可上传",
    "conversion_failed": "转换失败",
}


def _err(code: str, message: str, status: int, extra: dict | None = None) -> JSONResponse:
    payload: dict[str, Any] = {"error": code, "message": message}
    if extra:
        payload.update(extra)
    return JSONResponse(status_code=status, content=payload)


def _json_field(raw, default):
    if raw is None:
        return default
    if isinstance(raw, (list, dict)):
        return raw
    try:
        return json.loads(raw)
    except (TypeError, json.JSONDecodeError):
        return default


def _upload_view(book: dict) -> dict:
    state = str(book.get("upload_state") or "ready")
    converted = bool(book.get("converted_sha256")) or (bool(book.get("converted_path")) and Path(str(book["converted_path"])).is_file())
    if converted:
        state = "ready"
    ready = state == "ready"
    can_send = state in ("ready", "convertible") or converted
    return {
        "upload_state": state,
        "upload_note": book.get("upload_note") or "",
        "upload_label": UPLOAD_LABELS.get(state, state),
        "upload_ready": ready,
        "can_send": can_send,
        "needs_conversion": bool(not ready and state in ("convertible", "needs_conversion", "conversion_failed")),
        "converted": converted,
    }


def serialize_book(book: dict) -> dict:
    item = dict(book)
    item["tags"] = _tags_list(book.get("tags"))
    item["metadata"] = _json_field(book.get("metadata"), {})
    item["archive_chain"] = _json_field(book.get("archive_chain"), [])
    item["dup_reasons"] = _json_field(book.get("dup_reasons"), [])
    item["is_primary"] = bool(book.get("is_primary"))
    item["category_locked"] = bool(book.get("category_locked"))
    item["status_locked"] = bool(book.get("status_locked"))
    item["primary_locked"] = bool(book.get("primary_locked"))
    item["cover_url"] = f"/api/books/{book['id']}/cover" if (book.get("cover_path") or book.get("cover_hash")) else None
    item["added_at"] = book.get("created_at")
    item.update(_upload_view(book))
    return item


def _book_row(conn: sqlite3.Connection, book_id: int) -> dict | None:
    return row_to_dict(conn.execute("SELECT * FROM books WHERE id=?", (book_id,)).fetchone())


def _duplicate_members(conn: sqlite3.Connection, book: dict) -> list[dict]:
    group = book.get("dup_group")
    if not group:
        return []
    rows = conn.execute(
        "SELECT * FROM books WHERE dup_group=? ORDER BY is_primary DESC, word_count DESC, id",
        (group,),
    ).fetchall()
    members = []
    for row in rows:
        d = serialize_book(dict(row))
        members.append(
            {
                "id": d["id"],
                "title": d["title"],
                "author": d["author"],
                "format": d["format"],
                "file_size": d["file_size"],
                "word_count": d["word_count"],
                "source_path": d["source_path"],
                "cover_url": d["cover_url"],
                "is_primary": d["is_primary"],
                "duplicate_of": d["duplicate_of"],
                "dup_reasons": d["dup_reasons"],
            }
        )
    return members


def _scan_payload(row: dict, current: dict | None = None) -> dict:
    report = _json_field(row.get("report_json"), None)
    payload = {
        "scan_id": row["id"],
        "status": row.get("status"),
        "started_at": row.get("started_at"),
        "finished_at": row.get("finished_at"),
        "error": row.get("error"),
        "report": report,
    }
    if current and current.get("scan_id") == row["id"]:
        for key in (
            "phase", "processed", "total", "current", "percent", "speed", "eta_seconds",
            "elapsed_seconds", "enrich_processed", "enrich_total",
        ):
            if key in current:
                payload[key] = current[key]
        if current.get("status"):
            payload["status"] = current["status"]
    return payload


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or Settings.from_env()
    settings.ensure_dirs()
    taxonomy = Taxonomy.load(settings.taxonomy_path)
    db = Database(settings.db_path)
    db.init()
    manager = ScanManager(db, settings, taxonomy)
    auto_dedupe_manager = DedupeManager(db, settings)

    app = FastAPI(title="夜读 · PC 本地书库服务", version=__version__)
    app.state.settings = settings
    app.state.db = db
    app.state.taxonomy = taxonomy
    app.state.scan_manager = manager
    app.state.auto_dedupe_manager = auto_dedupe_manager

    if STATIC_DIR.is_dir():
        app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")

    # ------------------------------------------------------------------
    # Health / index
    # ------------------------------------------------------------------
    @app.get("/api/health")
    def health() -> dict:
        payload = {
            "status": "ok",
            "service": "night-reader-pc-library",
            "version": __version__,
        }
        payload.update(network_diagnostics(settings))
        return payload

    @app.get("/", response_class=HTMLResponse)
    def index() -> Response:
        index_file = STATIC_DIR / "index.html"
        if not index_file.is_file():
            return HTMLResponse("<h1>夜读 PC 本地书库</h1><p>静态界面文件缺失</p>", status_code=200)
        return FileResponse(str(index_file), media_type="text/html; charset=utf-8")

    @app.get("/favicon.ico")
    def favicon() -> Response:
        return Response(status_code=204)

    # ------------------------------------------------------------------
    # Taxonomy & settings
    # ------------------------------------------------------------------
    @app.get("/api/taxonomy")
    def api_taxonomy() -> dict:
        return taxonomy.api_payload()

    def _ai_view() -> dict:
        return {
            "enabled": bool(settings.ai_enabled),
            "base_url": settings.ai_base_url,
            "model": settings.ai_model,
            "send_intro": bool(settings.ai_send_intro),
            "send_metadata": bool(settings.ai_send_metadata),
            "has_api_key": bool(settings.ai_api_key),
            "configured": settings.ai_configured(),
            "timeout_seconds": settings.ai_timeout_seconds,
            "note": "默认关闭；开启后只发送书名、作者、简介与元数据，不发送全文。未配置接口地址、密钥与模型时不会启用。",
        }

    @app.get("/api/settings/ai")
    def get_ai_settings() -> dict:
        return _ai_view()

    @app.put("/api/settings/ai")
    def put_ai_settings(payload: dict = Body(...)) -> Response:
        if "enabled" in payload:
            if not isinstance(payload["enabled"], bool):
                return _err("invalid_enabled", "enabled 必须是布尔值", 422)
            settings.ai_enabled = payload["enabled"]
        if "base_url" in payload and payload["base_url"] is not None:
            settings.ai_base_url = str(payload["base_url"]).strip().rstrip("/")
        if "model" in payload and payload["model"] is not None:
            settings.ai_model = str(payload["model"]).strip()
        if "api_key" in payload and payload["api_key"]:
            settings.ai_api_key = str(payload["api_key"]).strip()
        if "clear_api_key" in payload and payload["clear_api_key"]:
            settings.ai_api_key = ""
        if "send_intro" in payload:
            settings.ai_send_intro = bool(payload["send_intro"])
        if "send_metadata" in payload:
            settings.ai_send_metadata = bool(payload["send_metadata"])
        settings.save_file_config()
        return JSONResponse(_ai_view())

    # ------------------------------------------------------------------
    # Folders
    # ------------------------------------------------------------------
    @app.get("/api/folders")
    def list_folders() -> dict:
        with db.connect() as conn:
            rows = conn.execute("SELECT * FROM folders ORDER BY id").fetchall()
            items = []
            for row in rows:
                d = row_to_dict(row)
                d["book_count"] = int(
                    conn.execute(
                        "SELECT COUNT(*) FROM books WHERE folder_id=?", (d["id"],)
                    ).fetchone()[0]
                )
                items.append(d)
        return {"items": items}

    @app.post("/api/folders")
    def add_folder(payload: dict = Body(...)) -> Response:
        raw = str(payload.get("path") or "").strip().strip('"')
        if not raw:
            return _err("invalid_path", "请填写文件夹路径", 422)
        path = Path(os.path.expandvars(os.path.expanduser(raw))).resolve()
        if not path.exists() or not path.is_dir():
            return _err("folder_missing", "文件夹不存在或不是目录", 400, {"path": str(path)})
        if is_within(path, settings.data_dir):
            return _err("inside_data_dir", "不能把服务自己的数据目录加为书库", 400)
        with db.connect() as conn:
            existing = conn.execute("SELECT * FROM folders").fetchall()
            for row in existing:
                if os.path.normcase(str(Path(row["path"]).resolve())) == os.path.normcase(str(path)):
                    return _err("folder_exists", "该文件夹已在书库中", 409, {"id": row["id"]})
            cur = conn.execute(
                "INSERT INTO folders (path, added_at) VALUES (?, ?)",
                (str(path), utcnow_iso()),
            )
            folder_id = cur.lastrowid
            conn.commit()
            folder = row_to_dict(conn.execute("SELECT * FROM folders WHERE id=?", (folder_id,)).fetchone())
        folder["book_count"] = 0
        return JSONResponse(folder, status_code=201)

    @app.delete("/api/folders/{folder_id}")
    def delete_folder(folder_id: int) -> Response:
        with db.connect() as conn:
            row = conn.execute("SELECT * FROM folders WHERE id=?", (folder_id,)).fetchone()
            if not row:
                return _err("folder_not_found", "文件夹不存在", 404)
            conn.execute("DELETE FROM folders WHERE id=?", (folder_id,))
            conn.commit()
        return JSONResponse({"ok": True, "id": folder_id})

    # ------------------------------------------------------------------
    # Scanning
    # ------------------------------------------------------------------
    @app.post("/api/scan")
    def start_scan(
        payload: dict | None = Body(default=None),
        sync: bool = False,
    ) -> Response:
        payload = payload or {}
        if not isinstance(payload, dict):
            return _err("invalid_payload", "请求内容必须是对象", 422)
        folder_ids = payload.get("folder_ids")
        if folder_ids is not None and not isinstance(folder_ids, list):
            return _err("invalid_folder_ids", "folder_ids 必须是数组", 422)
        sync_flag = sync or bool(payload.get("sync"))
        try:
            result = manager.start(folder_ids, sync=sync_flag)
        except ScanAlreadyRunning as exc:
            return _err("scan_running", str(exc), 409)
        except ValueError as exc:
            return _err("invalid_folder_ids", str(exc), 400)
        if sync_flag:
            return JSONResponse(result)
        return JSONResponse(result, status_code=202)

    @app.get("/api/scans/current")
    def current_scan() -> dict:
        current = manager.current()
        with db.connect() as conn:
            if current and current.get("scan_id"):
                row = row_to_dict(
                    conn.execute("SELECT * FROM scans WHERE id=?", (current["scan_id"],)).fetchone()
                )
                if row:
                    payload = _scan_payload(row, current)
                    if current.get("status") == "running":
                        payload.update({k: v for k, v in current.items() if k not in ("report",)})
                        payload["status"] = "running"
                        if "scan_id" not in payload:
                            payload["scan_id"] = current["scan_id"]
                    return payload
            latest = conn.execute("SELECT * FROM scans ORDER BY id DESC LIMIT 1").fetchone()
        if not latest:
            return {"status": "idle", "scan_id": None, "report": None}
        return _scan_payload(row_to_dict(latest), current)

    @app.get("/api/scans")
    def list_scans(limit: int = 30) -> dict:
        limit = max(1, min(int(limit), 100))
        with db.connect() as conn:
            rows = conn.execute(
                "SELECT * FROM scans ORDER BY id DESC LIMIT ?", (limit,)
            ).fetchall()
        return {"items": [_scan_payload(row_to_dict(r), manager.current()) for r in rows]}

    @app.post("/api/library/enrich")
    def enrich_library_endpoint(payload: dict | None = Body(default=None)) -> Response:
        payload = payload or {}
        if manager.is_running():
            return _err("scan_running", "扫描进行中，请稍后再整理", 409)
        from .enrich import enrich_library

        stats = enrich_library(
            db, taxonomy, settings,
            use_ai=bool(payload.get("use_ai")) if isinstance(payload, dict) else False,
        )
        return JSONResponse(stats)

    @app.get("/api/settings/scan")
    def get_scan_settings() -> dict:
        return {
            "delete_originals": bool(settings.delete_originals),
            "auto_dedupe": bool(settings.auto_dedupe),
            "workers": int(settings.scan_workers),
            "zstd_level": int(settings.zstd_level),
        }

    @app.put("/api/settings/scan")
    def put_scan_settings(payload: dict = Body(...)) -> Response:
        if not isinstance(payload, dict):
            return _err("invalid_payload", "请求内容必须是对象", 422)
        if "delete_originals" in payload:
            settings.delete_originals = bool(payload["delete_originals"])
        if "auto_dedupe" in payload:
            settings.auto_dedupe = bool(payload["auto_dedupe"])
        if "workers" in payload:
            try:
                settings.scan_workers = max(1, min(32, int(payload["workers"])))
            except (TypeError, ValueError):
                return _err("invalid_workers", "workers 必须是整数", 422)
        if "zstd_level" in payload:
            try:
                settings.zstd_level = max(1, min(22, int(payload["zstd_level"])))
            except (TypeError, ValueError):
                return _err("invalid_zstd_level", "zstd_level 必须是整数", 422)
        settings.save_scan_config()
        return JSONResponse(get_scan_settings())

    @app.get("/api/scans/{scan_id}")
    def get_scan(scan_id: int) -> Response:
        with db.connect() as conn:
            row = row_to_dict(conn.execute("SELECT * FROM scans WHERE id=?", (scan_id,)).fetchone())
        if not row:
            return _err("scan_not_found", "扫描记录不存在", 404)
        return JSONResponse(_scan_payload(row, manager.current()))

    # ------------------------------------------------------------------
    # Books: list / detail / edit / cover
    # ------------------------------------------------------------------
    @app.get("/api/books")
    def list_books(
        q: str = "",
        category: str = "",
        status: str = "",
        format: str = "",
        tag: str = "",
        duplicate: str = "",
        locked: str = "",
        page: int = 1,
        page_size: int = 30,
        sort: str = "updated_at",
        order: str = "desc",
    ) -> Response:
        page = max(1, int(page))
        page_size = max(1, min(int(page_size), 200))
        where: list[str] = []
        params: list[Any] = []
        q = q.strip()
        if q:
            like = "%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
            where.append(
                "(title LIKE ? ESCAPE '\\' OR author LIKE ? ESCAPE '\\' OR intro LIKE ? ESCAPE '\\' OR category LIKE ? ESCAPE '\\' OR tags LIKE ? ESCAPE '\\')"
            )
            params.extend([like] * 5)
        if category:
            if category == UNCLASSIFIED:
                where.append("category = ?")
                params.append(UNCLASSIFIED)
            else:
                where.append("(category = ? OR category LIKE ?)")
                params.extend([category, category + "/%"])
        if status:
            where.append("status = ?")
            params.append(status)
        if format:
            where.append("format = ?")
            params.append(format.lower())
        if tag:
            where.append("EXISTS (SELECT 1 FROM json_each(books.tags) je WHERE je.value = ?)")
            params.append(tag)
        if duplicate:
            dup = duplicate.lower()
            if dup in ("1", "true", "only", "groups"):
                where.append("dup_group IS NOT NULL")
            elif dup in ("duplicates", "copies"):
                where.append("duplicate_of IS NOT NULL")
            elif dup in ("unique", "none"):
                where.append("dup_group IS NULL")
        if locked:
            if locked in ("category", "category_locked"):
                where.append("category_locked = 1")
            elif locked in ("status", "status_locked"):
                where.append("status_locked = 1")
        where_sql = (" WHERE " + " AND ".join(where)) if where else ""
        sort_col = VALID_SORTS.get(sort, "updated_at")
        direction = "DESC" if str(order).lower() != "asc" else "ASC"
        try:
            with db.connect() as conn:
                total = int(
                    conn.execute(f"SELECT COUNT(*) FROM books{where_sql}", params).fetchone()[0]
                )
                rows = conn.execute(
                    f"SELECT * FROM books{where_sql} ORDER BY {sort_col} {direction}, id DESC LIMIT ? OFFSET ?",
                    params + [page_size, (page - 1) * page_size],
                ).fetchall()
        except sqlite3.OperationalError as exc:
            return _err("query_failed", str(exc), 400)
        items = [serialize_book(dict(r)) for r in rows]
        return JSONResponse(
            {
                "items": items,
                "total": total,
                "page": page,
                "page_size": page_size,
                "total_pages": (total + page_size - 1) // page_size if total else 0,
            }
        )

    @app.get("/api/books/{book_id}")
    def get_book(book_id: int) -> Response:
        with db.connect() as conn:
            book = _book_row(conn, book_id)
            if not book:
                return _err("book_not_found", "书籍不存在", 404)
            item = serialize_book(book)
            item["duplicates"] = _duplicate_members(conn, book)
        return JSONResponse(item)

    @app.get("/api/books/{book_id}/cover")
    def get_cover(book_id: int) -> Response:
        with db.connect() as conn:
            book = _book_row(conn, book_id)
            if not book or not (book.get("cover_hash") or book.get("cover_path")):
                return _err("cover_not_found", "没有封面", 404)
            if book.get("cover_hash"):
                try:
                    data = get_blob_bytes(conn, book["cover_hash"])
                except (KeyError, ValueError):
                    return _err("cover_not_found", "封面数据不存在", 404)
                media = book.get("cover_mime") or "application/octet-stream"
                return Response(
                    content=data,
                    media_type=media,
                    headers={"Cache-Control": "public, max-age=86400"},
                )
        path = Path(str(book["cover_path"]))
        if not path.is_file() or not is_within(path, settings.data_dir):
            return _err("cover_not_found", "封面文件不存在", 404)
        media = book.get("cover_mime") or mimetypes.guess_type(str(path))[0] or "application/octet-stream"
        return FileResponse(
            str(path),
            media_type=media,
            headers={"Cache-Control": "public, max-age=86400"},
        )

    @app.patch("/api/books/{book_id}")
    def update_book(book_id: int, payload: dict = Body(...)) -> Response:
        if not isinstance(payload, dict):
            return _err("invalid_payload", "请求内容必须是对象", 422)
        with db.connect() as conn:
            book = _book_row(conn, book_id)
            if not book:
                return _err("book_not_found", "书籍不存在", 404)
            updates: dict[str, Any] = {}
            if "title" in payload:
                title = str(payload["title"] or "").strip()
                if not title:
                    return _err("title_required", "书名不能为空", 422)
                updates["title"] = title
            if "author" in payload:
                updates["author"] = str(payload["author"] or "").strip()
            if "intro" in payload:
                updates["intro"] = str(payload["intro"] or "").strip()
            if "tags" in payload:
                raw_tags = payload["tags"]
                if not isinstance(raw_tags, list) or not all(isinstance(t, str) for t in raw_tags):
                    return _err("invalid_tags", "tags 必须是字符串数组", 422)
                clean = []
                seen = set()
                for tag in raw_tags:
                    t = " ".join(tag.strip().split())
                    if not t or t.casefold() in seen:
                        continue
                    seen.add(t.casefold())
                    clean.append(t)
                    if len(clean) >= 50:
                        break
                updates["tags"] = json.dumps(clean, ensure_ascii=False)

            if "category" in payload and payload["category"] is not None:
                raw_cat = str(payload["category"]).strip()
                if raw_cat in ("", UNCLASSIFIED):
                    resolved = UNCLASSIFIED
                else:
                    resolved = taxonomy.resolve_category(raw_cat)
                    if resolved is None:
                        return _err("invalid_category", "分类不在共享分类体系中", 422, {"category": raw_cat})
                updates["category"] = resolved
                updates["category_source"] = "manual"
                updates["category_locked"] = bool(payload.get("category_locked", True))
            elif "category_locked" in payload:
                lock = bool(payload["category_locked"])
                updates["category_locked"] = lock
                if not lock:
                    meta = _json_field(book.get("metadata"), {})
                    cls = taxonomy.classify(
                        book.get("title") or "",
                        book.get("author") or "",
                        book.get("intro") or "",
                        subjects=list(meta.get("subjects") or []),
                        filename_tags=list(meta.get("filename_tags") or []),
                    )
                    updates["category"] = cls.category
                    updates["category_source"] = cls.category_source

            if "status" in payload and payload["status"] is not None:
                status = str(payload["status"]).strip().lower()
                if status not in VALID_STATUSES:
                    return _err("invalid_status", "status 必须是 unknown / serializing / completed", 422)
                updates["status"] = status
                updates["status_source"] = "manual"
                updates["status_locked"] = bool(payload.get("status_locked", True))
            elif "status_locked" in payload:
                lock = bool(payload["status_locked"])
                updates["status_locked"] = lock
                if not lock:
                    meta = _json_field(book.get("metadata"), {})
                    hints = list(meta.get("status_hints") or [])
                    hints += list(meta.get("filename_tags") or [])
                    source_name = Path(str(book.get("source_path") or "")).stem
                    if source_name:
                        hints.append(source_name)
                    detected = taxonomy.detect_book_status(hints)
                    updates["status"] = detected
                    updates["status_source"] = "metadata" if detected != "unknown" else "unknown"

            if not updates:
                return JSONResponse(serialize_book(book))
            if "title" in updates:
                updates["norm_title"] = normalize_title(updates["title"])
            if "author" in updates:
                updates["norm_author"] = normalize_author(updates["author"])
            updates["updated_at"] = utcnow_iso()
            set_sql = ", ".join(f"{key}=?" for key in updates)
            conn.execute(
                f"UPDATE books SET {set_sql} WHERE id=?",
                list(updates.values()) + [book_id],
            )
            conn.commit()
            recompute_duplicates(conn)
            conn.commit()
            fresh = _book_row(conn, book_id)
            item = serialize_book(fresh)
            item["duplicates"] = _duplicate_members(conn, fresh)
        return JSONResponse(item)

    @app.post("/api/books/{book_id}/set-primary")
    def set_primary(book_id: int) -> Response:
        with db.connect() as conn:
            book = _book_row(conn, book_id)
            if not book:
                return _err("book_not_found", "书籍不存在", 404)
            if not book.get("dup_group"):
                return _err("not_duplicate", "这本书不在重复组中", 400)
            group = book["dup_group"]
            conn.execute("UPDATE books SET primary_locked=0 WHERE dup_group=?", (group,))
            conn.execute("UPDATE books SET primary_locked=1 WHERE id=?", (book_id,))
            conn.commit()
            recompute_duplicates(conn)
            conn.commit()
            fresh = _book_row(conn, book_id)
            item = serialize_book(fresh)
            item["duplicates"] = _duplicate_members(conn, fresh)
        return JSONResponse(item)

    # ------------------------------------------------------------------
    # Duplicates & stats
    # ------------------------------------------------------------------
    @app.get("/api/duplicates")
    def list_duplicates() -> dict:
        with db.connect() as conn:
            rows = conn.execute(
                "SELECT * FROM books WHERE dup_group IS NOT NULL ORDER BY dup_group, is_primary DESC, id"
            ).fetchall()
        groups: dict[str, list[dict]] = {}
        for row in rows:
            b = serialize_book(dict(row))
            groups.setdefault(b["dup_group"] or "", []).append(b)
        result = []
        for group_id, members in groups.items():
            all_reasons: list[str] = []
            for m in members:
                for reason in m.get("dup_reasons") or []:
                    if reason not in all_reasons:
                        all_reasons.append(reason)
            primary = next((m for m in members if m["is_primary"]), members[0])
            result.append(
                {
                    "group_id": group_id,
                    "primary_id": primary["id"],
                    "reasons": all_reasons,
                    "members": members,
                }
            )
        result.sort(key=lambda g: (-len(g["members"]), g["group_id"]))
        return {"groups": result, "group_count": len(result), "duplicate_count": len(rows)}

    @app.post("/api/duplicates/recompute")
    def recompute_dups() -> dict:
        with db.connect() as conn:
            summary = recompute_duplicates(conn)
            conn.commit()
        return summary

    @app.get("/api/duplicates/auto")
    def get_auto_dedupe_status() -> dict:
        return dedupe_status(db, auto_dedupe_manager)

    @app.post("/api/duplicates/auto")
    def run_auto_dedupe_endpoint(
        payload: dict | None = Body(default=None), sync: bool = False
    ) -> Response:
        payload = payload or {}
        if not isinstance(payload, dict):
            return _err("invalid_payload", "请求内容必须是对象", 422)
        if manager.is_running():
            return _err("scan_running", "扫描进行中，请稍后再清理重复", 409)
        dry_run = bool(payload.get("dry_run", False))
        vacuum = bool(payload.get("vacuum", False))
        run_sync = bool(sync or payload.get("sync", False))
        try:
            result = auto_dedupe_manager.start(
                dry_run=dry_run, vacuum=vacuum, sync=run_sync
            )
        except DedupeAlreadyRunning:
            return _err("dedupe_running", "自动去重正在进行中", 409)
        return JSONResponse(result, status_code=200 if run_sync else 202)

    @app.get("/api/stats")
    def stats() -> dict:
        with db.connect() as conn:
            total = int(conn.execute("SELECT COUNT(*) FROM books").fetchone()[0])
            by_format = {
                r[0]: int(r[1])
                for r in conn.execute("SELECT format, COUNT(*) FROM books GROUP BY format ORDER BY format")
            }
            by_status = {
                r[0]: int(r[1])
                for r in conn.execute("SELECT status, COUNT(*) FROM books GROUP BY status ORDER BY status")
            }
            categories = conn.execute(
                "SELECT category, COUNT(*) FROM books GROUP BY category ORDER BY COUNT(*) DESC, category"
            ).fetchall()
            dup_groups = int(
                conn.execute(
                    "SELECT COUNT(DISTINCT dup_group) FROM books WHERE dup_group IS NOT NULL"
                ).fetchone()[0]
            )
            dup_books = int(
                conn.execute("SELECT COUNT(*) FROM books WHERE dup_group IS NOT NULL").fetchone()[0]
            )
            needs = int(
                conn.execute(
                    "SELECT COUNT(*) FROM books WHERE upload_state IN ('needs_conversion','conversion_failed') AND (converted_sha256 IS NULL OR converted_sha256 = '')"
                ).fetchone()[0]
            )
        return {
            "total_books": total,
            "by_format": by_format,
            "by_status": by_status,
            "categories": [{"category": c, "count": int(n)} for c, n in categories],
            "duplicate_groups": dup_groups,
            "duplicate_books": dup_books,
            "needs_conversion": needs,
        }

    # ------------------------------------------------------------------
    # Conversion & transfer
    # ------------------------------------------------------------------
    @app.post("/api/books/{book_id}/convert")
    def convert_book(book_id: int) -> Response:
        with db.connect() as conn:
            book = _book_row(conn, book_id)
        if not book:
            return _err("book_not_found", "书籍不存在", 404)
        try:
            updated = convert_book_to_epub(db, settings, book_id)
        except ConversionError as exc:
            return _err("conversion_failed", str(exc), 409, {"book_id": book_id})
        return JSONResponse(serialize_book(updated))

    @app.post("/api/books/{book_id}/transfer-token")
    def make_transfer_token(book_id: int) -> Response:
        with db.connect() as conn:
            book = _book_row(conn, book_id)
        if not book:
            return _err("book_not_found", "书籍不存在", 404)
        fmt = str(book.get("format") or "").lower()
        has_converted = bool(book.get("converted_sha256"))
        if fmt not in DIRECT_UPLOAD_FORMATS and not has_converted:
            try:
                convert_book_to_epub(db, settings, book_id)
            except ConversionError as exc:
                return _err(
                    "not_uploadable",
                    str(exc),
                    409,
                    {"book_id": book_id, "upload_state": "needs_conversion"},
                )
        try:
            payload = create_transfer_token(db, settings, book_id)
        except TransferError as exc:
            return JSONResponse(status_code=exc.status_code, content=exc.to_dict())
        return JSONResponse(payload)

    @app.get("/api/transfers/{token}/qr.svg")
    def transfer_qr(token: str) -> Response:
        try:
            row, book = lookup_active_transfer(db, token)
        except TransferError as exc:
            return JSONResponse(status_code=exc.status_code, content=exc.to_dict())
        base_url = str(row.get("base_url") or settings.public_base_url_resolved()).rstrip("/")
        text = f"{base_url}/t/{token}"
        try:
            svg = make_qr_svg(text)
        except Exception as exc:  # pragma: no cover - defensive
            return _err("qr_failed", str(exc), 500)
        return Response(
            content=svg,
            media_type="image/svg+xml",
            headers={"Cache-Control": "no-store"},
        )

    @app.get("/t/{token}", response_class=HTMLResponse)
    def transfer_page(token: str) -> Response:
        try:
            row, book = lookup_active_transfer(db, token)
        except TransferError as exc:
            return HTMLResponse(
                render_transfer_error("链接不可用", exc.message),
                status_code=exc.status_code,
            )
        try:
            with db.connect() as conn:
                upload = resolve_upload_info(conn, book, settings)
        except TransferError as exc:
            return HTMLResponse(
                render_transfer_error("文件暂不可传输", exc.message),
                status_code=exc.status_code,
            )
        return HTMLResponse(render_transfer_page(book, row, token, upload))

    @app.get("/api/transfer/{token}")
    def transfer_download(token: str, request: Request) -> Response:
        # Validate without consuming first so an invalid Range does not burn the token.
        try:
            _row, book = lookup_active_transfer(db, token)
            with db.connect() as conn:
                upload = resolve_upload_info(conn, book, settings)
        except TransferError as exc:
            return JSONResponse(status_code=exc.status_code, content=exc.to_dict())
        size: int = int(upload["size"])
        try:
            range_spec = parse_range_header(request.headers.get("range"), size)
        except RangeNotSatisfiable as exc:
            return JSONResponse(
                status_code=416,
                content={"error": "range_not_satisfiable", "message": "Range 不可满足", "size": exc.size},
                headers={"Content-Range": f"bytes */{exc.size}", "Accept-Ranges": "bytes"},
            )
        try:
            spec = consume_token_for_download(db, settings, token)
        except TransferError as exc:
            return JSONResponse(status_code=exc.status_code, content=exc.to_dict())
        upload = spec["upload"]
        blob_hash = upload["blob_hash"]
        size = int(upload["size"])
        if range_spec is not None:
            start, end = range_spec
            end = min(end, size - 1)
            status_code = 206
            headers = {
                "Content-Range": f"bytes {start}-{end}/{size}",
                "Content-Length": str(end - start + 1),
            }
        else:
            start = 0
            end = size - 1
            status_code = 200
            headers = {"Content-Length": str(size)}
        media_type = mimetypes.guess_type(upload["filename"])[0] or "application/octet-stream"
        if upload["extension"] == "epub":
            media_type = "application/epub+zip"
        headers.update(
            {
                "Accept-Ranges": "bytes",
                "Content-Disposition": upload["content_disposition"],
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff",
            }
        )
        length = end - start + 1 if size > 0 else 0

        def stream():
            if length <= 0:
                return
            yield from iter_blob_range(settings.db_path, blob_hash, start, length)

        return StreamingResponse(stream(), status_code=status_code, headers=headers, media_type=media_type)

    # ------------------------------------------------------------------
    # Portable container (.nrlib) maintenance
    # ------------------------------------------------------------------
    @app.get("/api/library/info")
    def library_info() -> Response:
        with db.connect() as conn:
            stats = library_stats(conn, settings.db_path)
        stats["scan_running"] = bool(manager.is_running())
        return JSONResponse(stats)

    @app.post("/api/library/compact")
    def library_compact() -> Response:
        if manager.is_running():
            return _err("scan_running", "扫描进行中，请稍后再合并压缩", 409)
        try:
            result = compact_database(settings.db_path)
        except (OSError, sqlite3.Error) as exc:
            return _err("compact_failed", str(exc), 500)
        return JSONResponse({"ok": True, **result})

    @app.post("/api/library/snapshot")
    def library_snapshot(payload: dict | None = Body(default=None)) -> Response:
        if manager.is_running():
            return _err("scan_running", "扫描进行中，请稍后再导出快照", 409)
        payload = payload if isinstance(payload, dict) else {}
        raw_name = str(payload.get("name") or "").strip()
        if raw_name:
            name = Path(raw_name).name
            if not name.lower().endswith(".nrlib"):
                name += ".nrlib"
            if not re.match(r"^[\w.\-\u4e00-\u9fff]{1,80}\.nrlib$", name, re.I):
                return _err("invalid_name", "快照文件名只能包含文字、数字、点、横线与下划线", 422)
        else:
            name = "library-" + time.strftime("%Y%m%d-%H%M%S") + ".nrlib"
        target = settings.snapshots_dir / name
        if target.exists():
            return _err("snapshot_exists", "同名快照已存在", 409)
        try:
            info = snapshot_database(settings.db_path, target)
        except FileExistsError:
            return _err("snapshot_exists", "同名快照已存在", 409)
        except (OSError, ValueError, sqlite3.Error) as exc:
            return _err("snapshot_failed", str(exc), 500)
        return JSONResponse({"ok": True, "path": str(target), **info})

    # ------------------------------------------------------------------
    # API-level error handling
    # ------------------------------------------------------------------
    @app.exception_handler(TransferError)
    async def transfer_error_handler(_request: Request, exc: TransferError):
        return JSONResponse(status_code=exc.status_code, content=exc.to_dict())

    return app


def __getattr__(name: str):
    if name == "app":
        return create_app()
    raise AttributeError(name)
