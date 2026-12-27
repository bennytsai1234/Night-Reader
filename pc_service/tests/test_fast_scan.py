from __future__ import annotations

import hashlib
import lzma
import sqlite3
import unicodedata
import zipfile
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.covers import generate_cover
from app.db import Database, utcnow_iso
from app.metadata import ALNUM_RUN_RE, CJK_RE, text_stats
from app.storage import get_blob_bytes, iter_blob_range, put_blob
from app.taxonomy import Taxonomy


def _scan(client: TestClient, root: Path) -> dict:
    r = client.post("/api/folders", json={"path": str(root)})
    assert r.status_code in (201, 409), r.text
    r = client.post("/api/scan?sync=true")
    assert r.status_code == 200, r.text
    return r.json()["report"]


def test_text_stats_fast_path_matches_reference():
    samples = [
        "",
        "你好世界 hello world 123",
        "ＡＢＣ　１２３ 〇 𠀀",
        "《斗破苍穹》作者：天蚕土豆，第一章。Hello, WORLD! foo_bar",
        "ﬁle ① Ⅳ ² ㈱ Ａ１ 中文。……“引号”",
        "𠀀𠀁中文扩展区😀 hello",
    ]

    def reference(text: str):
        norm = unicodedata.normalize("NFKC", text or "").casefold()
        cjk_count = len(CJK_RE.findall(norm))
        stripped = CJK_RE.sub(" ", norm)
        non_cjk_tokens = ALNUM_RUN_RE.findall(stripped)
        filtered = "".join(ALNUM_RUN_RE.findall(norm))
        fp = hashlib.sha256(filtered.encode("utf-8")).hexdigest() if filtered else None
        return cjk_count + len(non_cjk_tokens), fp

    for sample in samples:
        got = text_stats(sample)
        wc, fp = reference(sample)
        assert got.word_count == wc, sample
        assert got.fingerprint == fp, sample


def test_cover_generator_is_deterministic_png():
    a = generate_cover("测试书名", "测试作者", "玄幻/东方玄幻", seed="a")
    b = generate_cover("测试书名", "测试作者", "玄幻/东方玄幻", seed="a")
    c = generate_cover("另一本书", "测试作者", "都市/都市生活", seed="b")
    assert a == b
    assert a != c
    assert a.startswith(b"\x89PNG\r\n\x1a\n")
    assert len(a) > 1000


def test_zstd_default_and_legacy_xz_readable(tmp_path: Path):
    db = Database(tmp_path / "lib.nrlib")
    db.init()
    big = ("中文长文本测试，" * 5000).encode("utf-8")
    with db.connect() as conn:
        blob = put_blob(conn, big, "txt")
        assert blob["codec"] == "zstd"
        assert get_blob_bytes(conn, blob["hash"]) == big
        conn.commit()
        raw = b"".join(iter_blob_range(db.path, blob["hash"], 0, None))
        assert raw == big
        # Legacy xz blobs written before the zstd switch stay readable.
        xz_digest = hashlib.sha256(big).hexdigest() + "xz"
        compressed = lzma.compress(big, format=lzma.FORMAT_XZ, preset=1)
        conn.execute(
            "INSERT INTO blobs (hash, codec, raw_size, stored_size, data, created_at) VALUES (?,?,?,?,?,?)",
            (xz_digest, "xz", len(big), len(compressed), sqlite3.Binary(compressed), utcnow_iso()),
        )
        conn.commit()
        assert get_blob_bytes(conn, xz_digest) == big
        assert b"".join(iter_blob_range(db.path, xz_digest, 3, 1000)) == big[3:1003]


def test_parallel_scan_deletes_originals_and_generates_covers(settings: Settings, tmp_path: Path):
    settings.delete_originals = True
    settings.scan_workers = 2
    root = tmp_path / "books"
    folder = root / "历史军事" / "架空历史"
    folder.mkdir(parents=True)
    files = []
    for i in range(5):
        p = folder / f"《测试历史卷{i}》作者：某甲.txt"
        p.write_text(f"书名：测试历史卷{i}\n作者：某甲\n正文内容章节{i}。Hello {i}。", encoding="utf-8")
        files.append(p)

    app_client = TestClient(__import__("app.main", fromlist=["create_app"]).create_app(settings))
    report = _scan(app_client, root)
    assert report["files_scanned"] == 5
    assert report["books_added"] == 5
    assert report["deleted_files"] == 5
    assert report["deleted_bytes"] > 0
    assert report["delete_errors"] == []
    for p in files:
        assert not p.exists(), p

    data = app_client.get("/api/books?page_size=100").json()
    assert data["total"] == 5
    for item in data["items"]:
        assert item["category"].startswith("历史")
        assert item["category_source"] in ("rules", "fallback")
        assert item["cover_url"]
        cover = app_client.get(item["cover_url"])
        assert cover.status_code == 200
        assert cover.content.startswith(b"\x89PNG\r\n\x1a\n")

    app_client.close()


def test_delete_skips_failed_file(settings: Settings, tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    settings.delete_originals = True
    settings.scan_workers = 1
    root = tmp_path / "books"
    root.mkdir()
    good = root / "好书.txt"
    bad = root / "坏书.txt"
    good.write_text("一本正常的历史小说正文。", encoding="utf-8")
    bad.write_text("这本书写入会失败。", encoding="utf-8")

    from app import ingest

    real_store_file = ingest.store_file

    def flaky_store_file(conn, path, fmt=""):
        if Path(path).name == "坏书.txt":
            raise OSError("simulated disk failure")
        return real_store_file(conn, path, fmt)

    monkeypatch.setattr(ingest, "store_file", flaky_store_file)
    from app.main import create_app

    client = TestClient(create_app(settings))
    report = _scan(client, root)
    assert report["books_added"] == 1
    assert report["deleted_files"] == 1
    assert not good.exists()
    assert bad.exists()
    assert report["errors"]
    client.close()


def test_archive_deleted_only_when_all_members_imported(settings: Settings, tmp_path: Path):
    settings.delete_originals = True
    settings.scan_workers = 2
    root = tmp_path / "books"
    root.mkdir()
    pack = root / "合集.zip"
    with zipfile.ZipFile(pack, "w") as zf:
        zf.writestr("合集/《甲书》作者：作者甲.txt", "甲书正文。" * 100)
        zf.writestr("合集/《乙书》作者：作者乙.txt", "乙书正文。" * 100)
    from app.main import create_app

    client = TestClient(create_app(settings))
    report = _scan(client, root)
    assert report["books_from_archives"] == 2
    assert report["deleted_files"] == 1
    assert not pack.exists()
    assert client.get("/api/books?page_size=100").json()["total"] == 2
    client.close()


def test_archive_kept_when_limit_exceeded(settings: Settings, tmp_path: Path):
    settings.delete_originals = True
    settings.max_extract_files = 1
    settings.scan_workers = 1
    root = tmp_path / "books"
    root.mkdir()
    pack = root / "合集.zip"
    with zipfile.ZipFile(pack, "w") as zf:
        zf.writestr("合集/《甲书》.txt", "甲书正文。" * 50)
        zf.writestr("合集/《乙书》.txt", "乙书正文。" * 50)
    from app.main import create_app

    client = TestClient(create_app(settings))
    report = _scan(client, root)
    assert pack.exists()
    assert report["deleted_files"] == 0
    assert any(s.get("reason") == "limit_exceeded" for s in report["skipped"])
    client.close()


def test_stale_running_scan_marked_interrupted(tmp_path: Path):
    db = Database(tmp_path / "lib.nrlib")
    db.init()
    with db.connect() as conn:
        conn.execute(
            "INSERT INTO scans (started_at, status, folder_ids) VALUES (?, 'running', '[]')",
            (utcnow_iso(),),
        )
        conn.commit()
    db.init()
    with db.connect() as conn:
        row = dict(conn.execute("SELECT * FROM scans ORDER BY id DESC LIMIT 1").fetchone())
    assert row["status"] == "interrupted"
    assert row["finished_at"]
    assert row["error"]


def test_enrich_backfills_existing_cover_and_category(settings: Settings, tmp_path: Path):
    root = tmp_path / "books"
    folder = root / "历史军事" / "宋朝历史"
    folder.mkdir(parents=True)
    book_file = folder / "《大宋往事》.txt"
    book_file.write_text("大宋往事正文内容。" * 50, encoding="utf-8")
    from app.main import create_app

    client = TestClient(create_app(settings))
    _scan(client, root)
    book = client.get("/api/books?page_size=10").json()["items"][0]
    client.close()
    with Database(settings.db_path).connect() as conn:
        conn.execute(
            "UPDATE books SET cover_hash=NULL, cover_mime=NULL, category='未分类', category_source='default' WHERE id=?",
            (book["id"],),
        )
        conn.commit()
        conn.execute("DELETE FROM blobs WHERE hash IN (SELECT cover_hash FROM books WHERE cover_hash IS NOT NULL)")
    client2 = TestClient(create_app(settings))
    resp = client2.post("/api/library/enrich", json={})
    assert resp.status_code == 200
    stats = resp.json()
    assert stats["covers_generated"] >= 1
    assert stats["categories_filled"] >= 1
    after = client2.get(f"/api/books/{book['id']}").json()
    assert after["category"] != "未分类"
    assert after["category"].startswith("历史")
    assert after["cover_hash"]
    cover = client2.get(f"/api/books/{book['id']}/cover")
    assert cover.status_code == 200
    assert cover.content.startswith(b"\x89PNG\r\n\x1a\n")
    client2.close()


def test_ai_batch_enrichment_refines_fallback_books(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    settings = Settings(data_dir=tmp_path / "data")
    settings.ai_enabled = True
    settings.ai_base_url = "http://127.0.0.1:9/v1"
    settings.ai_api_key = "test-key"
    settings.ai_model = "test-model"
    settings.ensure_dirs()
    db = Database(settings.db_path)
    db.init()
    now = utcnow_iso()
    with db.connect() as conn:
        content = "普通文本内容。".encode("utf-8")
        blob = put_blob(conn, content, "txt")
        cur = conn.execute(
            """INSERT INTO books (title, author, intro, format, file_path, source_path, sha256,
                   category, category_source, tags, created_at, updated_at)
               VALUES (?, ?, ?, 'txt', ?, ?, ?, '其他', 'fallback', '[]', ?, ?)""",
            ("无题书", "某人", "", str(tmp_path / "lib" / "无题书.txt"), str(tmp_path / "lib" / "无题书.txt"),
             blob["hash"], now, now),
        )
        book_id = cur.lastrowid
        conn.commit()
    taxonomy = Taxonomy.load(Path(__file__).resolve().parents[2] / "shared/taxonomy/book_taxonomy.json")

    from app import enrich

    calls = []

    def fake_classify(title, author, intro, metadata, tax, settings_arg, transport=None):
        calls.append(title)
        return {"category": "玄幻/东方玄幻", "tags": ["玄幻"], "status": None}

    monkeypatch.setattr(enrich, "classify_with_ai", fake_classify)
    stats = enrich.enrich_library(db, taxonomy, settings, use_ai=True)
    assert calls == ["无题书"]
    assert stats["ai_classified"] == 1
    assert stats["covers_generated"] >= 1
    with db.connect() as conn:
        row = dict(conn.execute("SELECT * FROM books WHERE id=?", (book_id,)).fetchone())
    assert row["category"] == "玄幻/东方玄幻"
    assert row["category_source"] == "ai"


def test_delete_original_refuses_outside_scan_root(tmp_path: Path):
    from app.originals import delete_original

    root = tmp_path / "books"
    root.mkdir()
    outside = tmp_path / "outside.txt"
    outside.write_text("keep", encoding="utf-8")
    inside = root / "inside.txt"
    inside.write_text("ok", encoding="utf-8")
    data_dir = tmp_path / "data"

    ok, err = delete_original(outside, [root], data_dir)
    assert ok is False and err == "outside_scan_roots"
    assert outside.exists()
    ok, err = delete_original(inside, [], data_dir)
    assert ok is False and err == "outside_scan_roots"
    ok, err = delete_original(inside, [root], tmp_path)
    assert ok is False and err == "inside_data_dir"
    ok, err = delete_original(inside, [root], data_dir)
    assert ok is True and err is None
    assert not inside.exists()


def test_scan_settings_api_persists_delete_originals(app_client: TestClient, settings: Settings):
    initial = app_client.get("/api/settings/scan").json()
    assert initial["delete_originals"] is False
    resp = app_client.put("/api/settings/scan", json={
        "delete_originals": True, "workers": 3, "zstd_level": 5,
    })
    assert resp.status_code == 200
    data = resp.json()
    assert data["delete_originals"] is True
    assert data["workers"] == 3
    assert data["zstd_level"] == 5
    assert settings.delete_originals is True
    assert app_client.get("/api/settings/scan").json() == data
