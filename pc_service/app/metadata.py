from __future__ import annotations

import base64
import hashlib
import html as html_lib
import posixpath
import re
import unicodedata
import xml.etree.ElementTree as ET
import zipfile
from dataclasses import dataclass, field
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote

from charset_normalizer import from_bytes

DEFAULT_STATUS_KEYWORDS = {
    "serializing": ["连载", "連載", "连载中", "連載中", "更新中", "未完結", "未完结", "未完本", "ongoing", "serializing", "in progress", "updating"],
    "completed": ["完结", "完結", "已完结", "已完結", "全本", "完本", "已完本", "completed", "complete", "finished"],
}

IMAGE_EXTS = {"jpg", "jpeg", "png", "webp", "gif"}
IMAGE_MIME = {
    "jpg": "image/jpeg",
    "jpeg": "image/jpeg",
    "png": "image/png",
    "webp": "image/webp",
    "gif": "image/gif",
}
MAX_COVER_BYTES = 12 * 1024 * 1024
MAX_INTRO_CHARS = 5000

# CJK Unified Ideographs + extensions + compatibility + ideographic zero.
CJK_RANGES = [
    (0x3007, 0x3007),
    (0x3400, 0x4DBF),
    (0x4E00, 0x9FFF),
    (0xF900, 0xFAFF),
    (0x20000, 0x2A6DF),
    (0x2A700, 0x2B73F),
    (0x2B740, 0x2B81F),
    (0x2B820, 0x2CEAF),
    (0x2CEB0, 0x2EBEF),
    (0x2F800, 0x2FA1F),
    (0x30000, 0x3134F),
]
_CJK_PATTERN = "".join(
    re.escape(chr(lo)) + "-" + re.escape(chr(hi)) for lo, hi in CJK_RANGES
)
CJK_RE = re.compile("[" + _CJK_PATTERN + "]")
ALNUM_RUN_RE = re.compile(r"[^\W_]+", re.UNICODE)
ALNUM_NON_CJK_RE = re.compile(r"[^\W_" + _CJK_PATTERN + r"]+", re.UNICODE)
_FAST_WORD_CHARS_RE = re.compile(r"[0-9A-Za-z" + _CJK_PATTERN + r"]+")
_ASCII_ALNUM_RE = re.compile(r"[A-Za-z0-9]+")

# NFKC only matters for word counting/fingerprinting when it can change a
# character into (or from) a letter/digit, a CJK ideograph, or an ASCII
# underscore.  Common CJK punctuation (，。、“”…) is ignored by both passes, so
# skipping NFKC for it keeps bulk scans fast while staying byte-for-byte
# identical for normal novels.  These ranges cover all realistic text inputs;
# anything else falls through to full NFKC normalization.
_NFKC_SENSITIVE_RANGES = (
    (0x00B2, 0x00B3), (0x00B9, 0x00B9), (0x00BC, 0x00BE),
    (0x2070, 0x209F), (0x2160, 0x217F), (0x2460, 0x24FF),
    (0x3300, 0x33FF), (0xF900, 0xFAFF), (0xFB00, 0xFB4F),
    (0xFF10, 0xFF19), (0xFF21, 0xFF3A), (0xFF3F, 0xFF3F),
    (0xFF41, 0xFF5A), (0xFF66, 0xFF9F),
    (0x2F800, 0x2FA1F),
)
_NFKC_SENSITIVE_RE = re.compile(
    "[" + "".join(re.escape(chr(lo)) + "-" + re.escape(chr(hi)) if lo != hi else re.escape(chr(lo))
                  for lo, hi in _NFKC_SENSITIVE_RANGES) + "]"
)


@dataclass
class TextStats:
    word_count: int
    fingerprint: str | None


def sha256_file(path: Path, chunk_size: int = 1024 * 1024) -> str:
    """Streaming SHA-256 of a file."""
    hasher = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(chunk_size)
            if not chunk:
                break
            hasher.update(chunk)
    return hasher.hexdigest()


@dataclass
class BookMeta:
    title: str = ""
    author: str = ""
    intro: str = ""
    tags: list[str] = field(default_factory=list)
    status: str = "unknown"
    cover: bytes | None = None
    cover_ext: str | None = None
    word_count: int = 0
    text_fingerprint: str | None = None
    metadata: dict = field(default_factory=dict)


def text_stats(text: str) -> TextStats:
    """CJK-aware word count + normalized text fingerprint.

    One CJK ideograph counts as one word/character; each contiguous run of
    non-CJK letters/digits counts as one word. Punctuation and whitespace are
    ignored. The fingerprint hashes the NFKC-casefolded alphanumeric sequence
    without whitespace/punctuation, so the same text in TXT and EPUB matches.
    """
    source = text or ""
    nfkc = bool(_NFKC_SENSITIVE_RE.search(source))
    norm = unicodedata.normalize("NFKC", source).casefold() if nfkc else source.casefold()
    if not norm:
        return TextStats(word_count=0, fingerprint=None)
    if len(source) > 200_000 and not nfkc:
        # Bulk fast path: ASCII + CJK alnum only (covers virtually all Chinese
        # books); skips slow Unicode-category lookups and keeps exact stats for
        # small inputs/tests and NFKC-sensitive texts.
        filtered = "".join(_FAST_WORD_CHARS_RE.findall(norm))
        ascii_tokens = _ASCII_ALNUM_RE.findall(filtered)
        non_cjk_chars = sum(len(tok) for tok in ascii_tokens)
        word_count = len(filtered) - non_cjk_chars + len(ascii_tokens)
    else:
        filtered = "".join(ALNUM_RUN_RE.findall(norm))
        non_cjk_tokens = ALNUM_NON_CJK_RE.findall(norm)
        non_cjk_chars = sum(len(tok) for tok in non_cjk_tokens)
        word_count = len(filtered) - non_cjk_chars + len(non_cjk_tokens)
    fingerprint = hashlib.sha256(filtered.encode("utf-8")).hexdigest() if filtered else None
    return TextStats(word_count=word_count, fingerprint=fingerprint)


def decode_text_bytes(data: bytes) -> str:
    if not data:
        return ""
    if data.startswith(b"\xef\xbb\xbf"):
        return data[3:].decode("utf-8", errors="replace")
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        return data.decode("utf-16", errors="replace")
    for enc in ("utf-8", "gb18030", "big5", "shift_jis"):
        try:
            return data.decode(enc)
        except UnicodeDecodeError:
            continue
    try:
        best = from_bytes(data).best()
        if best is not None:
            return str(best)
    except Exception:
        pass
    return data.decode("utf-8", errors="replace")


class _HTMLTextExtractor(HTMLParser):
    SKIP_TAGS = {"script", "style", "head", "title"}

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._skip_depth = 0
        self.parts: list[str] = []

    def handle_starttag(self, tag: str, attrs) -> None:
        if tag.lower() in self.SKIP_TAGS:
            self._skip_depth += 1

    def handle_endtag(self, tag: str) -> None:
        if tag.lower() in self.SKIP_TAGS and self._skip_depth > 0:
            self._skip_depth -= 1

    def handle_data(self, data: str) -> None:
        if self._skip_depth == 0 and data:
            self.parts.append(data)


_HTML_COMMENT_RE = re.compile(r"<!--.*?-->", re.DOTALL)
_HTML_SKIP_RE = re.compile(
    r"<(script|style|head|title)\b[^>]*>.*?</\1\s*>", re.DOTALL | re.IGNORECASE
)
_HTML_TAG_RE = re.compile(r"<[^>]+>")


def html_to_text(markup: str) -> str:
    if not markup:
        return ""
    # Fast path for well-formed XHTML (the common case in EPUBs).  Regex
    # stripping is much faster than HTMLParser on multi-megabyte chapters.
    if "<" not in markup:
        return " ".join(html_lib.unescape(markup).split())
    plain = _HTML_COMMENT_RE.sub("", markup)
    plain = _HTML_SKIP_RE.sub("", plain)
    plain = _HTML_TAG_RE.sub("", plain)
    plain = html_lib.unescape(plain)
    return " ".join(plain.split())


def clean_intro(text: str, max_chars: int = MAX_INTRO_CHARS) -> str:
    if not text:
        return ""
    plain = html_to_text(text) if re.search(r"<[a-zA-Z][^>]*>", text) else text
    plain = html_lib.unescape(plain)
    lines = [" ".join(line.split()) for line in plain.replace("\r\n", "\n").replace("\r", "\n").split("\n")]
    out: list[str] = []
    blank = 0
    for line in lines:
        if not line:
            blank += 1
            if blank <= 1 and out:
                out.append("")
            continue
        blank = 0
        out.append(line)
    cleaned = "\n".join(out).strip()
    if len(cleaned) > max_chars:
        cleaned = cleaned[: max_chars - 1].rstrip() + "…"
    return cleaned


def detect_status(strings: list[str], status_keywords: dict | None = None) -> str:
    keywords = status_keywords or DEFAULT_STATUS_KEYWORDS
    serial = [k.casefold() for k in keywords.get("serializing", [])]
    done = [k.casefold() for k in keywords.get("completed", [])]
    for value in strings:
        if not value:
            continue
        text = unicodedata.normalize("NFKC", str(value)).casefold()
        # "未完结" contains "完结": check serializing patterns first.
        if any(k in text for k in serial):
            return "serializing"
        if any(k in text for k in done):
            return "completed"
    return "unknown"


def _clean_title(value: str) -> str:
    value = re.sub(r"\s+", " ", value or "").strip()
    value = re.sub(r"^[\s\-–—_·.,，。:：]+|[\s\-–—_·.,，。:：]+$", "", value)
    return value.strip()


_DEFAULT_KNOWN_TAGS = {
    "精校版", "精校", "校对", "全本", "完本", "完结", "连载", "插图", "漫画",
    "合集", "外传", "番外", "VIP", "TXT", "EPUB", "MOBI", "AZW3", "小说",
}


def parse_filename(path: Path, status_keywords: dict | None = None, known_terms: set[str] | None = None) -> dict:
    """Extract title/author/status/tags from a book filename."""
    stem = path.stem if path.suffix else path.name
    # Strip double suffix such as ".tar" irrelevant for books; keep normal.
    keywords = status_keywords or DEFAULT_STATUS_KEYWORDS
    known = set(_DEFAULT_KNOWN_TAGS)
    if known_terms:
        known.update(known_terms)
    status_words = {k for k in keywords.get("serializing", []) + keywords.get("completed", [])}

    tags: list[str] = []
    # Author: 作者：xxx / 作者 xxx
    author = ""
    author_re = re.compile(r"(?:作\s*者|作\s*者名)\s*[:：]?\s*([^\[\]【】()（）/\\|]+)")
    m = author_re.search(stem)
    if m:
        author = _clean_title(m.group(1))
        stem = author_re.sub(" ", stem)

    # Bracketed metadata tags: [完结] 【玄幻】 (精校版)
    bracket_re = re.compile(r"[\[【(（]([^\[\]【】()（）]{1,40})[\]】)）]")

    def _bracket_sub(match: re.Match) -> str:
        content = match.group(1).strip()
        compact = content.replace(" ", "")
        is_known = compact in known or any(tag.casefold() == compact.casefold() for tag in known)
        is_status = detect_status([content], keywords) != "unknown"
        is_tag_like = bool(
            re.search(r"(精校|校对|完结|完本|连载|全本|插图|漫画|合集|番外|外传|\d+\s*字|第.{1,4}卷|重制|修订|TXT|EPUB|VIP)", content, re.I)
        )
        if is_status:
            return " "
        if is_known or is_tag_like:
            if compact and compact not in tags:
                tags.append(compact)
            return " "
        return match.group(0)

    without_brackets = bracket_re.sub(_bracket_sub, stem)

    # Title: prefer 《...》
    book_title_match = re.search(r"《([^》]+)》", stem)
    if book_title_match:
        title = _clean_title(book_title_match.group(1))
    else:
        title = _clean_title(without_brackets)
        # "书名 - 作者" fallback when no explicit author.
        if not author:
            for sep in (" - ", " — ", " – ", "－"):
                if sep in title and title.count(sep) == 1:
                    left, right = [p.strip() for p in title.split(sep, 1)]
                    if left and right and len(right) <= 24 and not re.search(r"[，。！？,.!?]", right):
                        title, author = left, right
                        break
        # Leading "name 著" pattern.
        if not author:
            m2 = re.match(r"^(.+?)\s+著$", title)
            if m2:
                title = _clean_title(m2.group(1))
                author = _clean_title(stem[len(m2.group(1)):].replace("著", "").strip(" -_")) or ""

    if not title:
        title = _clean_title(path.stem) or path.stem or "未命名"

    status = detect_status([path.stem], keywords)
    return {"title": title, "author": _clean_title(author), "status": status, "tags": tags}


def parse_head_metadata(text: str) -> dict:
    """Parse 书名/作者/简介 fields from the beginning of a TXT file."""
    head = text[:8000]
    result: dict = {"title": "", "author": "", "intro": "", "status": ""}
    lines = head.replace("\r\n", "\n").replace("\r", "\n").split("\n")[:120]
    intro_lines: list[str] = []
    collecting_intro = False
    field_re = {
        "title": re.compile(r"^\s*(?:书\s*名|書\s*名|Title)\s*[:：]\s*(.+)$", re.I),
        "author": re.compile(r"^\s*(?:作\s*者|Author)\s*[:：]\s*(.+)$", re.I),
        "intro": re.compile(r"^\s*(?:简\s*介|簡\s*介|内容简介|內容簡介|简介|Description)\s*[:：]\s*(.*)$", re.I),
        "status": re.compile(r"^\s*(?:状\s*态|狀\s*態|连载状态|Status)\s*[:：]\s*(.+)$", re.I),
    }
    for line in lines:
        stripped = line.strip()
        if collecting_intro:
            if not stripped:
                if intro_lines:
                    break
                continue
            if any(rx.match(line) for rx in field_re.values()) or len("".join(intro_lines)) > 1500:
                collecting_intro = False
            else:
                intro_lines.append(stripped)
                continue
        matched = False
        for key, rx in field_re.items():
            m = rx.match(line)
            if not m:
                continue
            value = m.group(1).strip()
            if key == "intro":
                if value:
                    intro_lines.append(value)
                collecting_intro = True
            elif value and not result.get(key):
                result[key] = _clean_title(value) if key != "intro" else value
            matched = True
            break
        if matched:
            continue
        # Stop early once body starts (after metadata lines).
        if stripped and result["title"] and not re.match(r"^[《（(【\[]", stripped):
            # Only stop if it looks like prose, not another metadata line.
            if len(stripped) > 60:
                break
    if intro_lines:
        result["intro"] = clean_intro("\n".join(intro_lines))
    return result


def sniff_image_ext(data: bytes) -> str | None:
    if not data or len(data) < 12:
        return None
    if data.startswith(b"\xff\xd8\xff"):
        return "jpg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "png"
    if data[:6] in (b"GIF87a", b"GIF89a"):
        return "gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "webp"
    return None


def _read_limited(stream, limit: int = MAX_COVER_BYTES + 1) -> bytes:
    chunks: list[bytes] = []
    total = 0
    while True:
        chunk = stream.read(64 * 1024)
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            return b""
        chunks.append(chunk)
    return b"".join(chunks)


def find_sidecar_cover(book_path: Path) -> tuple[bytes | None, str | None]:
    stem = book_path.stem
    candidates: list[Path] = []
    for prefix in (stem, f"{stem}.cover", f"{stem}-cover"):
        for ext in ("jpg", "jpeg", "png", "webp", "gif"):
            candidates.append(book_path.with_name(f"{prefix}.{ext}"))
    seen: set[str] = set()
    for candidate in candidates:
        key = str(candidate).lower()
        if key in seen:
            continue
        seen.add(key)
        if candidate.is_file():
            try:
                if candidate.stat().st_size > MAX_COVER_BYTES:
                    continue
                data = candidate.read_bytes()
            except OSError:
                continue
            ext = sniff_image_ext(data)
            if ext:
                return data, ext
    return None, None


def find_sidecar_intro(book_path: Path) -> str:
    stem = book_path.stem
    for name in (f"{stem}.intro.txt", f"{stem}.description.txt", f"{stem}.intro", f"{stem}.description"):
        candidate = book_path.with_name(name)
        if candidate.is_file():
            try:
                if candidate.stat().st_size > 256 * 1024:
                    continue
                return clean_intro(decode_text_bytes(candidate.read_bytes()))
            except OSError:
                continue
    return ""


def _dedupe_list(items: list[str]) -> list[str]:
    out: list[str] = []
    seen: set[str] = set()
    for item in items:
        item = (item or "").strip()
        if not item:
            continue
        key = item.casefold()
        if key in seen:
            continue
        seen.add(key)
        out.append(item)
    return out


def _zip_member_map(zf: zipfile.ZipFile) -> dict[str, str]:
    return {name.lower().replace("\\", "/"): name for name in zf.namelist()}


def _read_zip_member(zf: zipfile.ZipFile, member_map: dict[str, str], name: str, limit: int | None = None) -> bytes | None:
    key = posixpath.normpath(unquote(name).replace("\\", "/").lstrip("/")).lower()
    actual = member_map.get(key)
    if actual is None:
        # Try direct name (some zips include leading directories oddly).
        actual = name if name in zf.namelist() else None
    if actual is None:
        return None
    try:
        info = zf.getinfo(actual)
        if limit is not None and info.file_size > limit:
            return None
        with zf.open(info) as f:
            return _read_limited(f, limit if limit is not None else MAX_COVER_BYTES + 1)
    except (KeyError, OSError, zipfile.BadZipFile, RuntimeError):
        return None


def _local(tag: str) -> str:
    return tag.rsplit("}", 1)[-1]


def _find_text(element: ET.Element, name: str) -> str:
    for child in element.iter():
        if _local(child.tag) == name and child.text:
            return child.text.strip()
    return ""


def _iter_local(element: ET.Element, name: str):
    for child in element.iter():
        if _local(child.tag) == name:
            yield child


def _meta_content(opf_root: ET.Element) -> dict[str, str]:
    out: dict[str, str] = {}
    for meta in _iter_local(opf_root, "meta"):
        key = (meta.get("name") or meta.get("property") or "").strip().lower()
        value = (meta.get("content") or meta.text or "").strip()
        if key and value and key not in out:
            out[key] = value
    return out


def extract_epub(path: Path) -> BookMeta:
    meta = BookMeta()
    with zipfile.ZipFile(path) as zf:
        member_map = _zip_member_map(zf)
        container = _read_zip_member(zf, member_map, "META-INF/container.xml", limit=1024 * 1024)
        opf_name = ""
        if container:
            try:
                root = ET.fromstring(container)
                for rf in _iter_local(root, "rootfile"):
                    full_path = rf.get("full-path") or rf.get("fullpath")
                    if full_path:
                        opf_name = full_path
                        break
            except ET.ParseError:
                opf_name = ""
        if not opf_name:
            for key, actual in member_map.items():
                if key.endswith(".opf"):
                    opf_name = actual
                    break
        opf_data = _read_zip_member(zf, member_map, opf_name, limit=8 * 1024 * 1024) if opf_name else None
        if not opf_data:
            raise ValueError("EPUB 缺少 OPF 文件")
        opf_root = ET.fromstring(opf_data)
        opf_dir = posixpath.dirname(opf_name.replace("\\", "/"))
        metadata_el = _find_first(opf_root, "metadata")
        if metadata_el is None:
            metadata_el = opf_root
        title = _find_text(metadata_el, "title")
        creators = [
            "".join(el.itertext()).strip()
            for el in _iter_local(metadata_el, "creator")
            if "".join(el.itertext()).strip()
        ]
        description = ""
        subjects: list[str] = []
        language = _find_text(metadata_el, "language")
        publisher = _find_text(metadata_el, "publisher")
        date = _find_text(metadata_el, "date")
        identifier = _find_text(metadata_el, "identifier")
        for el in _iter_local(metadata_el, "description"):
            text = "".join(el.itertext()).strip()
            if text:
                description = text
                break
        for el in _iter_local(metadata_el, "subject"):
            text = "".join(el.itertext()).strip()
            if text:
                subjects.append(text)
        meta_map = _meta_content(metadata_el)
        series = meta_map.get("calibre:series") or meta_map.get("belongs-to-collection") or ""
        status_meta = ""
        for key in ("status", "book-status", "bookstatus", "连载状态", "狀態", "状态"):
            if key in meta_map:
                status_meta = meta_map[key]
                break
        for key, value in meta_map.items():
            if not status_meta and key.endswith("status"):
                status_meta = value
        # Manifest + spine
        manifest: dict[str, dict] = {}
        manifest_el = _find_first(opf_root, "manifest")
        if manifest_el is not None:
            for item in _iter_local(manifest_el, "item"):
                item_id = item.get("id") or ""
                if item_id:
                    manifest[item_id] = {
                        "id": item_id,
                        "href": item.get("href") or "",
                        "media_type": (item.get("media-type") or "").lower(),
                        "properties": (item.get("properties") or "").lower(),
                    }
        spine_ids: list[str] = []
        spine_el = _find_first(opf_root, "spine")
        if spine_el is not None:
            for ref in _iter_local(spine_el, "itemref"):
                idref = ref.get("idref")
                if idref:
                    spine_ids.append(idref)

        def resolve_member(href: str) -> str:
            joined = posixpath.normpath(posixpath.join(opf_dir, unquote(href))) if opf_dir else posixpath.normpath(unquote(href))
            return joined.lstrip("/")

        # Cover image
        cover_item = None
        cover_id = meta_map.get("cover", "")
        if cover_id and cover_id in manifest:
            cover_item = manifest[cover_id]
        if cover_item is None:
            for item in manifest.values():
                if "cover-image" in item["properties"].split():
                    cover_item = item
                    break
        if cover_item is None:
            for item in manifest.values():
                is_image = item["media_type"].startswith("image/") or item["href"].lower().rsplit(".", 1)[-1] in IMAGE_EXTS
                if is_image and ("cover" in item["id"].lower() or "cover" in item["href"].lower()):
                    cover_item = item
                    break
        if cover_item is None:
            for key, actual in member_map.items():
                base = posixpath.basename(key)
                if base.startswith("cover.") and base.rsplit(".", 1)[-1] in IMAGE_EXTS:
                    actual_href = actual
                    cover_item = {"href": actual_href, "id": "", "media_type": "", "properties": ""}
                    # Skip resolve_member for exact path fallback.
                    data = _read_zip_member(zf, member_map, actual_href, limit=MAX_COVER_BYTES)
                    ext = sniff_image_ext(data or b"")
                    if data and ext:
                        meta.cover = data
                        meta.cover_ext = ext
                    cover_item = None
                    break
        if cover_item is not None and meta.cover is None:
            cover_member = resolve_member(cover_item["href"])
            data = _read_zip_member(zf, member_map, cover_member, limit=MAX_COVER_BYTES)
            ext = sniff_image_ext(data or b"")
            if data and ext:
                meta.cover = data
                meta.cover_ext = ext

        # Body text from spine (fallback: all xhtml/html excluding nav/toc).
        chunks: list[str] = []
        seen_members: set[str] = set()
        for idref in spine_ids:
            item = manifest.get(idref)
            if not item:
                continue
            props = item["properties"].split()
            href_lower = item["href"].lower()
            if "nav" in props or posixpath.basename(href_lower) in {"nav.xhtml", "toc.xhtml", "toc.ncx"}:
                continue
            if not (item["media_type"] in {"application/xhtml+xml", "text/html"} or href_lower.endswith((".xhtml", ".html", ".htm"))):
                continue
            member = resolve_member(item["href"])
            raw = _read_zip_member(zf, member_map, member, limit=64 * 1024 * 1024)
            if raw is None:
                continue
            seen_members.add(member.lower())
            text = html_to_text(decode_text_bytes(raw))
            if text:
                chunks.append(text)
        if not chunks:
            for name in sorted(zf.namelist()):
                lower = name.lower()
                if lower in seen_members:
                    continue
                if not lower.endswith((".xhtml", ".html", ".htm")):
                    continue
                if any(part in lower for part in ("nav.xhtml", "toc.xhtml", "__macosx/")):
                    continue
                raw = _read_zip_member(zf, member_map, name, limit=64 * 1024 * 1024)
                if raw:
                    text = html_to_text(decode_text_bytes(raw))
                    if text:
                        chunks.append(text)
        body_text = "\n".join(chunks)
        stats = text_stats(body_text)
        meta.title = title
        meta.author = "、".join(_dedupe_list(creators))
        meta.intro = clean_intro(description)
        meta.tags = _dedupe_list(subjects)
        meta.word_count = stats.word_count
        meta.text_fingerprint = stats.fingerprint
        status_hints = []
        if status_meta:
            status_hints.append(status_meta)
        status_hints.extend(subjects)
        meta.metadata = {
            "subjects": subjects,
            "language": language,
            "publisher": publisher,
            "date": date,
            "identifier": identifier,
            "series": series,
            "opf_path": opf_name,
            "status_hints": status_hints,
            "has_text": bool(body_text),
            "word_count_source": "epub_text" if body_text else "unknown",
        }
    return meta


def _find_first(root: ET.Element, name: str) -> ET.Element | None:
    for el in root.iter():
        if _local(el.tag) == name:
            return el
    return None


def extract_txt(
    path: Path,
    status_keywords: dict | None,
    known_terms: set[str] | None,
    *,
    data: bytes | None = None,
    text: str | None = None,
) -> BookMeta:
    if text is None:
        text = decode_text_bytes(data if data is not None else path.read_bytes())
    meta = BookMeta()
    head = parse_head_metadata(text)
    fname = parse_filename(path, status_keywords, known_terms)
    meta.title = head["title"] or fname["title"]
    meta.author = head["author"] or fname["author"]
    meta.intro = head["intro"]
    meta.tags = list(fname["tags"])
    stats = text_stats(text)
    meta.word_count = stats.word_count
    meta.text_fingerprint = stats.fingerprint
    status_hints = [head["status"]] if head["status"] else []
    status_hints.extend(fname["tags"])
    meta.metadata = {
        "filename_tags": fname["tags"],
        "filename_status": fname["status"],
        "head_title": head["title"],
        "head_author": head["author"],
        "head_intro": head["intro"],
        "head_status": head["status"],
        "status_hints": status_hints,
        "encoding_guess": "utf-8",
        "has_text": True,
        "word_count_source": "txt_text",
    }
    return meta


def _natural_key(name: str):
    return [int(part) if part.isdigit() else part.lower() for part in re.split(r"(\d+)", name)]


def extract_comic(path: Path, status_keywords: dict | None, known_terms: set[str] | None) -> BookMeta:
    meta = BookMeta()
    fname = parse_filename(path, status_keywords, known_terms)
    meta.title = fname["title"]
    meta.author = fname["author"]
    meta.tags = list(fname["tags"])
    with zipfile.ZipFile(path) as zf:
        member_map = _zip_member_map(zf)
        names = [i.filename for i in zf.infolist() if not i.is_dir()]
        images = []
        for name in names:
            lower = name.lower().replace("\\", "/")
            if "__macosx/" in lower or posixpath.basename(lower).startswith("."):
                continue
            ext = lower.rsplit(".", 1)[-1] if "." in lower else ""
            if ext in {"jpg", "jpeg", "png", "webp", "gif", "bmp"}:
                images.append(name)
        images.sort(key=_natural_key)
        comic_info = None
        for name in names:
            if posixpath.basename(name).lower() == "comicinfo.xml":
                comic_info = _read_zip_member(zf, member_map, name, limit=2 * 1024 * 1024)
                break
        if images:
            first = images[0]
            info = zf.getinfo(first)
            if info.file_size <= MAX_COVER_BYTES:
                data = _read_zip_member(zf, member_map, first, limit=MAX_COVER_BYTES)
                ext = sniff_image_ext(data or b"")
                if data and ext:
                    meta.cover = data
                    meta.cover_ext = ext
        info_title = info_writer = info_summary = ""
        info_subjects: list[str] = []
        page_count = len(images)
        if comic_info:
            try:
                root = ET.fromstring(comic_info)
                info_title = _find_text(root, "Title")
                info_writer = _find_text(root, "Writer") or _find_text(root, "Penciller")
                info_summary = _find_text(root, "Summary")
                genre = _find_text(root, "Genre")
                if genre:
                    info_subjects = [g.strip() for g in re.split(r"[,，;；/]", genre) if g.strip()]
                pages_text = _find_text(root, "PageCount")
                if pages_text.isdigit():
                    page_count = int(pages_text)
            except ET.ParseError:
                pass
        if info_title:
            meta.title = info_title
        if info_writer:
            meta.author = info_writer
        if info_summary:
            meta.intro = clean_intro(info_summary)
        meta.tags = _dedupe_list(meta.tags + info_subjects)
        meta.metadata = {
            "filename_tags": fname["tags"],
            "filename_status": fname["status"],
            "status_hints": info_subjects,
            "page_count": page_count,
            "subjects": info_subjects,
            "has_text": False,
            "word_count_source": "comic_no_text",
        }
    return meta


def extract_docx(path: Path, status_keywords: dict | None, known_terms: set[str] | None) -> BookMeta:
    meta = BookMeta()
    fname = parse_filename(path, status_keywords, known_terms)
    meta.title = fname["title"]
    meta.author = fname["author"]
    meta.tags = list(fname["tags"])
    with zipfile.ZipFile(path) as zf:
        member_map = _zip_member_map(zf)
        core = _read_zip_member(zf, member_map, "docProps/core.xml", limit=2 * 1024 * 1024)
        subjects: list[str] = []
        keywords: list[str] = []
        status_meta = ""
        if core:
            try:
                root = ET.fromstring(core)
                core_title = _find_text(root, "title")
                creator = _find_text(root, "creator")
                subject = _find_text(root, "subject")
                description = _find_text(root, "description")
                kw = _find_text(root, "keywords")
                category = _find_text(root, "category")
                if core_title:
                    meta.title = core_title
                if creator:
                    meta.author = creator
                if description:
                    meta.intro = clean_intro(description)
                if subject:
                    subjects.append(subject)
                if category:
                    subjects.append(category)
                if kw:
                    keywords = [k.strip() for k in re.split(r"[,，;；]", kw) if k.strip()]
                    subjects.extend(keywords)
                meta.metadata = {"language": _find_text(root, "language")}
                meta.metadata["core_status"] = status_meta
            except ET.ParseError:
                meta.metadata = {}
        doc = _read_zip_member(zf, member_map, "word/document.xml", limit=128 * 1024 * 1024)
        text = ""
        if doc:
            try:
                root = ET.fromstring(doc)
                paragraphs: list[str] = []
                for p in _iter_local(root, "p"):
                    pieces = [t.text or "" for t in p.iter() if _local(t.tag) == "t"]
                    line = "".join(pieces).strip()
                    if line:
                        paragraphs.append(line)
                text = "\n".join(paragraphs)
            except ET.ParseError:
                text = ""
        stats = text_stats(text)
        meta.word_count = stats.word_count
        meta.text_fingerprint = stats.fingerprint
        if meta.cover is None:
            thumb = _read_zip_member(zf, member_map, "docProps/thumbnail.jpeg", limit=MAX_COVER_BYTES)
            ext = sniff_image_ext(thumb or b"")
            if thumb and ext:
                meta.cover = thumb
                meta.cover_ext = ext
        meta.tags = _dedupe_list(meta.tags + subjects)
        meta.metadata.update(
            {
                "filename_tags": fname["tags"],
                "filename_status": fname["status"],
                "status_hints": subjects,
                "subjects": subjects,
                "has_text": bool(text),
                "word_count_source": "docx_text" if text else "unknown",
            }
        )
    return meta


def extract_fb2(path: Path, status_keywords: dict | None, known_terms: set[str] | None) -> BookMeta:
    meta = BookMeta()
    fname = parse_filename(path, status_keywords, known_terms)
    meta.title = fname["title"]
    meta.author = fname["author"]
    meta.tags = list(fname["tags"])
    data = path.read_bytes()
    root = ET.fromstring(data)
    book_title = _find_text(root, "book-title")
    if book_title:
        meta.title = book_title
    authors = []
    for author_el in _iter_local(root, "author"):
        parts = []
        for name in ("first-name", "middle-name", "last-name", "nickname"):
            t = _find_text(author_el, name)
            if t:
                parts.append(t)
        if parts:
            authors.append(" ".join(parts))
    if authors:
        meta.author = "、".join(_dedupe_list(authors))
    annotation = _find_first(root, "annotation")
    if annotation is not None:
        meta.intro = clean_intro("".join(annotation.itertext()))
    genres = [el.text.strip() for el in _iter_local(root, "genre") if el.text and el.text.strip()]
    meta.tags = _dedupe_list(meta.tags + genres)
    cover_data = None
    cover_ext = None
    cover_el = _find_first(root, "coverpage")
    if cover_el is not None:
        href = ""
        for image in _iter_local(cover_el, "image"):
            for attr_name, attr_val in image.attrib.items():
                if attr_name.endswith("href"):
                    href = attr_val
                    break
            if href:
                break
        if href.startswith("#"):
            binary_id = href[1:]
            for binary in _iter_local(root, "binary"):
                if binary.get("id") == binary_id and binary.text:
                    try:
                        raw = base64.b64decode("".join(binary.text.split()))
                        ext = sniff_image_ext(raw)
                        if ext:
                            cover_data, cover_ext = raw, ext
                    except Exception:
                        pass
                    break
    body_text_parts: list[str] = []
    for body in _iter_local(root, "body"):
        body_text_parts.append("".join(body.itertext()))
    body_text = "\n".join(body_text_parts)
    stats = text_stats(body_text)
    meta.word_count = stats.word_count
    meta.text_fingerprint = stats.fingerprint
    meta.cover = cover_data
    meta.cover_ext = cover_ext
    meta.metadata = {
        "filename_tags": fname["tags"],
        "filename_status": fname["status"],
        "status_hints": genres,
        "subjects": genres,
        "has_text": bool(body_text),
        "word_count_source": "fb2_text" if body_text else "unknown",
    }
    return meta


def _decode_mobi_string(data: bytes, encoding: int) -> str:
    if not data:
        return ""
    data = data.split(b"\x00", 1)[0]
    if encoding == 65001:
        return data.decode("utf-8", errors="replace")
    try:
        return data.decode("cp1252")
    except UnicodeDecodeError:
        return data.decode("utf-8", errors="replace")


def parse_mobi_exth(data: bytes) -> dict:
    """Best-effort MOBI/AZW3 EXTH metadata parser; never raises."""
    out: dict = {}
    try:
        if len(data) < 90 or data[60:68] not in (b"BOOKMOBI", b"TEXtREAd", b"TPZ3MOBI"):
            # Some books have 'BOOKMOBI' split check differently.
            if b"MOBI" not in data[60:80] and b"TEXt" not in data[60:68]:
                return out
        record0_offset = int.from_bytes(data[78:82], "big")
        record_count = int.from_bytes(data[76:78], "big")
        if record_count > 1 and len(data) >= 86 + 8:
            record1_offset = int.from_bytes(data[86:90], "big")
        else:
            record1_offset = len(data)
        if record0_offset <= 0 or record0_offset >= len(data):
            return out
        rec0 = data[record0_offset : min(record1_offset, len(data)) if record1_offset > record0_offset else len(data)]
        if len(rec0) < 24 or rec0[16:20] != b"MOBI":
            return out
        header_len = int.from_bytes(rec0[20:24], "big")
        encoding = int.from_bytes(rec0[28:32], "big")
        exth_flags = 0
        if len(rec0) >= 16 + 0x84:
            exth_flags = int.from_bytes(rec0[16 + 0x80 : 16 + 0x84], "big")
        # Full name (offset from start of record 0).
        if len(rec0) >= 16 + 0x58:
            full_name_offset = int.from_bytes(rec0[16 + 0x54 : 16 + 0x58], "big")
            full_name_length = int.from_bytes(rec0[16 + 0x58 : 16 + 0x5C], "big")
            if 0 < full_name_offset < len(rec0) and 0 < full_name_length <= 1024:
                name_bytes = rec0[full_name_offset : full_name_offset + full_name_length]
                if all(32 <= b < 127 for b in name_bytes[:8]) or encoding == 65001:
                    candidate = _decode_mobi_string(name_bytes.split(b"\x00")[0], encoding).strip()
                    if candidate and candidate.isprintable():
                        out["full_name"] = candidate
        if not (exth_flags & 0x40):
            return out
        exth_offset = 16 + header_len
        if exth_offset + 12 > len(rec0) or rec0[exth_offset : exth_offset + 4] != b"EXTH":
            return out
        exth_len = int.from_bytes(rec0[exth_offset + 4 : exth_offset + 8], "big")
        count = int.from_bytes(rec0[exth_offset + 8 : exth_offset + 12], "big")
        if count > 1000 or exth_len < 12:
            return out
        pos = exth_offset + 12
        end = min(len(rec0), exth_offset + exth_len)
        authors: list[str] = []
        subjects: list[str] = []
        for _ in range(count):
            if pos + 8 > end:
                break
            rec_type = int.from_bytes(rec0[pos : pos + 4], "big")
            rec_len = int.from_bytes(rec0[pos + 4 : pos + 8], "big")
            if rec_len < 8 or pos + rec_len > end:
                break
            payload = rec0[pos + 8 : pos + rec_len]
            pos += rec_len
            if rec_type == 100:
                val = _decode_mobi_string(payload, encoding).strip()
                if val:
                    authors.append(val)
            elif rec_type in (503, 524):
                val = _decode_mobi_string(payload, encoding).strip()
                if rec_type == 503 and val:
                    out["title"] = val
                elif rec_type == 524 and val:
                    out["language"] = val
            elif rec_type == 101:
                out["publisher"] = _decode_mobi_string(payload, encoding).strip()
            elif rec_type == 103:
                out["description"] = html_to_text(_decode_mobi_string(payload, encoding).strip())
            elif rec_type == 105:
                val = _decode_mobi_string(payload, encoding).strip()
                if val:
                    subjects.extend([s.strip() for s in re.split(r"[;；,，]", val) if s.strip()])
            elif rec_type == 106:
                out["date"] = _decode_mobi_string(payload, encoding).strip()
        if authors:
            out["authors"] = authors
        if subjects:
            out["subjects"] = subjects
        out["encoding"] = encoding
    except Exception:
        return out
    return out


def extract_mobi(path: Path, status_keywords: dict | None, known_terms: set[str] | None) -> BookMeta:
    meta = BookMeta()
    fname = parse_filename(path, status_keywords, known_terms)
    meta.title = fname["title"]
    meta.author = fname["author"]
    meta.tags = list(fname["tags"])
    info: dict = {}
    try:
        size = path.stat().st_size
        with open(path, "rb") as f:
            data = f.read(min(size, 64 * 1024 * 1024))
        info = parse_mobi_exth(data)
    except OSError:
        info = {}
    if info.get("title"):
        meta.title = info["title"]
    elif info.get("full_name"):
        meta.title = info["full_name"]
    if info.get("authors"):
        meta.author = "、".join(_dedupe_list(info["authors"]))
    if info.get("description"):
        meta.intro = clean_intro(info["description"])
    subjects = info.get("subjects", [])
    meta.tags = _dedupe_list(meta.tags + subjects)
    meta.metadata = {
        "filename_tags": fname["tags"],
        "filename_status": fname["status"],
        "status_hints": subjects,
        "subjects": subjects,
        "publisher": info.get("publisher", ""),
        "language": info.get("language", ""),
        "date": info.get("date", ""),
        "has_text": False,
        "word_count_source": "unknown",
    }
    return meta


def extract_pdf(path: Path, status_keywords: dict | None, known_terms: set[str] | None) -> BookMeta:
    meta = BookMeta()
    fname = parse_filename(path, status_keywords, known_terms)
    meta.title = fname["title"]
    meta.author = fname["author"]
    meta.tags = list(fname["tags"])
    try:
        with open(path, "rb") as f:
            head = f.read(512 * 1024)
        title_pdf = _pdf_info_value(head, "Title")
        author_pdf = _pdf_info_value(head, "Author")
        subject_pdf = _pdf_info_value(head, "Subject")
        if title_pdf:
            meta.title = title_pdf
        if author_pdf:
            meta.author = author_pdf
        if subject_pdf:
            meta.tags = _dedupe_list(meta.tags + [subject_pdf])
    except OSError:
        subject_pdf = ""
    meta.metadata = {
        "filename_tags": fname["tags"],
        "filename_status": fname["status"],
        "status_hints": [],
        "subjects": [subject_pdf] if subject_pdf else [],
        "has_text": False,
        "word_count_source": "unknown",
    }
    return meta


def _pdf_info_value(data: bytes, key: str) -> str:
    pattern = re.compile(rb"/" + key.encode("ascii") + rb"\s*\(([^)]{1,500})\)")
    m = pattern.search(data)
    if not m:
        return ""
    raw = m.group(1)
    raw = raw.replace(rb"\(", b"(").replace(rb"\)", b")").replace(rb"\\", b"\\")
    if raw.startswith(b"\xfe\xff"):
        try:
            return raw.decode("utf-16-be", errors="replace").strip()
        except Exception:
            return ""
    try:
        return raw.decode("utf-8").strip()
    except UnicodeDecodeError:
        return raw.decode("latin-1", errors="replace").strip()


def extract_metadata(
    path: Path,
    fmt: str,
    status_keywords: dict | None = None,
    known_terms: set[str] | None = None,
    *,
    raw_data: bytes | None = None,
    text: str | None = None,
) -> BookMeta:
    fmt = fmt.lower()
    status_keywords = status_keywords or DEFAULT_STATUS_KEYWORDS
    if fmt == "epub":
        meta = extract_epub(path)
        fname = parse_filename(path, status_keywords, known_terms)
        meta.metadata.setdefault("filename_tags", fname["tags"])
        meta.metadata.setdefault("filename_status", fname["status"])
        if not meta.title:
            meta.title = fname["title"]
        if not meta.author:
            meta.author = fname["author"]
        if not meta.tags:
            meta.tags = list(fname["tags"])
        else:
            meta.tags = _dedupe_list(meta.tags + fname["tags"])
    elif fmt == "txt":
        meta = extract_txt(path, status_keywords, known_terms, data=raw_data, text=text)
    elif fmt in ("cbz", "comic"):
        meta = extract_comic(path, status_keywords, known_terms)
    elif fmt == "docx":
        meta = extract_docx(path, status_keywords, known_terms)
    elif fmt == "fb2":
        meta = extract_fb2(path, status_keywords, known_terms)
    elif fmt in ("mobi", "azw3", "azw"):
        meta = extract_mobi(path, status_keywords, known_terms)
    elif fmt == "pdf":
        meta = extract_pdf(path, status_keywords, known_terms)
    else:
        raise ValueError(f"unsupported format: {fmt}")

    # Common fallbacks: sidecar cover / intro.
    if meta.cover is None or meta.cover_ext is None:
        sidecar = find_sidecar_cover(path)
        if sidecar[0] is not None:
            meta.cover, meta.cover_ext = sidecar
    if not meta.intro:
        meta.intro = find_sidecar_intro(path)
    if not meta.title:
        meta.title = path.stem or "未命名"
    meta.title = meta.title.strip() or path.stem or "未命名"
    meta.author = (meta.author or "").strip()
    meta.tags = _dedupe_list(meta.tags)

    # Status: metadata hints are more authoritative than filename.
    hints = list(meta.metadata.get("status_hints") or [])
    if meta.metadata.get("filename_status") and meta.metadata["filename_status"] != "unknown":
        hints.append(meta.metadata["filename_status"])
    if meta.metadata.get("filename_tags"):
        hints.extend(meta.metadata["filename_tags"])
    hints.append(path.stem)
    meta.status = detect_status(hints, status_keywords)
    meta.metadata.setdefault("filename_tags", [])
    meta.metadata.setdefault("filename_status", "unknown")
    meta.metadata.setdefault("subjects", [])
    meta.metadata.setdefault("status_hints", [])
    return meta
