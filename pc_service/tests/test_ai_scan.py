from __future__ import annotations

import json
from pathlib import Path

from fastapi.testclient import TestClient

import app.ai as ai_module


def test_ai_only_for_unclassified_and_never_sends_full_text(app_client: TestClient, settings, tmp_path: Path, monkeypatch):
    settings.ai_enabled = True
    settings.ai_base_url = "http://127.0.0.1:9/v1"
    settings.ai_api_key = "test-key"
    settings.ai_model = "test-model"
    settings.ai_send_intro = True
    settings.ai_send_metadata = True

    calls: list[dict] = []

    def fake_post(url, headers, payload, timeout):
        calls.append({"url": url, "headers": headers, "payload": payload, "timeout": timeout})
        content = json.dumps(
            {"category": "轻小说/校园日常", "tags": ["校园", "日常"], "status": "serializing"},
            ensure_ascii=False,
        )
        return {"choices": [{"message": {"content": content}}]}

    monkeypatch.setattr(ai_module, "_post_json", fake_post)

    root = tmp_path / "lib"
    root.mkdir()
    (root / "无题小说.txt").write_text("SECRET_FULL_TEXT_SHOULD_NOT_BE_SENT 正文内容足够长。", encoding="utf-8")
    (root / "《斗破苍穹》作者：天蚕土豆.txt").write_text("斗破正文。", encoding="utf-8")

    assert app_client.post("/api/folders", json={"path": str(root)}).status_code == 201
    assert app_client.post("/api/scan?sync=true").status_code == 200

    books = {b["title"]: b for b in app_client.get("/api/books").json()["items"]}
    unmatched = books["无题小说"]
    matched = books["斗破苍穹"]

    assert matched["category"] == "玄幻/东方玄幻"
    assert matched["category_source"] == "rules"
    assert unmatched["category"] == "轻小说/校园日常"
    assert unmatched["category_source"] == "ai"
    assert unmatched["status"] == "serializing"
    assert "校园" in unmatched["tags"]

    # Rules matched book never calls the AI; unmatched does once.
    assert len(calls) == 1
    call = calls[0]
    assert call["url"] == "http://127.0.0.1:9/v1/chat/completions"
    assert call["headers"]["Authorization"] == "Bearer test-key"
    serialized = json.dumps(call["payload"], ensure_ascii=False)
    assert "SECRET_FULL_TEXT_SHOULD_NOT_BE_SENT" not in serialized
    assert "无题小说" in serialized


def test_ai_disabled_by_default_if_not_configured(app_client: TestClient, settings, tmp_path: Path):
    assert settings.ai_configured() is False
    root = tmp_path / "lib"
    root.mkdir()
    (root / "无题小说.txt").write_text("正文。", encoding="utf-8")
    assert app_client.post("/api/folders", json={"path": str(root)}).status_code == 201
    assert app_client.post("/api/scan?sync=true").status_code == 200
    book = app_client.get("/api/books").json()["items"][0]
    assert book["category"] != "未分类"
    assert book["category_source"] in ("fallback", "rules")
