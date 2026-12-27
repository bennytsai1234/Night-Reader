from __future__ import annotations

import hashlib
import json
import shutil
import sys
import zipfile
from pathlib import Path

from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app
from app.scanner import Scanner
from app.taxonomy import Taxonomy
from conftest import (
    PNG_BYTES,
    make_cbz,
    make_docx,
    make_epub,
    make_fb2,
    make_mobi,
    make_zip_with_gbk_name,
    patch_zip_encrypted,
)


def _hash(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _build_library(root: Path) -> dict[str, Path]:
    shelf = root / "shelf"
    shelf.mkdir(parents=True)
    pack = root / "pack"
    pack.mkdir(parents=True)
    files: dict[str, Path] = {}

    files["txt"] = shelf / "《斗破苍穹》作者：天蚕土豆 [完结].txt"
    files["txt"].write_text(
        "斗破苍穹\n天蚕土豆\n少年萧炎一路升级，斗气化马，最终成为斗帝。\n" * 5,
        encoding="utf-8",
    )

    files["epub"] = shelf / "星海征途.epub"
    make_epub(
        files["epub"],
        title="星海征途",
        author="王五",
        description="<p>一段关于星海舰队的<strong>史诗</strong>旅程。</p>",
        subjects=["科幻", "星际文明"],
        text="舰队跃迁至未知星域，船长下令启动曲率引擎。",
        status_meta="completed",
    )

    files["cbz"] = shelf / "热血漫画.cbz"
    make_cbz(files["cbz"], title="热血漫画", pages=2)

    files["docx"] = shelf / "职场笔记.docx"
    make_docx(files["docx"], title="职场笔记", author="李四", text="今天开会讨论项目进度。")

    files["fb2"] = shelf / "幻想大陆.fb2"
    make_fb2(files["fb2"], title="幻想大陆", author="FB2 作者", text="幻想大陆正文内容。")

    files["pdf"] = shelf / "扫描资料.pdf"
    files["pdf"].write_bytes(b"%PDF-1.4\n1 0 obj\n<< /Title (Scan Doc) /Author (Scanner) >>\nendobj\n%%EOF\n")

    files["mobi"] = shelf / "格式转换测试.mobi"
    make_mobi(files["mobi"], title="格式转换测试", author="转换作者")

    # Sidecar cover for the TXT book.
    (shelf / "《斗破苍穹》作者：天蚕土豆 [完结].jpg").write_bytes(PNG_BYTES)
    # Exact duplicate copy of the TXT file.
    dup_dir = shelf / "copies"
    dup_dir.mkdir()
    files["txt_dup"] = dup_dir / "斗破苍穹副本.txt"
    shutil.copyfile(files["txt"], files["txt_dup"])

    # Same title + author in EPUB form (different body text) -> title/author fallback duplicate.
    files["ta_epub"] = shelf / "斗破苍穹.epub"
    make_epub(files["ta_epub"], title="斗破苍穹", author="天蚕土豆", text="另一种排版与正文。")

    # Archive containing a UTF-8 book and a GBK-named book.
    build_tmp = root.parent / "_archive_build"
    build_tmp.mkdir(exist_ok=True)
    inner = build_tmp / "合集"
    inner.mkdir()
    (inner / "归档书.txt").write_text("归档书正文。", encoding="utf-8")
    (inner / "第二本.txt").write_text("第二本正文。", encoding="utf-8")
    files["zip"] = pack / "合集.zip"
    with zipfile.ZipFile(files["zip"], "w") as zf:
        zf.write(inner / "归档书.txt", "书库/归档书.txt")
        zf.write(inner / "第二本.txt", "书库/第二本.txt")

    files["gbk_zip"] = pack / "中文压缩包.zip"
    make_zip_with_gbk_name(files["gbk_zip"], "中文书", "中文压缩包内文")

    # Nested archives over the configured depth limit (2): top -> inner -> deep.
    deep_buf = build_tmp / "deep.zip"
    with zipfile.ZipFile(deep_buf, "w") as zf:
        zf.writestr("深层书.txt", "深层书正文")
    inner_buf = build_tmp / "inner.zip"
    with zipfile.ZipFile(inner_buf, "w") as zf:
        zf.writestr("内层书.txt", "内层书正文")
        zf.write(deep_buf, "深层.zip")
    files["nested"] = pack / "嵌套包.zip"
    with zipfile.ZipFile(files["nested"], "w") as zf:
        zf.write(inner_buf, "内层.zip")

    # Password archive (patched ZIP flag).
    files["encrypted"] = pack / "加密包.zip"
    with zipfile.ZipFile(files["encrypted"], "w") as zf:
        zf.writestr("加密书.txt", "秘密内容")
    patch_zip_encrypted(files["encrypted"])

    return files


def test_full_scan_dedupe_filters_and_rescan(app_client: TestClient, tmp_path: Path):
    files = _build_library(tmp_path / "books")
    original_hashes = {k: _hash(p) for k, p in files.items()}
    originals = {k: p.read_bytes() for k, p in files.items()}

    r = app_client.post("/api/folders", json={"path": str(tmp_path / "books")})
    assert r.status_code == 201, r.text
    folder_id = r.json()["id"]

    scan = app_client.post("/api/scan?sync=true")
    assert scan.status_code == 200, scan.text
    payload = scan.json()
    report = payload["report"]
    assert payload["status"] == "completed"
    assert report["files_scanned"] >= 10
    assert report["books_added"] >= 10
    assert report["books_from_archives"] >= 4
    skipped = report["skipped"]
    reasons = {item["reason"] for item in skipped}
    assert "password_protected" in reasons
    assert "nested_too_deep" in reasons
    # Source files untouched, nothing deleted.
    for key, path in files.items():
        assert path.exists(), key
        assert _hash(path) == original_hashes[key], key
        assert path.read_bytes() == originals[key], key

    books_resp = app_client.get("/api/books?page_size=100")
    assert books_resp.status_code == 200
    data = books_resp.json()
    assert data["total"] >= 10
    by_title = {}
    for b in data["items"]:
        by_title.setdefault(b["title"], []).append(b)

    # Metadata extraction checks.
    doupo = by_title["斗破苍穹"]
    txt_book = next(b for b in doupo if b["format"] == "txt")
    assert txt_book["author"] == "天蚕土豆"
    assert txt_book["status"] == "completed"
    assert txt_book["category"] == "玄幻/东方玄幻"
    assert txt_book["word_count"] > 0
    assert txt_book["cover_url"]

    epub_book = by_title["星海征途"][0]
    assert epub_book["author"] == "王五"
    assert epub_book["format"] == "epub"
    assert "史诗" in epub_book["intro"]
    assert epub_book["category"] == "科幻/星际文明"
    assert epub_book["status"] == "completed"
    assert epub_book["upload_state"] == "ready"
    assert epub_book["cover_url"]

    comic = by_title["热血漫画"][0]
    assert comic["format"] == "cbz"
    assert comic["author"] == "漫画作者"
    assert comic["upload_state"] == "ready"
    assert comic["cover_url"]

    mobi = by_title["格式转换测试"][0]
    assert mobi["format"] == "mobi"
    assert mobi["upload_state"] == "needs_conversion"
    assert "需转换/不可上传" in mobi["upload_note"]
    assert mobi["can_send"] is False

    pdf = by_title["Scan Doc"][0]
    assert pdf["upload_state"] == "needs_conversion"
    assert pdf["title"] == "Scan Doc"

    # Nested archive depth: inner book present, deep book skipped.
    assert "内层书" in by_title
    assert "深层书" not in by_title
    # GBK archive name decoded.
    assert any("中文书" in title for title in by_title)
    # Extracted books marked with source archive and source_path stays the user archive.
    archived = by_title["归档书"][0]
    assert archived["source_archive"] == str(files["zip"].resolve())
    assert archived["upload_state"] == "ready"

    # Duplicate management: 斗破苍穹 group has EPUB primary, TXT duplicates share file.
    dup_resp = app_client.get("/api/duplicates")
    assert dup_resp.status_code == 200
    groups = dup_resp.json()["groups"]
    doupo_group = next(g for g in groups if any(m["title"] == "斗破苍穹" for m in g["members"]))
    assert len(doupo_group["members"]) == 3
    primary = next(m for m in doupo_group["members"] if m["is_primary"])
    assert primary["format"] == "epub"
    dup_members = [m for m in doupo_group["members"] if not m["is_primary"]]
    assert all(m["duplicate_of"] == primary["id"] for m in dup_members)
    assert any("sha256" in m["dup_reasons"] for m in dup_members)
    assert any("title_author" in m["dup_reasons"] for m in dup_members)

    # Filters.
    assert app_client.get("/api/books", params={"category": "玄幻"}).json()["total"] >= 3
    assert app_client.get("/api/books", params={"format": "cbz"}).json()["total"] == 1
    assert app_client.get("/api/books", params={"status": "completed"}).json()["total"] >= 2
    assert app_client.get("/api/books", params={"duplicate": "only"}).json()["total"] >= 3
    search = app_client.get("/api/books", params={"q": "星海"}).json()
    assert search["total"] == 1
    tag_filter = app_client.get("/api/books", params={"tag": "升级流"}).json()
    assert tag_filter["total"] >= 1

    # Detail + cover.
    detail = app_client.get(f"/api/books/{epub_book['id']}")
    assert detail.status_code == 200
    assert detail.json()["intro"]
    cover = app_client.get(epub_book["cover_url"])
    assert cover.status_code == 200
    assert cover.headers["content-type"].startswith("image/")

    # Rescan: direct books unchanged, no duplicate rows, extraction cache works.
    before_count = data["total"]
    scan2 = app_client.post("/api/scan?sync=true").json()
    report2 = scan2["report"]
    assert report2["books_added"] == 0
    assert report2["books_unchanged"] >= 5
    data2 = app_client.get("/api/books?page_size=100").json()
    assert data2["total"] == before_count
    # Archive cache still reports skipped nested / encrypted? encrypted is not cached, nested skip is cached.
    reasons2 = {s["reason"] for s in report2["skipped"]}
    assert "password_protected" in reasons2
    assert "nested_too_deep" in reasons2

    # Scan report persisted and retrievable.
    scan_id = scan.json()["scan_id"]
    scan_get = app_client.get(f"/api/scans/{scan_id}")
    assert scan_get.status_code == 200
    assert scan_get.json()["status"] == "completed"
    scans = app_client.get("/api/scans").json()["items"]
    assert scans


def test_manual_edit_locks_and_unlock_reclassifies(app_client: TestClient, tmp_path: Path):
    root = tmp_path / "lib"
    root.mkdir()
    p = root / "玄幻测试.txt"
    p.write_text("少年一路升级，斗气化马。", encoding="utf-8")
    app_client.post("/api/folders", json={"path": str(root)})
    app_client.post("/api/scan?sync=true")
    items = app_client.get("/api/books").json()["items"]
    book = items[0]
    assert book["category"] == "玄幻/东方玄幻"
    assert book["status"] == "unknown"

    r = app_client.patch(
        f"/api/books/{book['id']}",
        json={"category": "都市/都市生活", "status": "serializing", "tags": ["自定义"]},
    )
    assert r.status_code == 200, r.text
    updated = r.json()
    assert updated["category"] == "都市/都市生活"
    assert updated["category_locked"] is True
    assert updated["category_source"] == "manual"
    assert updated["status"] == "serializing"
    assert updated["status_locked"] is True
    assert updated["tags"] == ["自定义"]

    # Touch source file (content changes) and rescan -> locked fields preserved.
    p.write_text("内容变了，但手动分类要保留。", encoding="utf-8")
    app_client.post("/api/scan?sync=true")
    after = app_client.get(f"/api/books/{book['id']}").json()
    assert after["category"] == "都市/都市生活"
    assert after["category_locked"] is True
    assert after["status"] == "serializing"

    # Invalid category/status rejected.
    assert app_client.patch(f"/api/books/{book['id']}", json={"category": "不存在"}).status_code == 422
    assert app_client.patch(f"/api/books/{book['id']}", json={"status": "bad"}).status_code == 422

    # Unlock category triggers rule reclassification from stored title/intro.
    r = app_client.patch(f"/api/books/{book['id']}", json={"category_locked": False, "status_locked": False})
    assert r.status_code == 200
    unlocked = r.json()
    assert unlocked["category_locked"] is False
    assert unlocked["status_locked"] is False


def test_folder_api_validation_and_scan_async(app_client: TestClient, tmp_path: Path):
    root = tmp_path / "lib"
    root.mkdir()
    (root / "书.txt").write_text("测试内容", encoding="utf-8")

    assert app_client.post("/api/folders", json={"path": str(tmp_path / "missing")}).status_code == 400
    r = app_client.post("/api/folders", json={"path": str(root)})
    assert r.status_code == 201
    assert app_client.post("/api/folders", json={"path": str(root)}).status_code == 409
    # Reject scanning data dir as library folder.
    data_dir = tmp_path / "data"
    data_dir.mkdir(exist_ok=True)
    assert app_client.post("/api/folders", json={"path": str(data_dir)}).status_code == 400

    r = app_client.post("/api/scan")
    assert r.status_code == 202
    scan_id = r.json()["scan_id"]
    import time

    deadline = time.time() + 15
    status = None
    while time.time() < deadline:
        status = app_client.get(f"/api/scans/{scan_id}").json()
        if status["status"] in ("completed", "failed"):
            break
        time.sleep(0.05)
    assert status and status["status"] == "completed"
    current = app_client.get("/api/scans/current").json()
    assert current["scan_id"] == scan_id

    folder_list = app_client.get("/api/folders").json()["items"]
    assert len(folder_list) == 1
    assert app_client.delete(f"/api/folders/{folder_list[0]['id']}").status_code == 200
    # Books stay in library after folder removal.
    assert app_client.get("/api/books").json()["total"] == 1


def test_calibre_conversion_flow(tmp_path: Path, fake_calibre: Path):
    root = tmp_path / "lib"
    root.mkdir()
    mobi = root / "待转换.mobi"
    make_mobi(mobi, title="待转换", author="作者")
    settings = Settings(
        data_dir=tmp_path / "data",
        public_base_url="http://192.168.1.5:8765",
        calibre_convert=f'"{sys.executable}" "{fake_calibre}"',
    )
    app = create_app(settings)
    client = TestClient(app)
    client.post("/api/folders", json={"path": str(root)})
    client.post("/api/scan?sync=true")
    book = client.get("/api/books").json()["items"][0]
    assert book["upload_state"] == "convertible"
    assert book["can_send"] is True

    conv = client.post(f"/api/books/{book['id']}/convert")
    assert conv.status_code == 200, conv.text
    converted = conv.json()
    assert converted["upload_state"] == "ready"
    assert converted["converted_path"] is None
    assert converted["converted_sha256"]
    assert converted["converted_size"] > 0

    tok = client.post(f"/api/books/{book['id']}/transfer-token")
    assert tok.status_code == 200, tok.text
    body = tok.json()
    assert body["filename"] == "待转换.epub"
    assert body["size"] == converted["converted_size"]
    # Upload serves the converted EPUB from the container, not the MOBI source.
    dl = client.get(f"/api/transfer/{body['token']}")
    assert dl.status_code == 200
    assert dl.content.startswith(b"PK")
    assert len(dl.content) == converted["converted_size"]


def test_calibre_failure_marks_conversion_failed(tmp_path: Path, fake_calibre_failing: Path):
    root = tmp_path / "lib"
    root.mkdir()
    make_mobi(root / "坏书.mobi", title="坏书", author="作者")
    settings = Settings(
        data_dir=tmp_path / "data",
        public_base_url="http://192.168.1.5:8765",
        calibre_convert=f'"{sys.executable}" "{fake_calibre_failing}"',
    )
    app = create_app(settings)
    client = TestClient(app)
    client.post("/api/folders", json={"path": str(root)})
    client.post("/api/scan?sync=true")
    book = client.get("/api/books").json()["items"][0]
    r = client.post(f"/api/books/{book['id']}/transfer-token")
    assert r.status_code == 409
    assert r.json()["error"] in {"conversion_failed", "not_uploadable"}
    detail = client.get(f"/api/books/{book['id']}").json()
    assert detail["upload_state"] == "conversion_failed"
    assert detail["can_send"] is False


def test_scan_ai_optional_and_metadata_only(tmp_path: Path):
    root = tmp_path / "lib"
    root.mkdir()
    (root / "无法规则分类.txt").write_text("正文内容绝不能被发送给 AI。" * 20, encoding="utf-8")
    taxonomy = Taxonomy.load(Path(__file__).resolve().parents[2] / "shared/taxonomy/book_taxonomy.json")
    calls = []

    def transport(url, headers, payload, timeout):
        calls.append(payload)
        return {
            "choices": [
                {"message": {"content": json.dumps({"category": "现实/生活百态", "tags": ["AI"], "status": "completed"})}}
            ]
        }

    settings = Settings(
        data_dir=tmp_path / "data",
        ai_enabled=True,
        ai_base_url="http://ai.local/v1",
        ai_api_key="key",
        ai_model="model",
        ai_send_intro=True,
        ai_send_metadata=True,
    )
    settings.ensure_dirs()
    app = create_app(settings)
    from app.db import Database, utcnow_iso

    db = Database(settings.db_path)
    db.init()
    with db.connect() as conn:
        cur = conn.execute("INSERT INTO folders (path, added_at) VALUES (?, ?)", (str(root), utcnow_iso()))
        folder_ids = [cur.lastrowid]
        conn.commit()
    scanner = Scanner(db, settings, taxonomy, ai_transport=transport)
    report = scanner.run(1, folder_ids)
    assert report["books_added"] == 1
    with db.connect() as conn:
        book = dict(conn.execute("SELECT * FROM books").fetchone())
    assert book["category"] == "现实/生活百态"
    assert book["category_source"] == "ai"
    assert book["status"] == "completed"
    assert len(calls) == 1
    sent = json.dumps(calls[0], ensure_ascii=False)
    assert "正文内容绝不能被发送给 AI" not in sent
    assert "无法规则分类" in sent


def test_ai_disabled_default_never_calls(tmp_path: Path):
    root = tmp_path / "lib"
    root.mkdir()
    (root / "普通书.txt").write_text("正文", encoding="utf-8")
    taxonomy = Taxonomy.load(Path(__file__).resolve().parents[2] / "shared/taxonomy/book_taxonomy.json")
    settings = Settings(data_dir=tmp_path / "data")
    settings.ensure_dirs()
    from app.db import Database, utcnow_iso

    db = Database(settings.db_path)
    db.init()
    with db.connect() as conn:
        cur = conn.execute("INSERT INTO folders (path, added_at) VALUES (?, ?)", (str(root), utcnow_iso()))
        folder_ids = [cur.lastrowid]
        conn.commit()

    def blow_up(*args, **kwargs):
        raise AssertionError("AI must stay off by default")

    report = Scanner(db, settings, taxonomy, ai_transport=blow_up).run(1, folder_ids)
    assert report["books_added"] == 1
    with db.connect() as conn:
        book = dict(conn.execute("SELECT * FROM books").fetchone())
    assert book["category"] != "未分类"
    assert book["category_source"] in ("fallback", "rules")
