from __future__ import annotations

"""Safe deletion of source files after their content is committed and verified."""

import os
import sqlite3
import time
from pathlib import Path

from .storage import blob_exists


def _within(path: Path, root: Path) -> bool:
    try:
        return os.path.commonpath([str(path.resolve()), str(root.resolve())]) == str(root.resolve())
    except (OSError, ValueError):
        return False


def delete_original(
    path: Path,
    roots: list[Path],
    data_dir: Path,
) -> tuple[bool, str | None]:
    """Unlink a source file only when it is a regular file inside a scan root."""
    target = Path(path)
    try:
        if target.is_symlink() or not target.exists() or not target.is_file():
            return False, "not_a_regular_file"
        resolved = target.resolve()
        if not roots or not any(_within(resolved, root) for root in roots):
            return False, "outside_scan_roots"
        if _within(resolved, data_dir):
            return False, "inside_data_dir"
    except OSError as exc:
        return False, str(exc)
    last_error: str | None = None
    for attempt in range(2):
        try:
            target.unlink()
            return True, None
        except FileNotFoundError:
            return True, None
        except OSError as exc:
            last_error = str(exc)
            if attempt == 0:
                time.sleep(0.15)
    return False, last_error or "unlink_failed"


def record_deletion(
    report: dict,
    *,
    path: Path,
    size: int,
    ok: bool,
    error: str | None = None,
) -> None:
    if ok:
        report["deleted_files"] = int(report.get("deleted_files") or 0) + 1
        report["deleted_bytes"] = int(report.get("deleted_bytes") or 0) + max(0, int(size or 0))
        return
    report.setdefault("delete_errors", []).append(
        {"path": str(path), "error": error or "unlink_failed"}
    )


def verify_book_committed(conn: sqlite3.Connection, file_key: str, digest: str) -> bool:
    row = conn.execute("SELECT sha256 FROM books WHERE file_path=?", (file_key,)).fetchone()
    if row is None:
        return False
    if row["sha256"] != digest:
        return False
    return blob_exists(conn, digest)
