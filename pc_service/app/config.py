from __future__ import annotations

import ipaddress
import json
import os
import socket
from dataclasses import dataclass, field
from pathlib import Path

SERVICE_ROOT = Path(__file__).resolve().parent.parent
REPO_ROOT = SERVICE_ROOT.parent
DEFAULT_TAXONOMY_PATH = REPO_ROOT / "shared" / "taxonomy" / "book_taxonomy.json"

# Formats the phone App can consume directly.
DIRECT_UPLOAD_FORMATS = ("epub", "txt", "cbz")
# Formats that can be converted to EPUB through Calibre's ebook-convert.
CONVERTIBLE_FORMATS = ("mobi", "azw3", "azw", "docx", "fb2", "pdf")

DEFAULT_TRANSFER_TTL_SECONDS = 300
DEFAULT_TRANSFER_MAX_BYTES = 2 * 1024 * 1024 * 1024
DEFAULT_TRANSFER_EXTENSIONS = ("epub", "txt", "cbz")
DEFAULT_MAX_ARCHIVE_DEPTH = 2
DEFAULT_MAX_EXTRACT_BYTES = 4 * 1024 * 1024 * 1024
DEFAULT_MAX_EXTRACT_FILES = 5000
DEFAULT_MAX_ARCHIVE_ENTRIES = 20000


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        return int(raw)
    except ValueError:
        return default


def _env_bool(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


@dataclass
class Settings:
    data_dir: Path = field(default_factory=lambda: SERVICE_ROOT / ".data")
    library_path: Path | None = None
    host: str = "0.0.0.0"
    port: int = 8765
    public_base_url: str | None = None
    taxonomy_path: Path = DEFAULT_TAXONOMY_PATH
    transfer_ttl_seconds: int = DEFAULT_TRANSFER_TTL_SECONDS
    transfer_max_bytes: int = DEFAULT_TRANSFER_MAX_BYTES
    transfer_allowed_extensions: tuple[str, ...] = DEFAULT_TRANSFER_EXTENSIONS
    max_archive_depth: int = DEFAULT_MAX_ARCHIVE_DEPTH
    max_extract_bytes: int = DEFAULT_MAX_EXTRACT_BYTES
    max_extract_files: int = DEFAULT_MAX_EXTRACT_FILES
    max_archive_entries: int = DEFAULT_MAX_ARCHIVE_ENTRIES
    calibre_convert: str | None = None
    delete_originals: bool = False
    auto_dedupe: bool = False
    scan_workers: int = field(default_factory=lambda: max(1, min(8, os.cpu_count() or 1)))
    zstd_level: int = 4
    ai_enabled: bool = False
    ai_base_url: str = ""
    ai_api_key: str = ""
    ai_model: str = ""
    ai_send_intro: bool = True
    ai_send_metadata: bool = True
    ai_timeout_seconds: float = 15.0

    def __post_init__(self) -> None:
        self.data_dir = Path(self.data_dir)
        if self.library_path is not None:
            self.library_path = Path(self.library_path)
        self.taxonomy_path = Path(self.taxonomy_path)
        self.transfer_allowed_extensions = tuple(
            ext.lower().lstrip(".") for ext in self.transfer_allowed_extensions
        )

    @classmethod
    def from_env(cls, data_dir: str | Path | None = None) -> "Settings":
        env_data = os.environ.get("PC_SERVICE_DATA_DIR")
        resolved_data = Path(data_dir) if data_dir is not None else Path(env_data) if env_data else SERVICE_ROOT / ".data"
        library_raw = os.environ.get("PC_SERVICE_LIBRARY_PATH", "").strip()
        allowed_raw = os.environ.get("PC_SERVICE_TRANSFER_EXTENSIONS", "")
        allowed = tuple(e.strip() for e in allowed_raw.split(",") if e.strip()) or DEFAULT_TRANSFER_EXTENSIONS
        public_base = os.environ.get("PC_SERVICE_PUBLIC_BASE_URL", "").strip() or None
        taxonomy_raw = os.environ.get("PC_SERVICE_TAXONOMY_PATH", "").strip()
        settings = cls(
            data_dir=resolved_data,
            library_path=Path(library_raw) if library_raw else None,
            host=os.environ.get("PC_SERVICE_HOST", "0.0.0.0"),
            port=_env_int("PC_SERVICE_PORT", 8765),
            public_base_url=public_base,
            taxonomy_path=Path(taxonomy_raw) if taxonomy_raw else DEFAULT_TAXONOMY_PATH,
            transfer_ttl_seconds=_env_int("PC_SERVICE_TRANSFER_TTL_SECONDS", DEFAULT_TRANSFER_TTL_SECONDS),
            transfer_max_bytes=_env_int("PC_SERVICE_TRANSFER_MAX_BYTES", DEFAULT_TRANSFER_MAX_BYTES),
            transfer_allowed_extensions=allowed,
            max_archive_depth=_env_int("PC_SERVICE_MAX_ARCHIVE_DEPTH", DEFAULT_MAX_ARCHIVE_DEPTH),
            max_extract_bytes=_env_int("PC_SERVICE_MAX_EXTRACT_BYTES", DEFAULT_MAX_EXTRACT_BYTES),
            max_extract_files=_env_int("PC_SERVICE_MAX_EXTRACT_FILES", DEFAULT_MAX_EXTRACT_FILES),
            max_archive_entries=_env_int("PC_SERVICE_MAX_ARCHIVE_ENTRIES", DEFAULT_MAX_ARCHIVE_ENTRIES),
            calibre_convert=os.environ.get("CALIBRE_EBOOK_CONVERT", "").strip() or None,
            delete_originals=_env_bool("PC_SERVICE_DELETE_ORIGINALS", False),
            auto_dedupe=_env_bool("PC_SERVICE_AUTO_DEDUPE", False),
            scan_workers=max(1, min(32, _env_int("PC_SERVICE_SCAN_WORKERS", max(1, min(8, os.cpu_count() or 1))))),
            zstd_level=max(1, min(22, _env_int("PC_SERVICE_ZSTD_LEVEL", 4))),
            ai_enabled=_env_bool("PC_SERVICE_AI_ENABLED", False),
            ai_base_url=os.environ.get("PC_SERVICE_AI_BASE_URL", "").strip(),
            ai_api_key=os.environ.get("PC_SERVICE_AI_API_KEY", "").strip(),
            ai_model=os.environ.get("PC_SERVICE_AI_MODEL", "").strip(),
            ai_send_intro=_env_bool("PC_SERVICE_AI_SEND_INTRO", True),
            ai_send_metadata=_env_bool("PC_SERVICE_AI_SEND_METADATA", True),
        )
        settings._load_file_config()
        return settings

    @property
    def config_file(self) -> Path:
        return self.data_dir / "config.json"

    def _load_file_config(self) -> None:
        if not self.config_file.exists():
            return
        try:
            data = json.loads(self.config_file.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            return
        ai = data.get("ai")
        scan = data.get("scan")
        if isinstance(scan, dict):
            if os.environ.get("PC_SERVICE_DELETE_ORIGINALS") is None and "delete_originals" in scan:
                self.delete_originals = bool(scan.get("delete_originals"))
            if os.environ.get("PC_SERVICE_AUTO_DEDUPE") is None and "auto_dedupe" in scan:
                self.auto_dedupe = bool(scan.get("auto_dedupe"))
            if os.environ.get("PC_SERVICE_SCAN_WORKERS") is None and "workers" in scan:
                try:
                    self.scan_workers = max(1, min(32, int(scan.get("workers"))))
                except (TypeError, ValueError):
                    pass
            if os.environ.get("PC_SERVICE_ZSTD_LEVEL") is None and "zstd_level" in scan:
                try:
                    self.zstd_level = max(1, min(22, int(scan.get("zstd_level"))))
                except (TypeError, ValueError):
                    pass
        if isinstance(ai, dict):
            # Env variables win when explicitly provided; file config fills the rest.
            env_enabled = os.environ.get("PC_SERVICE_AI_ENABLED")
            if env_enabled is None and "enabled" in ai:
                self.ai_enabled = bool(ai.get("enabled"))
            if not os.environ.get("PC_SERVICE_AI_BASE_URL") and ai.get("base_url"):
                self.ai_base_url = str(ai["base_url"]).strip()
            if not os.environ.get("PC_SERVICE_AI_API_KEY") and ai.get("api_key"):
                self.ai_api_key = str(ai["api_key"]).strip()
            if not os.environ.get("PC_SERVICE_AI_MODEL") and ai.get("model"):
                self.ai_model = str(ai["model"]).strip()
            if os.environ.get("PC_SERVICE_AI_SEND_INTRO") is None and "send_intro" in ai:
                self.ai_send_intro = bool(ai.get("send_intro"))
            if os.environ.get("PC_SERVICE_AI_SEND_METADATA") is None and "send_metadata" in ai:
                self.ai_send_metadata = bool(ai.get("send_metadata"))

    def save_file_config(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        existing: dict = {}
        if self.config_file.exists():
            try:
                existing = json.loads(self.config_file.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                existing = {}
        existing["ai"] = {
            "enabled": self.ai_enabled,
            "base_url": self.ai_base_url,
            "api_key": self.ai_api_key,
            "model": self.ai_model,
            "send_intro": self.ai_send_intro,
            "send_metadata": self.ai_send_metadata,
        }
        tmp = self.config_file.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(existing, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(self.config_file)

    def save_scan_config(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        existing: dict = {}
        if self.config_file.exists():
            try:
                existing = json.loads(self.config_file.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                existing = {}
        scan = existing.get("scan") if isinstance(existing.get("scan"), dict) else {}
        scan["delete_originals"] = bool(self.delete_originals)
        scan["auto_dedupe"] = bool(self.auto_dedupe)
        scan["workers"] = int(self.scan_workers)
        scan["zstd_level"] = int(self.zstd_level)
        existing["scan"] = scan
        tmp = self.config_file.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(existing, ensure_ascii=False, indent=2), encoding="utf-8")
        tmp.replace(self.config_file)

    @property
    def db_path(self) -> Path:
        """Path of the single portable container (.nrlib)."""
        return Path(self.library_path) if self.library_path is not None else self.data_dir / "library.nrlib"

    @property
    def tmp_dir(self) -> Path:
        return self.data_dir / "tmp"

    @property
    def snapshots_dir(self) -> Path:
        return self.data_dir / "snapshots"

    def ensure_dirs(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)

    def ai_configured(self) -> bool:
        return bool(self.ai_enabled and self.ai_base_url and self.ai_api_key and self.ai_model)

    def public_base_url_resolved(self) -> str:
        if self.public_base_url:
            return self.public_base_url.rstrip("/")
        return f"http://{detect_lan_ip()}:{self.port}"


def is_loopback_host(host: str | None) -> bool:
    """True when *host* only accepts connections from the same machine."""
    raw = (host or "").strip().lower().strip("[]")
    if raw in ("", "localhost", "loopback"):
        return True
    try:
        return ipaddress.ip_address(raw).is_loopback
    except ValueError:
        return False


def network_diagnostics(settings: Settings) -> dict:
    """Describe listen address, LAN reachability and firewall hints for the UI/health."""
    listen_host = str(settings.host or "")
    loopback = is_loopback_host(listen_host)
    lan_ip = detect_lan_ip()
    lan_url = f"http://{lan_ip}:{settings.port}"
    public_url = settings.public_base_url_resolved()
    warning = None
    if loopback:
        warning = (
            f"服务仅监听回环地址 {listen_host}:{settings.port}，手机扫码无法访问；"
            "请用 --host 0.0.0.0 启动服务。"
        )
    firewall_command = (
        "New-NetFirewallRule -DisplayName \"Night Reader PC Service\" "
        f"-Direction Inbound -Protocol TCP -LocalPort {settings.port} "
        "-Profile Private -Action Allow"
    )
    return {
        "listen_host": listen_host,
        "listen_port": int(settings.port),
        "lan_ip": lan_ip,
        "lan_url": lan_url,
        "public_base_url": public_url,
        "loopback_only": loopback,
        "lan_reachable": not loopback,
        "warning": warning,
        "firewall": {
            "protocol": "TCP",
            "port": int(settings.port),
            "profile": "Private",
            "hint": (
                f"若手机无法打开扫码页面，请确认同一 WiFi 且 Windows 防火墙允许 "
                f"TCP {settings.port} 入站（专用网络）。"
            ),
            "powershell": firewall_command,
        },
    }


def detect_lan_ip() -> str:
    """Best-effort LAN IPv4 address for QR codes / deep links."""
    override = os.environ.get("PC_SERVICE_LAN_IP", "").strip()
    if override:
        return override
    ip = ""
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            # UDP connect does not send packets; it only asks the OS for the route.
            sock.connect(("8.8.8.8", 80))
            ip = sock.getsockname()[0]
        finally:
            sock.close()
    except OSError:
        ip = ""
    if not ip or ip.startswith("127."):
        try:
            for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
                candidate = info[4][0]
                if candidate and not candidate.startswith("127."):
                    ip = candidate
                    break
        except OSError:
            pass
    return ip or "127.0.0.1"


def resolve_calibre_command(settings: Settings) -> list[str] | None:
    """Return the command prefix for ebook-convert, if available.

    ``calibre_convert`` / ``CALIBRE_EBOOK_CONVERT`` may be a plain executable
    path or a quoted command prefix (useful for wrappers and tests).
    """
    import shlex
    import shutil

    candidates: list[str] = []
    if settings.calibre_convert:
        candidates.append(settings.calibre_convert)
    env_value = os.environ.get("CALIBRE_EBOOK_CONVERT", "").strip()
    if env_value:
        candidates.append(env_value)
    candidates.append("ebook-convert")
    for raw in candidates:
        s = raw.strip()
        if not s:
            continue
        parts: list[str]
        if os.name == "nt" and not s.startswith(('"', "'")):
            if Path(s).exists():
                parts = [s]
            else:
                try:
                    parts = shlex.split(s, posix=False)
                except ValueError:
                    parts = [s]
                parts = [p[1:-1] if len(p) >= 2 and p[0] == p[-1] and p[0] in "\"'" else p for p in parts]
        else:
            try:
                parts = shlex.split(s, posix=True)
            except ValueError:
                parts = [s.strip('"').strip("'")]
        if not parts:
            continue
        exe = parts[0]
        if Path(exe).exists() and Path(exe).is_file():
            return [str(Path(exe).resolve()), *parts[1:]]
        resolved = shutil.which(exe)
        if resolved:
            return [resolved, *parts[1:]]
    # Common Windows install path.
    for base in (Path(os.environ.get("PROGRAMFILES", "C:/Program Files")), Path(os.environ.get("PROGRAMFILES(X86)", "C:/Program Files (x86)"))):
        guess = base / "Calibre2" / "ebook-convert.exe"
        if guess.exists():
            return [str(guess)]
    return None


def find_calibre_convert(settings: Settings) -> str | None:
    """Return executable path if Calibre ebook-convert is available."""
    cmd = resolve_calibre_command(settings)
    if not cmd:
        return None
    return cmd[0]
