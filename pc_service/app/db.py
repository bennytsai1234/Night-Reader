from __future__ import annotations

import sqlite3
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path
from typing import Iterator

SCHEMA = """
CREATE TABLE IF NOT EXISTS folders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    path TEXT NOT NULL UNIQUE,
    added_at TEXT NOT NULL,
    last_scanned_at TEXT
);

CREATE TABLE IF NOT EXISTS books (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    folder_id INTEGER REFERENCES folders(id) ON DELETE SET NULL,
    title TEXT NOT NULL,
    author TEXT NOT NULL DEFAULT '',
    intro TEXT NOT NULL DEFAULT '',
    cover_path TEXT,
    cover_mime TEXT,
    cover_hash TEXT,
    word_count INTEGER NOT NULL DEFAULT 0,
    status TEXT NOT NULL DEFAULT 'unknown',
    status_locked INTEGER NOT NULL DEFAULT 0,
    status_source TEXT NOT NULL DEFAULT 'unknown',
    category TEXT NOT NULL DEFAULT '未分类',
    category_locked INTEGER NOT NULL DEFAULT 0,
    category_source TEXT NOT NULL DEFAULT 'default',
    tags TEXT NOT NULL DEFAULT '[]',
    format TEXT NOT NULL,
    original_ext TEXT NOT NULL DEFAULT '',
    file_path TEXT NOT NULL UNIQUE,
    source_path TEXT NOT NULL,
    source_archive TEXT,
    archive_chain TEXT NOT NULL DEFAULT '[]',
    file_size INTEGER NOT NULL DEFAULT 0,
    file_mtime REAL NOT NULL DEFAULT 0,
    sha256 TEXT NOT NULL,
    text_fingerprint TEXT,
    norm_title TEXT NOT NULL DEFAULT '',
    norm_author TEXT NOT NULL DEFAULT '',
    metadata TEXT NOT NULL DEFAULT '{}',
    upload_state TEXT NOT NULL DEFAULT 'ready',
    upload_note TEXT NOT NULL DEFAULT '',
    converted_path TEXT,
    converted_sha256 TEXT,
    converted_size INTEGER,
    dup_group TEXT,
    dup_reasons TEXT NOT NULL DEFAULT '[]',
    is_primary INTEGER NOT NULL DEFAULT 1,
    duplicate_of INTEGER,
    primary_locked INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_books_sha256 ON books(sha256);
CREATE INDEX IF NOT EXISTS idx_books_fingerprint ON books(text_fingerprint);
CREATE INDEX IF NOT EXISTS idx_books_norm_title ON books(norm_title);
CREATE INDEX IF NOT EXISTS idx_books_dup_group ON books(dup_group);
CREATE INDEX IF NOT EXISTS idx_books_category ON books(category);
CREATE INDEX IF NOT EXISTS idx_books_format ON books(format);
CREATE INDEX IF NOT EXISTS idx_books_status ON books(status);
CREATE INDEX IF NOT EXISTS idx_books_source_path ON books(source_path);
CREATE INDEX IF NOT EXISTS idx_books_folder ON books(folder_id);

CREATE TABLE IF NOT EXISTS scans (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    started_at TEXT NOT NULL,
    finished_at TEXT,
    status TEXT NOT NULL DEFAULT 'running',
    folder_ids TEXT NOT NULL DEFAULT '[]',
    report_json TEXT,
    error TEXT
);

CREATE TABLE IF NOT EXISTS dedupe_runs (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    started_at TEXT NOT NULL,
    finished_at TEXT,
    status TEXT NOT NULL DEFAULT 'running',
    dry_run INTEGER NOT NULL DEFAULT 0,
    report_json TEXT,
    error TEXT
);

CREATE TABLE IF NOT EXISTS dedupe_ai_cache (
    cache_key TEXT PRIMARY KEY,
    group_id TEXT NOT NULL,
    chosen_id INTEGER NOT NULL,
    model TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS transfer_tokens (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    token_hash TEXT NOT NULL UNIQUE,
    book_id INTEGER NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    base_url TEXT NOT NULL,
    created_at REAL NOT NULL,
    expires_at REAL NOT NULL,
    used_at REAL
);

CREATE INDEX IF NOT EXISTS idx_tokens_book ON transfer_tokens(book_id);
CREATE INDEX IF NOT EXISTS idx_tokens_expires ON transfer_tokens(expires_at);

CREATE TABLE IF NOT EXISTS blobs (
    hash TEXT PRIMARY KEY,
    codec TEXT NOT NULL DEFAULT 'store',
    raw_size INTEGER NOT NULL,
    stored_size INTEGER NOT NULL,
    data BLOB NOT NULL,
    created_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS archive_cache (
    archive_path TEXT PRIMARY KEY,
    archive_sha256 TEXT NOT NULL,
    cache_key TEXT NOT NULL,
    report_json TEXT NOT NULL,
    entries_json TEXT NOT NULL,
    updated_at TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_blobs_stats ON blobs(codec, raw_size, stored_size);
"""


def utcnow_iso() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


class Database:
    def __init__(self, path: Path | str):
        self.path = Path(path)

    def init(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self.connect() as conn:
            conn.executescript(SCHEMA)
            columns = {row[1] for row in conn.execute("PRAGMA table_info(books)")}
            if "cover_hash" not in columns:
                conn.execute("ALTER TABLE books ADD COLUMN cover_hash TEXT")
            conn.execute(
                "UPDATE scans SET status='interrupted', finished_at=?, "
                "error=COALESCE(error, '服务重启，上次扫描已中断') WHERE status='running'",
                (utcnow_iso(),),
            )
            conn.execute(
                "UPDATE dedupe_runs SET status='interrupted', finished_at=?, "
                "error=COALESCE(error, '服务重启，上次去重已中断') WHERE status='running'",
                (utcnow_iso(),),
            )
            conn.commit()
            conn.execute("PRAGMA user_version = 2")

    @contextmanager
    def connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(str(self.path), timeout=15.0)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        conn.execute("PRAGMA busy_timeout = 15000")
        # DELETE journaling: after every commit the library is exactly one file.
        # WAL mode would leave -wal/-shm sidecars and break portable file copies.
        try:
            conn.execute("PRAGMA journal_mode = DELETE")
        except sqlite3.OperationalError:
            pass
        try:
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()


def row_to_dict(row: sqlite3.Row | None) -> dict | None:
    if row is None:
        return None
    return {key: row[key] for key in row.keys()}
