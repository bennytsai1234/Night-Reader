from __future__ import annotations

import hashlib
import json
import logging
import re
import sqlite3
import threading
import time

from . import ai as ai_module
from .config import Settings
from .db import Database, utcnow_iso
from .dedupe import (
    AI_TIE_MARGIN,
    book_metadata,
    book_signals,
    group_has_locked_primary,
    is_ambiguous_group,
    rank_members,
    recompute_duplicates,
    select_primary,
    score_book,
)
from .storage import gc_orphan_blobs_detailed

logger = logging.getLogger(__name__)

AI_INTRO_SNIPPET_CHARS = 300
AI_LATEST_CHAPTER_CHARS = 80
DEFAULT_BATCH_SIZE = 100

AI_SYSTEM_PROMPT = (
    "你是图书去重助手。请只根据提供的候选项元数据，选择最完整、质量最好、"
    "元数据最齐全的一份书作为保留版本。只返回严格 JSON："
    '{"chosen_id": <候选项里的数字 id>}，不要输出任何其他文字。'
    "必须且只能从给定候选项 id 中选择一个。"
)


class DedupeAlreadyRunning(Exception):
    pass


def _json_load(raw, default=None):
    if raw is None:
        return default
    try:
        return json.loads(raw)
    except (TypeError, json.JSONDecodeError):
        return default


def compact_candidates(members: list[dict], settings: Settings) -> list[dict]:
    """Build the minimal metadata-only candidate list sent to the LLM.

    Never includes book text, blob data, local paths or archives.
    """
    candidates: list[dict] = []
    for book in members:
        signals = book_signals(book)
        item = {
            "id": int(book["id"]),
            "title": str(book.get("title") or ""),
            "author": str(book.get("author") or ""),
            "format": signals["format"],
            "file_size": signals["file_size"],
            "word_count": signals["word_count"],
        }
        if settings.ai_send_metadata:
            item.update(
                {
                    "chapter_count": signals["chapter_count"],
                    "latest_chapter": signals["latest_chapter"][:AI_LATEST_CHAPTER_CHARS],
                    "quality_flags": signals["flags"],
                    "has_cover": signals["cover"],
                    "has_category": bool(
                        signals["category"] and signals["category"] not in ("未分类", "其他")
                    ),
                    "status": signals["status"],
                    "encoding": signals["encoding"],
                    "valid_epub": signals["valid_epub"],
                }
            )
        if settings.ai_send_intro and signals["intro"]:
            item["intro_snippet"] = signals["intro"][:AI_INTRO_SNIPPET_CHARS]
        candidates.append(item)
    return candidates


def build_ai_choice_payload(group_id: str, members: list[dict], settings: Settings) -> dict:
    candidates = compact_candidates(members, settings)
    user_content = json.dumps(
        {"group_id": group_id, "candidates": candidates},
        ensure_ascii=False,
        separators=(",", ":"),
    )
    return {
        "model": settings.ai_model,
        "temperature": 0,
        "messages": [
            {"role": "system", "content": AI_SYSTEM_PROMPT},
            {"role": "user", "content": user_content},
        ],
    }


def parse_ai_choice(content: str, valid_ids: set[int]) -> int:
    if not isinstance(content, str) or not content.strip():
        raise ValueError("empty AI response")
    text = content.strip()
    text = re.sub(r"^```(?:json)?\s*", "", text, flags=re.IGNORECASE)
    text = re.sub(r"\s*```$", "", text)
    parsed = None
    try:
        parsed = json.loads(text)
    except json.JSONDecodeError:
        match = re.search(r"\{.*\}", text, flags=re.DOTALL)
        if match:
            try:
                parsed = json.loads(match.group(0))
            except json.JSONDecodeError:
                parsed = None
    if not isinstance(parsed, dict):
        raise ValueError("AI response is not a JSON object")
    raw = parsed.get("chosen_id")
    if isinstance(raw, bool):
        raise ValueError("invalid chosen_id")
    try:
        chosen_id = int(raw)
    except (TypeError, ValueError):
        raise ValueError("chosen_id is not an integer") from None
    if chosen_id not in valid_ids:
        raise ValueError(f"chosen_id {chosen_id} is not in group candidates")
    return chosen_id


def request_ai_choice(
    group_id: str,
    members: list[dict],
    settings: Settings,
    *,
    transport=None,
) -> int:
    if transport is not None:
        post = transport
    else:
        post = ai_module._post_json
    url = settings.ai_base_url.rstrip("/") + "/chat/completions"
    headers = {
        "Content-Type": "application/json",
        "Authorization": f"Bearer {settings.ai_api_key}",
    }
    payload = build_ai_choice_payload(group_id, members, settings)
    response = post(url, headers, payload, float(getattr(settings, "ai_timeout_seconds", 30.0) or 30.0))
    try:
        content = response["choices"][0]["message"]["content"]
    except (KeyError, IndexError, TypeError):
        raise ValueError("invalid AI response structure") from None
    valid_ids = {int(book["id"]) for book in members}
    return parse_ai_choice(str(content), valid_ids)


def _ai_cache_key(group_id: str, members: list[dict], settings: Settings) -> str:
    payload = build_ai_choice_payload(group_id, members, settings)
    signature = json.dumps(
        {"group_id": group_id, "model": settings.ai_model, "payload": payload},
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    )
    return hashlib.sha256(signature.encode("utf-8")).hexdigest()


def _get_ai_cache(conn: sqlite3.Connection, cache_key: str, valid_ids: set[int]) -> int | None:
    row = conn.execute(
        "SELECT chosen_id FROM dedupe_ai_cache WHERE cache_key=?", (cache_key,)
    ).fetchone()
    if row is None:
        return None
    try:
        chosen = int(row[0])
    except (TypeError, ValueError):
        return None
    return chosen if chosen in valid_ids else None


def _set_ai_cache(
    conn: sqlite3.Connection, cache_key: str, group_id: str, chosen_id: int, model: str
) -> None:
    conn.execute(
        """INSERT INTO dedupe_ai_cache (cache_key, group_id, chosen_id, model, created_at)
           VALUES (?, ?, ?, ?, ?)
           ON CONFLICT(cache_key) DO UPDATE SET
             chosen_id=excluded.chosen_id, model=excluded.model, created_at=excluded.created_at""",
        (cache_key, group_id, chosen_id, model, utcnow_iso()),
    )


def _verify_book_committed(conn: sqlite3.Connection, book: dict) -> bool:
    row = conn.execute("SELECT id, sha256, metadata FROM books WHERE id=?", (book.get("id"),)).fetchone()
    if row is None:
        return False
    sha = str(row[1] or "").strip()
    if not sha:
        return False
    if conn.execute("SELECT 1 FROM blobs WHERE hash=?", (sha,)).fetchone() is None:
        return False
    meta = book_metadata(book) or _json_load(row[2], {}) or {}
    storage_blob = str(meta.get("storage_blob") or "").strip() if isinstance(meta, dict) else ""
    if storage_blob and storage_blob != sha:
        if conn.execute("SELECT 1 FROM blobs WHERE hash=?", (storage_blob,)).fetchone() is None:
            return False
    return True


def _group_rows(conn: sqlite3.Connection) -> dict[str, list[dict]]:
    rows = [
        dict(r)
        for r in conn.execute("SELECT * FROM books WHERE dup_group IS NOT NULL").fetchall()
    ]
    grouped: dict[str, list[dict]] = {}
    for row in rows:
        grouped.setdefault(str(row["dup_group"]), []).append(row)
    return grouped


def _estimate_orphan_blobs(conn: sqlite3.Connection, deleting_ids: set[int]) -> dict:
    referenced: set[str] = set()
    for row in conn.execute("SELECT id, sha256, converted_sha256, cover_hash FROM books"):
        if int(row[0]) in deleting_ids:
            continue
        for value in row[1:]:
            if value:
                referenced.add(str(value))
    deleted = 0
    stored_bytes = 0
    raw_bytes = 0
    for row in conn.execute("SELECT hash, raw_size, stored_size FROM blobs"):
        if str(row[0]) not in referenced:
            deleted += 1
            raw_bytes += int(row[1] or 0)
            stored_bytes += int(row[2] or 0)
    return {"deleted": deleted, "stored_bytes": stored_bytes, "raw_bytes": raw_bytes}


def _book_brief(book: dict) -> dict:
    return {
        "id": int(book["id"]),
        "title": str(book.get("title") or ""),
        "author": str(book.get("author") or ""),
        "format": str(book.get("format") or ""),
        "word_count": int(book.get("word_count") or 0),
        "file_size": int(book.get("file_size") or 0),
    }


def run_auto_dedupe(
    db: Database,
    settings: Settings,
    *,
    dry_run: bool = False,
    vacuum: bool = False,
    ai_transport=None,
    progress_cb=None,
    batch_size: int = DEFAULT_BATCH_SIZE,
    ai_margin: float = AI_TIE_MARGIN,
    include_groups: bool = True,
) -> dict:
    """Automatically keep the best copy per duplicate group and delete the rest.

    Deterministic scoring decides first; an optional OpenAI-compatible LLM
    breaks near-ties when configured. Every deletion batch is committed in one
    transaction, after the kept copy's blob is verified to exist. Orphan blobs
    are garbage-collected afterwards and saved blob bytes are reported.
    """
    started = time.time()
    started_at = utcnow_iso()
    batch_size = max(1, int(batch_size or 1))
    with db.connect() as conn:
        cur = conn.execute(
            "INSERT INTO dedupe_runs (started_at, status, dry_run) VALUES (?, 'running', ?)",
            (started_at, 1 if dry_run else 0),
        )
        run_id = int(cur.lastrowid)

    ai_configured = bool(settings is not None and settings.ai_configured())
    report: dict = {
        "run_id": run_id,
        "dry_run": bool(dry_run),
        "status": "running",
        "started_at": started_at,
        "finished_at": None,
        "duration_seconds": 0.0,
        "ai_configured": ai_configured,
        "ai_status": "AI已配置" if ai_configured else "AI未配置",
        "ai_ambiguous_groups": 0,
        "ai_used_groups": 0,
        "ai_calls": 0,
        "ai_cache_hits": 0,
        "ai_errors": 0,
        "groups_total": 0,
        "groups_processed": 0,
        "groups_skipped": 0,
        "skip_reasons": {},
        "kept_books": 0,
        "deleted_books": 0,
        "deleted_links": 0,
        "planned_deleted_books": 0,
        "deleted_file_bytes": 0,
        "gc_blobs_removed": 0,
        "saved_bytes": 0,
        "saved_raw_bytes": 0,
        "estimated_gc_blobs": 0,
        "estimated_saved_bytes": 0,
        "estimated_saved_raw_bytes": 0,
        "vacuumed": False,
        "library_size_after": None,
        "errors": [],
        "groups": [],
    }

    def emit(phase: str, processed: int, total: int, current: str = "") -> None:
        if progress_cb is None:
            return
        try:
            progress_cb(
                {
                    "phase": phase,
                    "processed": processed,
                    "total": total,
                    "current": current,
                }
            )
        except Exception:
            logger.debug("dedupe progress callback failed", exc_info=True)

    def record_skip(reason: str) -> None:
        report["groups_skipped"] += 1
        report["skip_reasons"][reason] = int(report["skip_reasons"].get(reason, 0) + 1)

    try:
        emit("recomputing", 0, 0, "重新计算重复分组…")
        with db.connect() as conn:
            recompute_duplicates(conn)
            grouped = _group_rows(conn)
        group_ids = sorted(grouped.keys())
        total_groups = len(group_ids)
        report["groups_total"] = total_groups
        emit("deduping", 0, total_groups, "")

        pending_actions: list[dict] = []
        total_planned_deleted = 0
        planned_delete_ids: set[int] = set()
        processed_groups = 0

        def flush_batch(actions: list[dict]) -> None:
            nonlocal total_planned_deleted
            if not actions:
                return
            if dry_run:
                for action in actions:
                    report["kept_books"] += 1
                    report["planned_deleted_books"] += len(action["delete_ids"])
                    report["deleted_file_bytes"] += action["deleted_file_bytes"]
                    planned_delete_ids.update(action["delete_ids"])
                return
            with db.connect() as conn:
                valid_actions: list[dict] = []
                for action in actions:
                    kept_id = action["kept_id"]
                    kept_row = conn.execute("SELECT * FROM books WHERE id=?", (kept_id,)).fetchone()
                    if kept_row is None:
                        record_skip("kept_book_missing")
                        continue
                    kept_book = dict(kept_row)
                    if not _verify_book_committed(conn, kept_book):
                        record_skip("kept_blob_missing")
                        continue
                    delete_ids = [int(x) for x in action["delete_ids"] if int(x) != kept_id]
                    if not delete_ids:
                        record_skip("no_duplicates_to_delete")
                        continue
                    # Never delete every member of a group.
                    existing_ids = {
                        int(r[0])
                        for r in conn.execute(
                            "SELECT id FROM books WHERE dup_group=?", (action["group_id"],)
                        )
                    }
                    remaining_after = existing_ids - set(delete_ids)
                    if not remaining_after:
                        record_skip("would_delete_last_copy")
                        continue
                    valid_actions.append({**action, "delete_ids": delete_ids})
                if not valid_actions:
                    return
                for action in valid_actions:
                    delete_ids = action["delete_ids"]
                    placeholders = ",".join("?" for _ in delete_ids)
                    link_cur = conn.execute(
                        f"DELETE FROM transfer_tokens WHERE book_id IN ({placeholders})",
                        delete_ids,
                    )
                    report["deleted_links"] += (
                        link_cur.rowcount if link_cur.rowcount is not None else 0
                    )
                    book_cur = conn.execute(
                        f"DELETE FROM books WHERE id IN ({placeholders})",
                        delete_ids,
                    )
                    deleted_count = (
                        book_cur.rowcount if book_cur.rowcount is not None else len(delete_ids)
                    )
                    report["deleted_books"] += deleted_count
                    report["planned_deleted_books"] += len(delete_ids)
                    report["deleted_file_bytes"] += action["deleted_file_bytes"]
                    report["kept_books"] += 1
                    conn.execute(
                        "UPDATE books SET dup_group=NULL, dup_reasons='[]', is_primary=1, "
                        "duplicate_of=NULL WHERE id=?",
                        (action["kept_id"],),
                    )
                total_planned_deleted += sum(len(a["delete_ids"]) for a in valid_actions)

        for index, group_id in enumerate(group_ids, start=1):
            members = grouped[group_id]
            if len(members) < 2:
                record_skip("single_member")
                processed_groups = index
                continue
            locked = group_has_locked_primary(members)
            ambiguous = is_ambiguous_group(members, margin=ai_margin)
            chosen_by_ai = False
            if locked:
                kept = select_primary(members)
            elif ai_configured and ambiguous:
                report["ai_ambiguous_groups"] += 1
                ranked = rank_members(members)
                valid_ids = {int(m["id"]) for m in members}
                cache_key = _ai_cache_key(group_id, members, settings)
                chosen_id: int | None = None
                with db.connect() as cache_conn:
                    chosen_id = _get_ai_cache(cache_conn, cache_key, valid_ids)
                if chosen_id is not None:
                    report["ai_cache_hits"] += 1
                else:
                    try:
                        report["ai_calls"] += 1
                        chosen_id = request_ai_choice(
                            group_id, members, settings, transport=ai_transport
                        )
                        report["ai_used_groups"] += 1
                        with db.connect() as cache_conn:
                            _set_ai_cache(
                                cache_conn,
                                cache_key,
                                group_id,
                                chosen_id,
                                str(settings.ai_model or ""),
                            )
                    except Exception as exc:
                        report["ai_errors"] += 1
                        if len(report["errors"]) < 50:
                            report["errors"].append(
                                {"group_id": group_id, "error": f"ai_fallback: {exc}"}
                            )
                        chosen_id = None
                if chosen_id is not None and chosen_id in valid_ids:
                    if chosen_id != int(ranked[0]["id"]):
                        chosen_by_ai = True
                    kept = next(m for m in members if int(m["id"]) == chosen_id)
                else:
                    kept = ranked[0]
            else:
                kept = rank_members(members)[0]

            extras = [m for m in members if int(m["id"]) != int(kept["id"])]
            if not extras:
                record_skip("no_extra_copy")
                processed_groups = index
                continue
            with db.connect() as verify_conn:
                verified = _verify_book_committed(verify_conn, kept)
            if not verified:
                record_skip("kept_blob_missing")
                processed_groups = index
                if include_groups and len(report["groups"]) < 200:
                    report["groups"].append(
                        {"group_id": group_id, "kept_id": int(kept["id"]), "skipped": "kept_blob_missing"}
                    )
                continue
            action = {
                "group_id": group_id,
                "kept_id": int(kept["id"]),
                "delete_ids": [int(m["id"]) for m in extras],
                "deleted_file_bytes": sum(max(0, int(m.get("file_size") or 0)) for m in extras),
                "chosen_by_ai": chosen_by_ai,
                "ambiguous": ambiguous,
                "locked": locked,
            }
            pending_actions.append(action)
            report["groups_processed"] += 1
            processed_groups = index
            if include_groups:
                report["groups"].append(
                    {
                        "group_id": group_id,
                        "kept": _book_brief(kept),
                        "kept_score": score_book(kept)["total"],
                        "deleted": [_book_brief(m) for m in extras],
                        "deleted_ids": action["delete_ids"],
                        "chosen_by_ai": chosen_by_ai,
                        "ambiguous": ambiguous,
                        "locked": locked,
                        "skipped": None,
                    }
                )
            if len(pending_actions) >= batch_size:
                flush_batch(pending_actions)
                pending_actions = []
                emit("deduping", index, total_groups, f"已处理 {index}/{total_groups} 组")
            elif index % 100 == 0:
                emit("deduping", index, total_groups, f"已处理 {index}/{total_groups} 组")

        if pending_actions:
            flush_batch(pending_actions)
            emit("deduping", total_groups, total_groups, f"已处理 {total_groups}/{total_groups} 组")

        print_total = report["groups_total"]
        emit("gc", print_total, print_total, "回收孤立内容…")
        if dry_run:
            with db.connect() as conn:
                estimate = _estimate_orphan_blobs(conn, planned_delete_ids)
            report["estimated_gc_blobs"] = estimate["deleted"]
            report["estimated_saved_bytes"] = estimate["stored_bytes"]
            report["estimated_saved_raw_bytes"] = estimate["raw_bytes"]
        else:
            with db.connect() as conn:
                gc_stats = gc_orphan_blobs_detailed(conn)
            report["gc_blobs_removed"] = gc_stats["deleted"]
            report["saved_bytes"] = gc_stats["stored_bytes"]
            report["saved_raw_bytes"] = gc_stats["raw_bytes"]
            if vacuum:
                emit("vacuum", print_total, print_total, "压缩书库容器…")
                vacuum_conn = sqlite3.connect(str(db.path), isolation_level=None, timeout=30.0)
                try:
                    vacuum_conn.execute("PRAGMA busy_timeout=30000")
                    vacuum_conn.execute("VACUUM")
                    vacuum_conn.execute("PRAGMA optimize")
                finally:
                    vacuum_conn.close()
                report["vacuumed"] = True
            report["library_size_after"] = db.path.stat().st_size if db.path.exists() else None

        report["status"] = "completed"
        report["finished_at"] = utcnow_iso()
        report["duration_seconds"] = round(time.time() - started, 3)
        with db.connect() as conn:
            conn.execute(
                "UPDATE dedupe_runs SET finished_at=?, status='completed', report_json=?, error=NULL WHERE id=?",
                (report["finished_at"], json.dumps(report, ensure_ascii=False), run_id),
            )
        return report
    except Exception as exc:
        report["status"] = "failed"
        report["error"] = str(exc)
        report["finished_at"] = utcnow_iso()
        report["duration_seconds"] = round(time.time() - started, 3)
        logger.exception("auto dedupe failed")
        try:
            with db.connect() as conn:
                conn.execute(
                    "UPDATE dedupe_runs SET finished_at=?, status='failed', report_json=?, error=? WHERE id=?",
                    (
                        report["finished_at"],
                        json.dumps(report, ensure_ascii=False),
                        str(exc),
                        run_id,
                    ),
                )
        except Exception:
            logger.exception("could not persist failed dedupe run")
        raise


class DedupeManager:
    def __init__(self, db: Database, settings: Settings, ai_transport=None):
        self.db = db
        self.settings = settings
        self.ai_transport = ai_transport
        self._state_lock = threading.Lock()
        self._running = False
        self._current: dict | None = None

    def is_running(self) -> bool:
        with self._state_lock:
            return self._running

    def current(self) -> dict | None:
        with self._state_lock:
            return dict(self._current) if self._current is not None else None

    def _run(self, dry_run: bool, vacuum: bool) -> dict:
        started_at = utcnow_iso()

        def progress(update: dict) -> None:
            with self._state_lock:
                if self._current is not None:
                    self._current.update(update)

        try:
            report = run_auto_dedupe(
                self.db,
                self.settings,
                dry_run=dry_run,
                vacuum=vacuum,
                ai_transport=self.ai_transport,
                progress_cb=progress,
            )
            with self._state_lock:
                self._current = {
                    "status": "completed",
                    "dry_run": bool(dry_run),
                    "started_at": started_at,
                    "finished_at": report.get("finished_at"),
                    "run_id": report.get("run_id"),
                    "report": report,
                }
                self._running = False
            return report
        except Exception as exc:
            with self._state_lock:
                self._current = {
                    "status": "failed",
                    "dry_run": bool(dry_run),
                    "started_at": started_at,
                    "finished_at": utcnow_iso(),
                    "error": str(exc),
                }
                self._running = False
            raise

    def start(self, *, dry_run: bool = False, vacuum: bool = False, sync: bool = False) -> dict:
        with self._state_lock:
            if self._running:
                raise DedupeAlreadyRunning
            self._running = True
            self._current = {
                "status": "running",
                "dry_run": bool(dry_run),
                "started_at": utcnow_iso(),
                "phase": "starting",
                "processed": 0,
                "total": 0,
                "current": "",
            }
        if sync:
            return self._run(dry_run, vacuum)
        thread = threading.Thread(
            target=self._run,
            args=(dry_run, vacuum),
            name="pc-library-dedupe",
            daemon=True,
        )
        thread.start()
        return {
            "status": "running",
            "dry_run": bool(dry_run),
            "started_at": self._current["started_at"],
        }


def dedupe_status(db: Database, manager: DedupeManager | None = None) -> dict:
    current = manager.current() if manager is not None else None
    if current and current.get("status") == "running":
        return current
    with db.connect() as conn:
        row = conn.execute(
            "SELECT * FROM dedupe_runs ORDER BY id DESC LIMIT 1"
        ).fetchone()
    if row is not None:
        report = _json_load(row["report_json"])
        return {
            "run_id": int(row["id"]),
            "status": row["status"],
            "dry_run": bool(row["dry_run"]),
            "started_at": row["started_at"],
            "finished_at": row["finished_at"],
            "error": row["error"],
            "report": report,
        }
    if current:
        return current
    return {"status": "idle", "run_id": None, "report": None}
