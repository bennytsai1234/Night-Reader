from __future__ import annotations

import hashlib
import shutil
import sqlite3
import zipfile
from pathlib import Path

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.storage import iter_blob_range, validate_library_file
from conftest import PNG_BYTES, make_cbz, make_epub


def _build_text() -> str:
    return ("第一章 少年踏上修炼之路，斗气大陆，强者为尊。" * 400 + "\n") * 4


def _scan_library(client: TestClient, folder: Path) -> dict:
    assert client.post("/api/folders", json={"path": str(folder)}).status_code == 201
    resp = client.post("/api/scan?sync=true")
    assert resp.status_code == 200, resp.text
    payload = resp.json()
    assert payload["status"] == "completed"
    return payload["report"]


def _all_files(root: Path) -> list[str]:
    return sorted(str(p.relative_to(root)) for p in root.rglob("*") if p.is_file())


def test_single_file_compression_dedup_cover_and_portability(tmp_path: Path):
    root = tmp_path / "books"
    root.mkdir()
    text = _build_text()
    novel = root / "长夜行.txt"
    novel.write_bytes(text.encode("utf-8"))
    copy = root / "长夜行副本.txt"
    copy.write_bytes(text.encode("utf-8"))
    epub = root / "星海.epub"
    make_epub(epub, title="星海", author="作者甲", description="星际远航。", subjects=["科幻"], text="舰队启航。" * 50)
    cbz = root / "漫画.cbz"
    make_cbz(cbz, title="漫画", pages=2)
    pack = root / "pack.zip"
    with zipfile.ZipFile(pack, "w") as zf:
        zf.writestr("archive_book.txt", "压缩包里的历史故事。" * 100)

    originals = {p.name: p.read_bytes() for p in (novel, copy, epub, cbz, pack)}
    settings = Settings(data_dir=tmp_path / "data", public_base_url="http://192.168.1.50:8765")
    settings.ensure_dirs()
    app = create_app(settings)
    client = TestClient(app)
    report = _scan_library(client, root)

    # Every book is inside one container; no extracted/covers/converted trees, no SQLite sidecars.
    data_files = _all_files(settings.data_dir)
    assert data_files == ["library.nrlib"], data_files
    for suffix in ("-wal", "-shm", "-journal"):
        assert not settings.db_path.with_name(settings.db_path.name + suffix).exists()

    storage = report["storage"]
    assert storage["raw_bytes"] > storage["stored_bytes"]
    assert storage["savings_percent"] > 0
    assert storage["blob_count"] == 8  # 2 deduped txt + epub + cbz + archive txt + 3 generated covers
    info = client.get("/api/library/info").json()
    assert info["single_file"] is True
    assert info["journal_mode"] == "delete"
    assert info["container_format"] == "nrlib-sqlite-v1"
    codecs = {c["codec"]: c for c in info["codecs"]}
    assert codecs["zstd"]["count"] == 2
    assert codecs["store"]["count"] >= 5

    conn = sqlite3.connect(settings.db_path)
    conn.row_factory = sqlite3.Row
    books = {r["title"]: dict(r) for r in conn.execute("SELECT * FROM books")}
    blobs = {r["hash"]: dict(r) for r in conn.execute("SELECT * FROM blobs")}
    # Same content stored once (content-addressed) and compressed as zstd for text.
    assert books["长夜行"]["sha256"] == books["长夜行副本"]["sha256"]
    txt_blob = blobs[books["长夜行"]["sha256"]]
    assert txt_blob["codec"] == "zstd"
    assert txt_blob["stored_size"] < txt_blob["raw_size"] / 5
    assert blobs[books["星海"]["sha256"]]["codec"] == "store"
    assert blobs[books["星海"]["sha256"]]["stored_size"] == blobs[books["星海"]["sha256"]]["raw_size"]
    assert blobs[books["漫画"]["sha256"]]["codec"] == "store"
    # Covers live in the container as blobs too.
    assert books["星海"]["cover_hash"] and books["星海"]["cover_path"] is None
    assert blobs[books["星海"]["cover_hash"]]["raw_size"] > 0
    conn.close()

    cover = client.get(f"/api/books/{books['星海']['id']}/cover")
    assert cover.status_code == 200
    assert cover.content == PNG_BYTES

    # Originals untouched.
    for name, data in originals.items():
        path = root / name
        assert path.exists() and path.read_bytes() == data

    # Copy ONLY the single container file to a new location; it must open and serve
    # original bytes (decompressing xz text via decompression streaming) without any source files.
    portable = tmp_path / "usb"
    portable.mkdir()
    portable_lib = portable / "library.nrlib"
    shutil.copyfile(settings.db_path, portable_lib)
    s2 = Settings(
        data_dir=tmp_path / "new-pc-data",
        library_path=portable_lib,
        public_base_url="http://192.168.1.60:8765",
    )
    s2.ensure_dirs()
    c2 = TestClient(create_app(s2))
    items = {b["title"]: b for b in c2.get("/api/books?page_size=100").json()["items"]}
    assert set(items) == {"长夜行", "长夜行副本", "星海", "漫画", "archive_book"}
    assert c2.get(f"/api/books/{items['星海']['id']}/cover").content == PNG_BYTES
    tok = c2.post(f"/api/books/{items['长夜行']['id']}/transfer-token").json()
    dl = c2.get(f"/api/transfer/{tok['token']}")
    assert dl.status_code == 200
    assert dl.content == text.encode("utf-8")
    tok_cbz = c2.post(f"/api/books/{items['漫画']['id']}/transfer-token").json()
    assert c2.get(f"/api/transfer/{tok_cbz['token']}").content == originals["漫画.cbz"]


def test_snapshot_and_compact_api(tmp_path: Path):
    lib = tmp_path / "books"
    lib.mkdir()
    (lib / "snapbook.txt").write_bytes(_build_text().encode("utf-8"))
    settings = Settings(data_dir=tmp_path / "data", public_base_url="http://192.168.1.50:8765")
    settings.ensure_dirs()
    client = TestClient(create_app(settings))
    _scan_library(client, lib)

    bad = client.post("/api/library/snapshot", json={"name": "../evil.nrlib"})
    assert bad.status_code in (200, 422)  # Path.name strips traversal; must stay in snapshots dir
    if bad.status_code == 200:
        assert Path(bad.json()["path"]).parent == settings.snapshots_dir.resolve()

    snap = client.post("/api/library/snapshot", json={"name": "backup.nrlib"})
    assert snap.status_code == 200, snap.text
    snap_path = Path(snap.json()["path"])
    assert snap_path.parent == settings.snapshots_dir.resolve()
    assert snap_path.is_file()
    stats = validate_library_file(snap_path)
    assert stats["single_file"] is True and stats["books"] == 1

    dup = client.post("/api/library/snapshot", json={"name": "backup.nrlib"})
    assert dup.status_code == 409

    # Snapshot opens on another PC on its own.
    s2 = Settings(data_dir=tmp_path / "pc2", library_path=snap_path, public_base_url="http://192.168.1.61:8765")
    s2.ensure_dirs()
    c2 = TestClient(create_app(s2))
    items = c2.get("/api/books").json()["items"]
    assert len(items) == 1 and items[0]["title"] == "snapbook"
    tok = c2.post(f"/api/books/{items[0]['id']}/transfer-token").json()
    assert c2.get(f"/api/transfer/{tok['token']}").content == _build_text().encode("utf-8")

    compact = client.post("/api/library/compact")
    assert compact.status_code == 200, compact.text
    assert compact.json()["ok"] is True
    assert validate_library_file(settings.db_path)["single_file"] is True
    assert not settings.db_path.with_name(settings.db_path.name + "-journal").exists()


def test_archive_cache_and_changed_archive_gc(tmp_path: Path):
    lib = tmp_path / "books"
    lib.mkdir()
    archive = lib / "合集.zip"
    with zipfile.ZipFile(archive, "w") as zf:
        zf.writestr("保留书.txt", "保留书正文。" * 30)
        zf.writestr("旧书.txt", "旧书正文，唯一内容。" * 30)
    settings = Settings(data_dir=tmp_path / "data", public_base_url="http://192.168.1.50:8765")
    settings.ensure_dirs()
    client = TestClient(create_app(settings))
    _scan_library(client, lib)
    assert client.get("/api/books").json()["total"] == 2
    assert _all_files(settings.data_dir) == ["library.nrlib"]

    # Unchanged archive rescan uses the DB extraction cache and does not re-extract.
    second = client.post("/api/scan?sync=true").json()["report"]
    assert second["archive_cache_hits"] == 1
    assert second["books_from_archives"] == 2
    assert client.get("/api/books").json()["total"] == 2

    # Replace old book with a new one inside the archive.
    with zipfile.ZipFile(archive, "w") as zf:
        zf.writestr("保留书.txt", "保留书正文。" * 30)
        zf.writestr("新书.txt", "新书正文，新的内容。" * 30)
    third = client.post("/api/scan?sync=true").json()["report"]
    assert third["books_removed"] == 1
    titles = sorted(b["title"] for b in client.get("/api/books").json()["items"])
    assert titles == ["保留书", "新书"]
    conn = sqlite3.connect(settings.db_path)
    blob_count = conn.execute("SELECT COUNT(*) FROM blobs").fetchone()[0]
    hashes = {r[0] for r in conn.execute("SELECT sha256 FROM books")}
    stored = {r[0] for r in conn.execute("SELECT hash FROM blobs")}
    conn.close()
    # Orphan blob from the removed member was garbage-collected; covers stay referenced.
    assert blob_count <= len(hashes) + 2
    assert len(stored) == blob_count
    assert len(hashes) == 2


def test_manage_cli_snapshot_import_info_verify_compact(tmp_path: Path):
    import json
    import subprocess
    import sys

    pc_dir = Path(__file__).resolve().parents[1]
    lib = tmp_path / "books"
    lib.mkdir()
    (lib / "cli书.txt").write_bytes(_build_text().encode("utf-8"))
    settings = Settings(data_dir=tmp_path / "data", public_base_url="http://192.168.1.50:8765")
    settings.ensure_dirs()
    client = TestClient(create_app(settings))
    _scan_library(client, lib)

    def run_manage(*args: str, check: bool = True) -> dict:
        proc = subprocess.run(
            [sys.executable, str(pc_dir / "manage.py"), *args],
            cwd=str(pc_dir), capture_output=True, text=True, timeout=60,
        )
        if check:
            assert proc.returncode == 0, f"stdout={proc.stdout}\nstderr={proc.stderr}"
        return json.loads(proc.stdout)

    info = run_manage("info", "--library", str(settings.db_path))
    assert info["ok"] and info["books"] == 1 and info["blobs"] >= 1
    verified = run_manage("verify", "--library", str(settings.db_path))
    assert verified["ok"] and verified["single_file"] is True

    exported = run_manage("export", "--library", str(settings.db_path), "--out", str(tmp_path / "exported.nrlib"))
    assert exported["ok"]
    exported_path = Path(exported["path"])
    assert exported_path.is_file()

    # Import the container to a brand-new PC location and open it there.
    target = tmp_path / "newpc" / "library.nrlib"
    imported = run_manage("import", "--library", str(target), "--from", str(exported_path))
    assert imported["ok"] and imported["books"] == 1
    again = run_manage("import", "--library", str(target), "--from", str(exported_path), check=False)
    assert again["ok"] is False  # refuses overwrite without --overwrite
    compacted = run_manage("compact", "--library", str(target))
    assert compacted["ok"] and compacted["single_file"] is True

    s2 = Settings(data_dir=tmp_path / "pc2-data", library_path=target, public_base_url="http://192.168.1.62:8765")
    s2.ensure_dirs()
    c2 = TestClient(create_app(s2))
    items = c2.get("/api/books").json()["items"]
    assert len(items) == 1 and items[0]["title"] == "cli书"
    tok = c2.post(f"/api/books/{items[0]['id']}/transfer-token").json()
    assert c2.get(f"/api/transfer/{tok['token']}").content == _build_text().encode("utf-8")

    # Range over xz-compressed blob from the copied container.
    data = _build_text().encode("utf-8")
    conn = sqlite3.connect(target)
    digest = conn.execute("SELECT sha256 FROM books").fetchone()[0]
    conn.close()
    assert b"".join(iter_blob_range(target, digest, 10, 300)) == data[10:310]
