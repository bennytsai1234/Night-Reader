from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest

from app.storage import (
    compress_blob,
    get_blob_bytes,
    import_container,
    iter_blob_range,
    put_blob,
    validate_library_file,
)


def _init_db(path: Path) -> sqlite3.Connection:
    from app.db import SCHEMA

    conn = sqlite3.connect(path)
    conn.row_factory = sqlite3.Row
    conn.executescript(SCHEMA)
    return conn


def test_compression_policy_and_dedup(tmp_path: Path):
    conn = _init_db(tmp_path / "lib.nrlib")
    small = b"hi"
    codec, payload = compress_blob(small, "txt")
    assert codec == "store" and payload == small  # avoid growth on tiny text
    big = ("中文长文本测试，用于验证高压缩率。" * 2000).encode("utf-8")
    codec, payload = compress_blob(big, "txt")
    assert codec == "zstd" and len(payload) < len(big)
    codec2, payload2 = compress_blob(b"PK\x03\x04" + b"x" * 1000, "epub")
    assert codec2 == "store" and payload2 == b"PK\x03\x04" + b"x" * 1000  # already-compressed zip stored raw

    b1 = put_blob(conn, big, "txt")
    b2 = put_blob(conn, big, "txt")
    assert b1["hash"] == b2["hash"]
    assert conn.execute("SELECT COUNT(*) FROM blobs").fetchone()[0] == 1
    assert get_blob_bytes(conn, b1["hash"]) == big
    conn.commit()
    for start, length in ((0, 10), (5, 1000), (len(big) - 7, 7), (len(big) + 5, 10)):
        got = b"".join(iter_blob_range(tmp_path / "lib.nrlib", b1["hash"], start, length))
        assert got == big[start:start + length]
    conn.close()


def test_container_validation_and_import_refuses_overwrite(tmp_path: Path):
    bad = tmp_path / "bad.nrlib"
    bad.write_bytes(b"not sqlite")
    with pytest.raises((ValueError, sqlite3.DatabaseError, OSError)):
        validate_library_file(bad)

    src = tmp_path / "src.nrlib"
    conn = _init_db(src)
    blob = put_blob(conn, "内容".encode("utf-8"), "txt")
    conn.execute(
        "INSERT INTO books (title, author, format, file_path, source_path, sha256, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?)",
        ("书", "", "txt", "virtual", "virtual", blob["hash"], "now", "now"),
    )
    conn.commit()
    conn.close()
    stats = validate_library_file(src)
    assert stats["books"] == 1 and stats["single_file"] is True

    dst = tmp_path / "copy.nrlib"
    imported = import_container(src, dst)
    assert imported["books"] == 1 and dst.is_file()
    with pytest.raises(FileExistsError):
        import_container(src, dst)
    overwritten = import_container(src, dst, overwrite=True)
    assert overwritten["books"] == 1
