from __future__ import annotations

import json
import unicodedata
from dataclasses import dataclass, field
from pathlib import Path

from .metadata import detect_status

UNCLASSIFIED = "未分类"
VALID_STATUSES = ("unknown", "serializing", "completed")


@dataclass
class CategoryNode:
    id: str
    name: str
    path: str
    level: int
    children: list["CategoryNode"] = field(default_factory=list)
    parent: str | None = None


@dataclass
class Classification:
    category: str
    category_source: str
    tags: list[str]


class Taxonomy:
    def __init__(self, data: dict):
        self.data = data
        self.version = data.get("version", 1)
        self.categories = data.get("categories", [])
        self.tags: list[str] = list(data.get("tags", []))
        self.tag_set = {t.casefold() for t in self.tags}
        self.rules: list[dict] = list(data.get("rules", []))
        self.status_keywords: dict = data.get("status_keywords", {})
        self.roots: list[CategoryNode] = []
        self.nodes: list[CategoryNode] = []
        self.path_to_node: dict[str, CategoryNode] = {}
        self.name_to_paths: dict[str, list[str]] = {}
        self._build_tree(self.categories, None, 0)
        self.valid_paths: set[str] = set(self.path_to_node.keys())
        self.known_terms: set[str] = set(self.tags) | set(self.name_to_paths.keys())
        for group in self.status_keywords.values():
            self.known_terms.update(group)

    def _build_tree(self, entries: list[dict], parent_path: str | None, level: int) -> list[CategoryNode]:
        nodes: list[CategoryNode] = []
        for entry in entries:
            name = str(entry.get("name", "")).strip()
            if not name:
                continue
            path = f"{parent_path}/{name}" if parent_path else name
            node = CategoryNode(
                id=str(entry.get("id", path)),
                name=name,
                path=path,
                level=level + 1,
                parent=parent_path,
            )
            node.children = self._build_tree(entry.get("children", []) or [], path, level + 1)
            self.nodes.append(node)
            self.path_to_node[path] = node
            self.name_to_paths.setdefault(name, []).append(path)
            nodes.append(node)
        return nodes

    @classmethod
    def load(cls, path: Path | str) -> "Taxonomy":
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        return cls(data)

    def flat_paths(self) -> list[dict]:
        return [
            {
                "path": node.path,
                "name": node.name,
                "id": node.id,
                "level": node.level,
                "parent": node.parent,
            }
            for node in self.nodes
        ]

    def api_payload(self) -> dict:
        payload = dict(self.data)
        payload["paths"] = self.flat_paths()
        payload["statuses"] = list(VALID_STATUSES)
        payload["unclassified"] = UNCLASSIFIED
        return payload

    def resolve_category(self, value: str | None) -> str | None:
        if not value:
            return None
        raw = unicodedata.normalize("NFKC", str(value)).strip().strip("/")
        if raw == UNCLASSIFIED:
            return UNCLASSIFIED
        if raw in self.valid_paths:
            return raw
        normalized = raw.replace("＞", "/").replace(">", "/").replace("／", "/")
        normalized = "/".join(part.strip() for part in normalized.split("/") if part.strip())
        if normalized in self.valid_paths:
            return normalized
        name_matches = self.name_to_paths.get(normalized)
        if name_matches:
            return name_matches[0]
        # Also accept a unique leaf/name case-insensitively.
        folded = normalized.casefold()
        for name, paths in self.name_to_paths.items():
            if name.casefold() == folded:
                return paths[0]
        return None

    def is_valid_manual_category(self, value: str) -> bool:
        return value == UNCLASSIFIED or value in self.valid_paths

    def _norm(self, value: str) -> str:
        return unicodedata.normalize("NFKC", value or "").casefold()

    def classify(
        self,
        title: str,
        author: str = "",
        intro: str = "",
        subjects: list[str] | None = None,
        filename_tags: list[str] | None = None,
        path_hints: list[str] | None = None,
    ) -> Classification:
        subjects = subjects or []
        filename_tags = filename_tags or []
        path_hints = path_hints or []
        title_norm = self._norm(title)
        intro_norm = self._norm(intro)
        subject_norms = [self._norm(s) for s in subjects if s]
        fname_norms = [self._norm(s) for s in filename_tags if s]
        hint_norms = [self._norm(s) for s in path_hints if s]
        if hint_norms:
            fname_norms = fname_norms + hint_norms
        scores: dict[str, int] = {}
        order: dict[str, int] = {}
        matched_rules: list[tuple[dict, int]] = []
        for idx, rule in enumerate(self.rules):
            path = rule.get("category", "")
            if path not in self.valid_paths:
                continue
            score = 0
            for kw in rule.get("keywords", []):
                k = self._norm(kw)
                if not k:
                    continue
                if k in title_norm:
                    score += 6
                if any(k in s for s in subject_norms):
                    score += 5
                if any(k in s for s in fname_norms):
                    score += 5
                if k in intro_norm:
                    score += 1
            if score > 0:
                scores[path] = scores.get(path, 0) + score
                order.setdefault(path, idx)
                matched_rules.append((rule, score))
        # Direct category names are also signals (especially OPF subjects).
        for node in self.nodes:
            name = self._norm(node.name)
            if len(name) < 2:
                continue
            score = 0
            if name in title_norm:
                score += 5
            if any(name in s for s in subject_norms):
                score += 8
            if any(name in s for s in fname_norms):
                score += 5
            if name in intro_norm:
                score += 1
            if score > 0:
                scores[node.path] = scores.get(node.path, 0) + score
                order.setdefault(node.path, len(self.rules) + node.level * 1000 + len(self.nodes))
        # Exact subject/path matches are strong.
        for raw_subject in subjects:
            resolved = self.resolve_category(raw_subject)
            if resolved and resolved != UNCLASSIFIED:
                scores[resolved] = scores.get(resolved, 0) + 12
                order.setdefault(resolved, len(self.rules) + 5000)

        if scores:
            def rank(path: str):
                node = self.path_to_node.get(path)
                depth = node.level if node else 0
                return (scores[path], depth, -order.get(path, 999999))

            category = max(scores.keys(), key=rank)
            source = "rules"
        else:
            category = UNCLASSIFIED
            source = "default"

        tags: list[str] = []
        seen: set[str] = set()

        def add_tag(tag: str, canonical: str | None = None) -> None:
            if not tag:
                return
            cleaned = str(tag).strip()
            if not cleaned or len(cleaned) > 24:
                return
            key = cleaned.casefold()
            if key in seen:
                return
            seen.add(key)
            tags.append(canonical or cleaned)

        for item in filename_tags:
            add_tag(item)
        for item in subjects:
            add_tag(item)
        for rule, _score in matched_rules:
            for tag in rule.get("tags", []):
                add_tag(tag)
        # Known taxonomy tags appearing in title or metadata text.
        haystacks = [title_norm] + subject_norms + fname_norms
        for tag in self.tags:
            k = self._norm(tag)
            if len(k) < 2:
                continue
            if any(k in hay for hay in haystacks):
                add_tag(tag)
        return Classification(category=category, category_source=source, tags=tags[:24])

    def detect_book_status(self, hints: list[str]) -> str:
        return detect_status(hints, self.status_keywords)

    def fallback_category(self) -> str:
        """Last-resort valid category so every book has a classification."""
        if "其他" in self.valid_paths:
            return "其他"
        for node in self.nodes:
            if node.path.startswith("其他/") and not node.children:
                return node.path
        leaves = [node.path for node in self.nodes if not node.children]
        return leaves[0] if leaves else (self.valid_paths[0] if self.valid_paths else UNCLASSIFIED)

    def validate(self) -> list[str]:
        problems: list[str] = []
        seen_ids: set[str] = set()
        for node in self.nodes:
            if not node.id:
                problems.append(f"category without id: {node.path}")
            elif node.id in seen_ids:
                problems.append(f"duplicate category id: {node.id}")
            seen_ids.add(node.id)
        seen_rule_ids: set[str] = set()
        for rule in self.rules:
            rule_id = rule.get("id")
            if rule_id in seen_rule_ids:
                problems.append(f"duplicate rule id: {rule_id}")
            seen_rule_ids.add(rule_id)
            if rule.get("category") not in self.valid_paths:
                problems.append(f"rule {rule_id} unknown category {rule.get('category')}")
        if not self.categories:
            problems.append("no categories")
        return problems
