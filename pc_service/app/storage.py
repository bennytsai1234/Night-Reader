from __future__ import annotations

"""Single-file .nrlib container storage.

The whole library lives in one SQLite database file (default
``<data-dir>/library.nrlib``).  Book contents, covers and converted EPUBs are
stored as content-addressed blobs keyed by SHA-256 inside the ``blobs`` table.
Text-like formats are compressed with zstd (legacy xz blobs are still readable); already-compressed containers
(EPUB/ZIP/CBZ/PDF/DOCX/MOBI images) are stored as-is to avoid wasted CPU and
double compression.
"""

import hashlib
import io
import lzma
import os
import shutil
import sqlite3
import tempfile
from pathlib import Path

from .db import utcnow_iso

try:  # bundled with py7zr; a backport of Python 3.14's compression.zstd
    from backports import zstd as _zstd
except Exception:  # pragma: no cover - fall back to xz when unavailable
    _zstd = None

TEXT_CODEC_FORMATS = {"txt", "fb2"}
XZ_PRESET = 9 | lzma.PRESET_EXTREME
STREAM_CHUNK = 64 * 1024


def _env_zstd_level() -> int:
    raw = os.environ.get("PC_SERVICE_ZSTD_LEVEL", "").strip()
    try:
        level = int(raw) if raw else 6
    except ValueError:
        level = 6
    return max(1, min(int(level), 22))


ZSTD_LEVEL = _env_zstd_level()


def choose_codec(fmt: str) -> str:
    if str(fmt or "").lower() not in TEXT_CODEC_FORMATS:
        return "store"
    return "zstd" if _zstd is not None else "xz"


def compress_blob(data: bytes, fmt: str, *, zstd_level: int | None = None) -> tuple[str, bytes]:
    desired = choose_codec(fmt)
    if desired == "store":
        return "store", data
    if desired == "zstd":
        compressed = _zstd.compress(data, int(zstd_level if zstd_level is not None else ZSTD_LEVEL))
        if len(compressed) >= len(data):
            return "store", data
        return "zstd", compressed
    compressed = lzma.compress(data, format=lzma.FORMAT_XZ, preset=XZ_PRESET)
    if len(compressed) >= len(data):
        return "store", data
    return "xz", compressed


def decompress_blob(codec: str, data: bytes) -> bytes:
    if codec == "store":
        return bytes(data)
    if codec == "xz":
        return lzma.decompress(bytes(data), format=lzma.FORMAT_XZ)
    if codec == "zstd":
        if _zstd is None:
            raise ValueError("zstd codec unavailable")
        return _zstd.decompress(bytes(data))
    raise ValueError(f"unsupported blob codec: {codec}")


def put_blob_payload(
    conn: sqlite3.Connection,
    digest: str,
    codec: str,
    raw_size: int,
    payload: bytes | memoryview,
) -> dict:
    """Insert a pre-compressed blob (used by the parallel scanner)."""
    existing = conn.execute(
        "SELECT hash, codec, raw_size, stored_size FROM blobs WHERE hash=?", (digest,)
    ).fetchone()
    if existing is not None:
        return _blob_row(existing)
    conn.execute(
        """INSERT OR IGNORE INTO blobs (hash, codec, raw_size, stored_size, data, created_at)
           VALUES (?, ?, ?, ?, ?, ?)""",
        (digest, codec, int(raw_size), len(payload), sqlite3.Binary(payload), utcnow_iso()),
    )
    row = conn.execute(
        "SELECT hash, codec, raw_size, stored_size FROM blobs WHERE hash=?", (digest,)
    ).fetchone()
    return _blob_row(row)


def _blob_row(row) -> dict:
    return {
        "hash": row["hash"],
        "codec": row["codec"],
        "raw_size": int(row["raw_size"]),
        "stored_size": int(row["stored_size"]),
    }


def put_blob(conn: sqlite3.Connection, data: bytes, fmt: str = "", *, hash_value: str | None = None) -> dict:
    """Insert content-addressed blob; returns metadata. Dedup by SHA-256."""
    digest = hash_value or hashlib.sha256(data).hexdigest()
    existing = conn.execute(
        "SELECT hash, codec, raw_size, stored_size FROM blobs WHERE hash=?", (digest,)
    ).fetchone()
    if existing is not None:
        return _blob_row(existing)
    codec, payload = compress_blob(data, fmt)
    conn.execute(
        """INSERT OR IGNORE INTO blobs (hash, codec, raw_size, stored_size, data, created_at)
           VALUES (?, ?, ?, ?, ?, ?)""",
        (digest, codec, len(data), len(payload), sqlite3.Binary(payload), utcnow_iso()),
    )
    row = conn.execute(
        "SELECT hash, codec, raw_size, stored_size FROM blobs WHERE hash=?", (digest,)
    ).fetchone()
    return _blob_row(row)


def store_file(conn: sqlite3.Connection, path: Path, fmt: str = "") -> dict:
    data = Path(path).read_bytes()
    return put_blob(conn, data, fmt)


def blob_exists(conn: sqlite3.Connection, digest: str | None) -> bool:
    if not digest:
        return False
    row = conn.execute("SELECT 1 FROM blobs WHERE hash=?", (digest,)).fetchone()
    return row is not None


def get_blob_info(conn: sqlite3.Connection, digest: str) -> dict | None:
    row = conn.execute(
        "SELECT hash, codec, raw_size, stored_size FROM blobs WHERE hash=?", (digest,)
    ).fetchone()
    return _blob_row(row) if row is not None else None


def get_blob_bytes(conn: sqlite3.Connection, digest: str) -> bytes:
    row = conn.execute("SELECT codec, data FROM blobs WHERE hash=?", (digest,)).fetchone()
    if row is None:
        raise KeyError(digest)
    return decompress_blob(row["codec"], row["data"])


def gc_orphan_blobs_detailed(conn: sqlite3.Connection) -> dict:
    # Read only hashes (covering primary-key index) instead of scanning the
    # multi-gigabyte blob data pages for a correlated NOT EXISTS subquery.
    referenced: set[str] = set()
    for row in conn.execute(
        "SELECT sha256, converted_sha256, cover_hash FROM books"
    ):
        for value in row:
            if value:
                referenced.add(str(value))
    orphans: list[tuple[str, int, int]] = []
    for row in conn.execute("SELECT hash, raw_size, stored_size FROM blobs"):
        digest = str(row[0])
        if digest not in referenced:
            orphans.append((digest, int(row[1] or 0), int(row[2] or 0)))
    deleted = 0
    for start in range(0, len(orphans), 500):
        chunk = orphans[start:start + 500]
        hashes = [item[0] for item in chunk]
        cur = conn.execute(
            "DELETE FROM blobs WHERE hash IN (%s)" % ",".join("?" for _ in hashes), hashes
        )
        deleted += cur.rowcount if cur.rowcount is not None else 0
    return {
        "deleted": deleted,
        "stored_bytes": sum(item[2] for item in orphans),
        "raw_bytes": sum(item[1] for item in orphans),
    }


def gc_orphan_blobs(conn: sqlite3.Connection) -> int:
    return int(gc_orphan_blobs_detailed(conn)["deleted"])


def iter_blob_range(db_path: Path | str, digest: str, start: int = 0, length: int | None = None):
    """Yield raw (decompressed) bytes of [start, start+length) without loading whole blob."""
    conn = sqlite3.connect(str(db_path))
    try:
        conn.execute("PRAGMA busy_timeout=5000")
        row = conn.execute(
            "SELECT rowid, codec, raw_size, stored_size FROM blobs WHERE hash=?", (digest,)
        ).fetchone()
        if row is None:
            raise KeyError(digest)
        rowid, codec, raw_size, _stored_size = row
        start = max(0, int(start))
        end = int(raw_size) if length is None else min(int(raw_size), start + int(length))
        if start >= end:
            return
        blob = conn.blobopen("blobs", "data", int(rowid), readonly=True)
        try:
            if codec == "store":
                blob.seek(start)
                remaining = end - start
                while remaining > 0:
                    chunk = blob.read(min(STREAM_CHUNK, remaining))
                    if not chunk:
                        break
                    remaining -= len(chunk)
                    yield chunk
                return
            if codec == "zstd":
                if _zstd is None:
                    raise ValueError("zstd codec unavailable")
                blob.seek(0)
                compressed = blob.read(int(_stored_size) + 16)
                reader = _zstd.ZstdFile(io.BytesIO(compressed), "rb")
                try:
                    skip = start
                    remaining = end - start
                    while skip > 0:
                        chunk = reader.read(min(STREAM_CHUNK, skip))
                        if not chunk:
                            break
                        skip -= len(chunk)
                    while remaining > 0:
                        chunk = reader.read(min(STREAM_CHUNK, remaining))
                        if not chunk:
                            break
                        remaining -= len(chunk)
                        yield chunk
                    if remaining > 0:
                        raise IOError("blob decompressed size mismatch")
                finally:
                    reader.close()
                return
            if codec != "xz":
                raise ValueError(f"unsupported blob codec: {codec}")
            decoder = lzma.LZMADecompressor(format=lzma.FORMAT_XZ)
            skip = start
            remaining = end - start
            blob.seek(0)
            while not decoder.eof:
                compressed = blob.read(16 * 1024)
                if not compressed:
                    break
                out = decoder.decompress(compressed)
                if not out:
                    continue
                if skip:
                    if len(out) <= skip:
                        skip -= len(out)
                        continue
                    out = out[skip:]
                    skip = 0
                if len(out) > remaining:
                    out = out[:remaining]
                if out:
                    yield out
                    remaining -= len(out)
                if remaining <= 0:
                    break
            if remaining > 0:
                raise IOError("blob decompressed size mismatch")
        finally:
            blob.close()
    finally:
        conn.close()


def library_stats(conn: sqlite3.Connection, db_path: Path | str) -> dict:
    path = Path(db_path)
    row = conn.execute(
        """SELECT COUNT(*) AS blobs, COALESCE(SUM(raw_size),0) AS raw_bytes,
                  COALESCE(SUM(stored_size),0) AS stored_bytes FROM blobs"""
    ).fetchone()
    book_count = conn.execute("SELECT COUNT(*) FROM books").fetchone()[0]
    codecs = []
    for r in conn.execute(
        "SELECT codec, COUNT(*) AS count, COALESCE(SUM(raw_size),0) AS raw_bytes, "
        "COALESCE(SUM(stored_size),0) AS stored_bytes FROM blobs GROUP BY codec"
    ):
        codecs.append(
            {
                "codec": r["codec"],
                "count": int(r["count"]),
                "raw_bytes": int(r["raw_bytes"]),
                "stored_bytes": int(r["stored_bytes"]),
            }
        )
    raw_bytes = int(row["raw_bytes"] or 0)
    stored_bytes = int(row["stored_bytes"] or 0)
    ratio = (raw_bytes / stored_bytes) if stored_bytes else 1.0
    savings = raw_bytes - stored_bytes
    sidecars = {
        suffix: path.with_name(path.name + suffix).exists()
        for suffix in ("-wal", "-shm", "-journal")
    }
    journal_mode = str(conn.execute("PRAGMA journal_mode").fetchone()[0]).lower()
    return {
        "container_path": str(path),
        "container_name": path.name,
        "container_format": "nrlib-sqlite-v1",
        "container_size": path.stat().st_size if path.exists() else 0,
        "journal_mode": journal_mode,
        "sidecar_files": sidecars,
        "single_file": not any(sidecars.values()) and journal_mode != "wal",
        "books": int(book_count),
        "blobs": int(row["blobs"] or 0),
        "raw_bytes": raw_bytes,
        "stored_bytes": stored_bytes,
        "saved_bytes": savings,
        "compression_ratio": round(ratio, 3),
        "savings_percent": round((savings / raw_bytes * 100.0) if raw_bytes else 0.0, 1),
        "codecs": codecs,
    }


def snapshot_database(db_path: Path | str, target: Path | str) -> dict:
    """Create a compact, self-contained single-file snapshot using VACUUM INTO."""
    source = Path(db_path)
    dest = Path(target)
    if not source.is_file():
        raise FileNotFoundError(str(source))
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.resolve() == source.resolve():
        raise ValueError("snapshot target must differ from the live library")
    if dest.exists():
        raise FileExistsError(str(dest))
    with tempfile.NamedTemporaryFile(prefix=dest.name + ".", suffix=".tmp", dir=str(dest.parent), delete=False) as tmp:
        tmp_path = Path(tmp.name)
    tmp_path.unlink(missing_ok=True)
    conn = sqlite3.connect(str(source), isolation_level=None)
    try:
        conn.execute("PRAGMA busy_timeout=5000")
        conn.execute("VACUUM INTO ?", (str(tmp_path),))
    finally:
        conn.close()
    validate_library_file(tmp_path)
    tmp_path.replace(dest)
    return {"path": str(dest), "size": dest.stat().st_size}


def compact_database(db_path: Path | str) -> dict:
    """Remove orphan blobs, compact free pages and re-check integrity."""
    path = Path(db_path)
    conn = sqlite3.connect(str(path), isolation_level=None)
    try:
        conn.execute("PRAGMA busy_timeout=5000")
        try:
            conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        except sqlite3.OperationalError:
            pass
        conn.execute("BEGIN IMMEDIATE")
        removed = gc_orphan_blobs(conn)
        conn.execute("COMMIT")
        conn.execute("VACUUM")
        conn.execute("PRAGMA optimize")
        check = conn.execute("PRAGMA integrity_check").fetchone()[0]
    finally:
        conn.close()
    if str(check).lower() != "ok":
        raise IOError(f"integrity check failed: {check}")
    with sqlite3.connect(str(path)) as read_conn:
        read_conn.row_factory = sqlite3.Row
        stats = library_stats(read_conn, path)
    stats["orphan_blobs_removed"] = removed
    return stats


def validate_library_file(path: Path | str) -> dict:
    """Validate that *path* is an intact container with required tables."""
    container = Path(path)
    if not container.is_file():
        raise FileNotFoundError(str(container))
    conn = sqlite3.connect(str(container))
    conn.row_factory = sqlite3.Row
    try:
        check = conn.execute("PRAGMA integrity_check").fetchone()[0]
        if str(check).lower() != "ok":
            raise ValueError(f"invalid container integrity: {check}")
        tables = {
            row[0]
            for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
        }
        missing = {"books", "blobs", "folders", "scans", "transfer_tokens"} - tables
        if missing:
            raise ValueError(f"not a Night Reader library container (missing {sorted(missing)})")
        return library_stats(conn, container)
    finally:
        conn.close()


def import_container(source: Path | str, target: Path | str, *, overwrite: bool = False) -> dict:
    """Copy a portable .nrlib container to a new location after validation."""
    src = Path(source)
    dst = Path(target)
    validate_library_file(src)
    if src.resolve() == dst.resolve():
        raise ValueError("source and target container are the same file")
    if dst.exists() and not overwrite:
        raise FileExistsError(str(dst))
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_name(dst.name + ".import.tmp")
    tmp.unlink(missing_ok=True)
    shutil.copyfile(src, tmp)
    try:
        stats = validate_library_file(tmp)
        os_replace = Path.replace
        os_replace(tmp, dst)
        return {"path": str(dst), "size": dst.stat().st_size, "books": stats["books"]}
    finally:
        tmp.unlink(missing_ok=True)
