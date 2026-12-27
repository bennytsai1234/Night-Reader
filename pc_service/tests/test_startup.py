from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

PC_SERVICE_DIR = Path(__file__).resolve().parents[1]


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _request(url: str, *, method: str = "GET", data: dict | None = None, timeout: float = 5.0):
    body = None
    headers = {}
    if data is not None:
        body = json.dumps(data).encode("utf-8")
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.status, resp.headers, resp.read()


def _wait_health(base_url: str, proc: subprocess.Popen, timeout: float = 25.0):
    deadline = time.time() + timeout
    last_err: Exception | None = None
    while time.time() < deadline:
        if proc.poll() is not None:
            out, err = proc.communicate()
            raise AssertionError(f"server exited early ({proc.returncode}): {out}\n{err}")
        try:
            status, _, body = _request(base_url + "/api/health", timeout=1.0)
            if status == 200 and json.loads(body)["status"] == "ok":
                return
        except Exception as exc:  # noqa: BLE001
            last_err = exc
            time.sleep(0.2)
    raise AssertionError(f"server did not become healthy: {last_err}")


def test_real_server_startup_smoke(tmp_path: Path):
    port = _free_port()
    data_dir = tmp_path / "data"
    books_dir = tmp_path / "books"
    books_dir.mkdir()
    (books_dir / "《冒烟测试》作者：测试员.txt").write_text("冒烟测试正文内容。", encoding="utf-8")

    env = os.environ.copy()
    env["PYTHONUNBUFFERED"] = "1"
    env.pop("PC_SERVICE_AI_ENABLED", None)
    proc = subprocess.Popen(
        [
            sys.executable,
            "run.py",
            "--host",
            "127.0.0.1",
            "--port",
            str(port),
            "--data-dir",
            str(data_dir),
            "--public-base-url",
            f"http://192.168.1.50:{port}",
            "--folder",
            str(books_dir),
            "--log-level",
            "warning",
        ],
        cwd=str(PC_SERVICE_DIR),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    base = f"http://127.0.0.1:{port}"
    try:
        _wait_health(base, proc)
        status, _, body = _request(base + "/api/health")
        assert status == 200
        health = json.loads(body)
        assert health["listen_host"] == "127.0.0.1"
        assert health["loopback_only"] is True
        assert "手机扫码无法访问" in health["warning"]
        assert health["firewall"]["port"] == port

        status, headers, body = _request(base + "/")
        assert status == 200
        assert "text/html" in headers.get("Content-Type", "")
        assert "夜读" in body.decode("utf-8")

        status, _, body = _request(base + "/api/folders")
        folders = json.loads(body)["items"]
        assert len(folders) == 1
        assert Path(folders[0]["path"]) == books_dir.resolve()

        status, _, body = _request(base + "/api/scan", method="POST", data={"sync": True})
        assert status == 200
        scan = json.loads(body)
        assert scan["status"] == "completed"
        assert scan["report"]["books_added"] == 1

        status, _, body = _request(base + "/api/books")
        items = json.loads(body)["items"]
        assert len(items) == 1
        book = items[0]
        assert book["title"] == "冒烟测试"

        status, _, body = _request(base + f"/api/books/{book['id']}/transfer-token", method="POST")
        assert status == 200
        token_data = json.loads(body)
        status, headers, body = _request(base + f"/t/{token_data['token']}")
        assert status == 200
        assert "冒烟测试" in body.decode("utf-8")
        status, _, body = _request(base + f"/api/transfer/{token_data['token']}")
        assert status == 200
        assert body.decode("utf-8") == "冒烟测试正文内容。"
        try:
            _request(base + f"/api/transfer/{token_data['token']}")
            raise AssertionError("one-time token should be consumed")
        except urllib.error.HTTPError as exc:
            assert exc.code == 410
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=8)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=5)
        stderr_text = ""
        if proc.stdout:
            proc.stdout.close()
        if proc.stderr:
            stderr_text = proc.stderr.read()
            proc.stderr.close()
        assert "手机扫码无法访问" in stderr_text
