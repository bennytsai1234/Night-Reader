from __future__ import annotations

import json
from pathlib import Path

from fastapi.testclient import TestClient

from app.auto_dedupe import parse_ai_choice, run_auto_dedupe
from app.config import Settings, network_diagnostics
from app.db import Database, utcnow_iso
from app.dedupe import (
    book_signals,
    normalize_author,
    recompute_duplicates,
    score_book,
)


def _add_blob(conn, digest: str, *, raw_size: int = 100, stored_size: int = 50) -> None:
    conn.execute(
        "INSERT OR IGNORE INTO blobs (hash, codec, raw_size, stored_size, data, created_at) "
        "VALUES (?, 'store', ?, ?, ?, ?)",
        (digest, raw_size, stored_size, b"x", utcnow_iso()),
    )


def _add_book(
    conn,
    *,
    title: str = "测试书",
    author: str = "作者",
    fmt: str = "txt",
    sha: str | None = None,
    fp: str | None = None,
    word_count: int = 100000,
    file_size: int = 1000,
    intro: str = "",
    category: str = "其他",
    status: str = "unknown",
    metadata: dict | None = None,
    cover_hash: str | None = None,
    created_at: str | None = None,
    updated_at: str | None = None,
    locked: int = 0,
    path: Path | None = None,
    add_blob: bool = True,
    blob_stored_size: int = 50,
) -> int:
    now = utcnow_iso()
    sha = sha if sha is not None else f"sha-{conn.execute('SELECT COUNT(*) FROM books').fetchone()[0] + 1}"
    if add_blob:
        _add_blob(conn, sha, raw_size=file_size, stored_size=blob_stored_size)
    meta = dict(metadata or {})
    meta.setdefault("storage_blob", sha)
    p = str(path or f"/tmp/{title}-{sha}.{fmt}")
    cur = conn.execute(
        """INSERT INTO books (title, author, format, file_path, source_path, sha256,
               text_fingerprint, norm_title, norm_author, word_count, file_size, intro,
               category, status, metadata, cover_hash, primary_locked, created_at, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, '', '', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
        (
            title,
            author,
            fmt,
            p,
            p,
            sha,
            fp,
            word_count,
            file_size,
            intro,
            category,
            status,
            json.dumps(meta, ensure_ascii=False),
            cover_hash,
            locked,
            created_at or now,
            updated_at or now,
        ),
    )
    return int(cur.lastrowid)


def _db(settings: Settings) -> Database:
    settings.ensure_dirs()
    db = Database(settings.db_path)
    db.init()
    return db


def _ai_settings(settings: Settings) -> Settings:
    settings.ai_enabled = True
    settings.ai_base_url = "http://127.0.0.1:9/v1"
    settings.ai_api_key = "test-key"
    settings.ai_model = "test-model"
    settings.ai_send_intro = True
    settings.ai_send_metadata = True
    return settings


def test_normalize_author_variants_and_missing():
    assert normalize_author("作者：张三") == normalize_author("张三 著") == normalize_author("张三")
    assert normalize_author("Unknown") == ""
    assert normalize_author("未知作者") == ""
    assert normalize_author("李四、张三") == normalize_author("张三 / 李四")


def test_score_prefers_content_quality_metadata_format_and_newest():
    complete_epub = {
        "id": 1,
        "format": "epub",
        "title": "书",
        "author": "作者",
        "word_count": 500000,
        "file_size": 2000000,
        "intro": "简介",
        "category": "玄幻/东方玄幻",
        "status": "completed",
        "cover_hash": "cover",
        "metadata": json.dumps(
            {
                "encoding_guess": "utf-8",
                "has_text": True,
                "sniffed_format": "epub",
                "chapter_count": 500,
                "latest_chapter": "第500章 大结局",
            }
        ),
    }
    garbled_txt = {
        "id": 2,
        "format": "txt",
        "title": "书",
        "author": "作者",
        "word_count": 600000,
        "file_size": 2000000,
        "intro": "",
        "category": "其他",
        "status": "unknown",
        "metadata": json.dumps(
            {
                "encoding_guess": "gbk",
                "has_text": True,
                "has_ads": True,
                "garbled": True,
            }
        ),
    }
    assert score_book(complete_epub)["total"] > score_book(garbled_txt)["total"]
    assert "garbled" in book_signals(garbled_txt)["flags"]
    assert "legacy_encoding" in book_signals(garbled_txt)["flags"]

    newer = dict(complete_epub, id=2, created_at="2026-01-02T00:00:00+00:00", updated_at="2026-01-02T00:00:00+00:00")
    older = dict(complete_epub, id=1, created_at="2026-01-01T00:00:00+00:00", updated_at="2026-01-01T00:00:00+00:00")
    from app.dedupe import quality_key

    assert score_book(newer)["total"] == score_book(older)["total"]
    assert quality_key(newer) > quality_key(older)


def test_recompute_groups_missing_author_only_with_single_known_author(tmp_path: Path):
    settings = Settings(data_dir=tmp_path)
    db = _db(settings)
    with db.connect() as conn:
        a = _add_book(conn, title="缺失作者书", author="张三", sha="s1")
        b = _add_book(conn, title="《缺失作者书》", author="", sha="s2")
        c = _add_book(conn, title="多作者同名", author="张三", sha="s3")
        d = _add_book(conn, title="多作者同名", author="李四", sha="s4")
        e = _add_book(conn, title="多作者同名", author="", sha="s5")
        conn.commit()
        summary = recompute_duplicates(conn)
        rows = {r["id"]: dict(r) for r in conn.execute("SELECT * FROM books")}
    assert summary["duplicate_groups"] == 1
    assert rows[a]["dup_group"] == rows[b]["dup_group"]
    assert rows[c]["dup_group"] is None
    assert rows[d]["dup_group"] is None
    assert rows[e]["dup_group"] is None


def test_ai_tie_breaker_compact_payload_validation_cache_and_fallback(tmp_path: Path, monkeypatch):
    settings = _ai_settings(Settings(data_dir=tmp_path))
    db = _db(settings)
    with db.connect() as conn:
        top = _add_book(
            conn,
            title="歧义书",
            author="作者",
            fmt="epub",
            sha="ai-sha-1",
            fp="ai-fp-1",
            cover_hash="c1",
            intro="公开简介，不是全文",
            blob_stored_size=300,
        )
        other = _add_book(
            conn,
            title="歧义书",
            author="作者",
            fmt="epub",
            sha="ai-sha-2",
            fp="ai-fp-2",
            cover_hash=None,
            intro="公开简介，不是全文",
            blob_stored_size=200,
        )
        conn.commit()

    calls = []

    def fake_post(url, headers, payload, timeout):
        calls.append(payload)
        user = json.loads(payload["messages"][1]["content"])
        ids = [c["id"] for c in user["candidates"]]
        assert other in ids and top in ids
        for candidate in user["candidates"]:
            assert "content" not in candidate and "text" not in candidate and "file_path" not in candidate
        # Choose the deterministic runner-up to prove the LLM tie-breaker wins.
        return {"choices": [{"message": {"content": json.dumps({"chosen_id": other})}}]}

    monkeypatch.setattr("app.ai._post_json", fake_post)

    first = run_auto_dedupe(db, settings, dry_run=True)
    assert first["ai_status"] == "AI已配置"
    assert first["ai_calls"] == 1
    assert first["ai_used_groups"] == 1
    assert first["groups"][0]["kept"]["id"] == other
    assert first["groups"][0]["chosen_by_ai"] is True

    # Dry-run again: same group payload hits the persistent cache.
    second = run_auto_dedupe(db, settings, dry_run=True)
    assert second["ai_calls"] == 0
    assert second["ai_cache_hits"] == 1
    assert second["groups"][0]["kept"]["id"] == other

    # Actual run uses cache and deletes the deterministic top copy.
    result = run_auto_dedupe(db, settings, dry_run=False)
    assert result["ai_calls"] == 0
    assert result["ai_cache_hits"] == 1
    assert result["deleted_books"] == 1
    assert result["kept_books"] == 1
    with db.connect() as conn:
        remaining = [dict(r) for r in conn.execute("SELECT id FROM books").fetchall()]
    assert [r["id"] for r in remaining] == [other]

    # Invalid LLM output falls back to deterministic scoring.
    bad_settings = _ai_settings(Settings(data_dir=tmp_path / "bad"))
    bad_db = _db(bad_settings)
    with bad_db.connect() as conn:
        good = _add_book(conn, title="坏AI书", author="作者", fmt="epub", sha="bad-1", fp="bad-fp-1", cover_hash="c")
        dup = _add_book(conn, title="坏AI书", author="作者", fmt="epub", sha="bad-2", fp="bad-fp-2", cover_hash=None)
        conn.commit()

    def bad_post(url, headers, payload, timeout):
        return {"choices": [{"message": {"content": "{\"chosen_id\": 999999}"}}]}

    monkeypatch.setattr("app.ai._post_json", bad_post)
    fallback = run_auto_dedupe(bad_db, bad_settings, dry_run=True)
    assert fallback["ai_errors"] == 1
    assert fallback["groups"][0]["kept"]["id"] == good
    assert fallback["groups"][0]["deleted_ids"] == [dup]


def test_no_ai_config_runs_deterministic_and_reports_not_configured(tmp_path: Path):
    settings = Settings(data_dir=tmp_path)
    db = _db(settings)
    with db.connect() as conn:
        best = _add_book(conn, title="无AI书", author="作者", fmt="epub", sha="noai-1", fp="noai-fp-1")
        worse = _add_book(conn, title="无AI书", author="作者", fmt="txt", sha="noai-2", fp="noai-fp-2")
        conn.commit()
    report = run_auto_dedupe(db, settings, dry_run=True)
    assert report["ai_status"] == "AI未配置"
    assert report["ai_configured"] is False
    assert report["groups"][0]["kept"]["id"] == best
    assert report["groups"][0]["deleted_ids"] == [worse]
    assert parse_ai_choice("```json\n{\"chosen_id\": 1}\n```", {1, 2}) == 1


def test_deletion_safety_verify_best_link_delete_gc_and_idempotent(tmp_path: Path):
    settings = Settings(data_dir=tmp_path)
    db = _db(settings)
    with db.connect() as conn:
        # Group 1: deterministic best has no committed blob -> skip, keep both.
        unverified_best = _add_book(
            conn, title="缺blob书", author="作者", fmt="epub", sha="unverified-1", add_blob=False
        )
        unverified_dup = _add_book(conn, title="缺blob书", author="作者", fmt="txt", sha="unverified-2")
        # Group 2: normal duplicate group with unique orphanable dup blob and a link.
        kept = _add_book(
            conn, title="正常书", author="作者", fmt="epub", sha="keep-1", fp="keep-fp", blob_stored_size=100
        )
        deleted = _add_book(
            conn, title="正常书", author="作者", fmt="txt", sha="del-2", fp="del-fp", blob_stored_size=500
        )
        # Unrelated book keeps its own blob alive.
        unrelated = _add_book(conn, title="无关书", author="作者", fmt="txt", sha="keep-3", blob_stored_size=700)
        conn.execute(
            "INSERT INTO transfer_tokens (token_hash, book_id, base_url, created_at, expires_at) "
            "VALUES ('tok', ?, 'http://x', ?, '2999-01-01T00:00:00+00:00')",
            (deleted, utcnow_iso()),
        )
        conn.commit()

    dry = run_auto_dedupe(db, settings, dry_run=True)
    assert dry["kept_books"] == 1
    assert dry["deleted_books"] == 0
    assert dry["planned_deleted_books"] == 1
    assert dry["skip_reasons"].get("kept_blob_missing", 0) == 1
    assert dry["estimated_saved_bytes"] >= 500
    with db.connect() as conn:
        assert len(conn.execute("SELECT id FROM books").fetchall()) == 5

    result = run_auto_dedupe(db, settings, dry_run=False)
    assert result["deleted_books"] == 1
    assert result["deleted_links"] == 1
    assert result["groups_skipped"] == 1
    assert result["gc_blobs_removed"] == 1
    assert result["saved_bytes"] == 500
    assert result["saved_raw_bytes"] == 1000
    with db.connect() as conn:
        ids = {r["id"] for r in conn.execute("SELECT id FROM books").fetchall()}
        assert ids == {unverified_best, unverified_dup, kept, unrelated}
        assert conn.execute("SELECT COUNT(*) FROM transfer_tokens").fetchone()[0] == 0
        assert conn.execute("SELECT 1 FROM blobs WHERE hash='del-2'").fetchone() is None
        assert conn.execute("SELECT 1 FROM blobs WHERE hash='keep-1'").fetchone() is not None

    rerun = run_auto_dedupe(db, settings, dry_run=False)
    assert rerun["deleted_books"] == 0
    assert rerun["kept_books"] == 0
    assert rerun["groups_skipped"] == 1


def test_api_trigger_status_report_and_health_diagnostics(app_client: TestClient, settings: Settings):
    db = Database(settings.db_path)
    with db.connect() as conn:
        _add_book(conn, title="接口书", author="作者", fmt="epub", sha="api-1", fp="api-fp-1")
        _add_book(conn, title="接口书", author="作者", fmt="txt", sha="api-2", fp="api-fp-2")
        conn.commit()

    health = app_client.get("/api/health").json()
    assert health["status"] == "ok"
    assert "listen_host" in health and "lan_url" in health
    assert health["loopback_only"] is False
    assert health["firewall"]["port"] == 8765
    assert "8765" in health["firewall"]["powershell"]

    dry = app_client.post("/api/duplicates/auto?sync=true", json={"dry_run": True})
    assert dry.status_code == 200, dry.text
    body = dry.json()
    assert body["dry_run"] is True
    assert body["ai_status"] == "AI未配置"
    assert body["deleted_books"] == 0
    assert body["groups"][0]["kept"]["id"] not in body["groups"][0]["deleted_ids"]

    status = app_client.get("/api/duplicates/auto").json()
    assert status["status"] == "completed"
    assert status["report"]["planned_deleted_books"] == 1

    run = app_client.post("/api/duplicates/auto?sync=true", json={"dry_run": False})
    assert run.status_code == 200, run.text
    assert run.json()["deleted_books"] == 1
    assert app_client.get("/api/duplicates").json()["group_count"] == 0
    rerun = app_client.post("/api/duplicates/auto?sync=true", json={"dry_run": False})
    assert rerun.status_code == 200
    assert rerun.json()["deleted_books"] == 0
    assert rerun.json()["groups_total"] == 0


def test_network_diagnostics_warn_loopback():
    loopback = Settings(host="127.0.0.1", port=8765, public_base_url=None)
    diag = network_diagnostics(loopback)
    assert diag["loopback_only"] is True
    assert diag["lan_reachable"] is False
    assert "手机扫码无法访问" in (diag["warning"] or "")
    assert diag["firewall"]["port"] == 8765

    wildcard = Settings(host="0.0.0.0", port=8765, public_base_url=None)
    diag2 = network_diagnostics(wildcard)
    assert diag2["loopback_only"] is False
    assert diag2["lan_reachable"] is True
    assert diag2["warning"] is None


