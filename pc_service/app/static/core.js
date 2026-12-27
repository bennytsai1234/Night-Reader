/* 夜读 PC 本地书库 - core helpers, state, library view */
"use strict";

const STATUS_LABELS = { unknown: "状态未知", serializing: "连载中", completed: "已完结" };
const DUP_REASON_LABELS = {
  sha256: "文件完全相同",
  text_fingerprint: "规范化文本相同",
  title_author: "书名与作者相同",
  title_author_missing: "书名相同（作者缺失）",
};
const SKIP_REASON_LABELS = {
  password_protected: "密码保护，已跳过",
  nested_too_deep: "嵌套压缩包超过深度上限",
  limit_exceeded: "超过解压大小/数量限制",
  extract_tool_missing: "缺少解压工具（RAR 需要 UnRAR/7-Zip/bsdtar）",
  extract_failed: "解压失败",
  unsupported_archive: "不支持的压缩格式",
  extracted_file_missing: "解压文件缺失",
};
const FORMAT_LABELS = {
  epub: "EPUB", txt: "TXT", cbz: "CBZ", mobi: "MOBI", azw3: "AZW3",
  azw: "AZW", docx: "DOCX", fb2: "FB2", pdf: "PDF",
};

const state = {
  view: "library",
  taxonomy: null,
  stats: null,
  folders: [],
  books: [],
  total: 0,
  page: 1,
  page_size: 24,
  grid: true,
  sort: "updated_at",
  filters: { q: "", category: "", status: "", format: "", duplicate: "", tag: "" },
  scans: [],
  currentScan: null,
  pollTimer: null,
  dedupePollTimer: null,
  duplicates: [],
  aiSettings: null,
  scanStarting: false,
};

const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => Array.from(root.querySelectorAll(sel));

function esc(value) {
  return String(value ?? "").replace(/[&<>"']/g, (c) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  }[c]));
}

function fmtWords(n) {
  const count = Number(n) || 0;
  if (count <= 0) return "字数未知";
  if (count >= 10000) return `${(count / 10000).toFixed(count >= 100000 ? 0 : 1)} 万字`;
  return `${count} 字`;
}
function fmtSize(bytes) {
  let n = Number(bytes) || 0;
  if (n < 1024) return `${n} B`;
  const units = ["KB", "MB", "GB"];
  let idx = -1;
  do { n /= 1024; idx += 1; } while (n >= 1024 && idx < units.length - 1);
  return `${n.toFixed(n >= 100 ? 0 : 1)} ${units[idx]}`;
}
function fmtDate(value) {
  if (!value) return "—";
  const d = new Date(value);
  if (Number.isNaN(d.getTime())) return String(value);
  const pad = (x) => String(x).padStart(2, "0");
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}
function statusLabel(status) { return STATUS_LABELS[status] || status || "状态未知"; }
function formatLabel(fmt) { return FORMAT_LABELS[String(fmt || "").toLowerCase()] || String(fmt || "").toUpperCase(); }
function uploadBadge(book) {
  if (book.upload_ready) return "";
  if (book.upload_state === "convertible") return '<span class="badge needs-conv">可转 EPUB</span>';
  if (book.upload_state === "conversion_failed") return '<span class="badge failed">转换失败</span>';
  return '<span class="badge needs-conv">需转换/不可上传</span>';
}

function toast(message, kind = "") {
  const root = $("#toast-root");
  const node = document.createElement("div");
  node.className = `toast ${kind}`.trim();
  node.textContent = message;
  root.appendChild(node);
  setTimeout(() => node.remove(), 3600);
}

async function api(path, options = {}) {
  const opts = { headers: {}, ...options };
  if (opts.body !== undefined && typeof opts.body !== "string") {
    opts.headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(opts.body);
  }
  let resp;
  try {
    resp = await fetch(path, opts);
  } catch (err) {
    return { ok: false, status: 0, data: null, error: "无法连接本地服务：" + err.message };
  }
  let data = null;
  const ct = resp.headers.get("content-type") || "";
  if (ct.includes("application/json")) {
    try { data = await resp.json(); } catch (_) { data = null; }
  } else {
    try { data = await resp.text(); } catch (_) { data = null; }
  }
  if (!resp.ok) {
    const msg = (data && (data.message || data.error)) || `请求失败 (${resp.status})`;
    return { ok: false, status: resp.status, data, error: msg };
  }
  return { ok: true, status: resp.status, data, error: null };
}

function debounce(fn, ms = 260) {
  let timer = null;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), ms);
  };
}

/* ---------- Navigation ---------- */
function switchView(view) {
  state.view = view;
  $$(".nav-btn").forEach((btn) => btn.classList.toggle("active", btn.dataset.view === view));
  $$(".view").forEach((sec) => sec.classList.toggle("active", sec.id === `view-${view}`));
  if (view === "library") { loadBooks(); }
  if (view === "duplicates") { loadDuplicates(); loadDedupeStatus(); }
  if (view === "scans") { loadScans(); pollScan(); }
  if (view === "folders") loadFolders();
  if (view === "settings") { loadAiSettings(); loadLibraryInfo(); loadNetworkStatus(); }
}

/* ---------- Stats & folders ---------- */
async function loadStats() {
  const res = await api("/api/stats");
  if (!res.ok) return;
  state.stats = res.data;
  renderSidebarStats();
  renderStatsChip();
}
function renderSidebarStats() {
  const s = state.stats;
  if (!s) return;
  $("#sidebar-stats").innerHTML =
    `<div><strong>${s.total_books}</strong> 本书 · <strong>${s.duplicate_groups}</strong> 组重复</div>` +
    `<div>${s.needs_conversion ? `<span style="color:#e2b36b">${s.needs_conversion} 本需转换</span>` : "全部可直接上传或可转换"}</div>`;
  const navEl = $("#nav-dup-count");
  if (navEl) navEl.textContent = s.duplicate_groups ? String(s.duplicate_groups) : "";
}
function renderStatsChip() { /* reserved */ }

/* ---------- Taxonomy & filters ---------- */
async function loadTaxonomy() {
  const res = await api("/api/taxonomy");
  if (!res.ok) { toast("分类体系加载失败：" + res.error, "error"); return; }
  state.taxonomy = res.data;
  renderCategoryTree();
  renderTagFilter();
  renderFilterFormats();
}
function renderFilterFormats() {
  const sel = $("#filter-format");
  if (!sel) return;
  const best = state.stats && state.stats.by_format ? Object.keys(state.stats.by_format) : Object.keys(FORMAT_LABELS);
  const current = state.filters.format;
  const all = Array.from(new Set([...Object.keys(FORMAT_LABELS), ...best])).sort();
  sel.innerHTML = `<option value="">全部格式</option>` + all.map((f) => `<option value="${esc(f)}" ${current === f ? "selected" : ""}>${esc(formatLabel(f))}</option>`).join("");
}
function renderCategoryTree() {
  const tree = $("#category-tree");
  if (!tree || !state.taxonomy) return;
  const cats = state.taxonomy.categories || [];
  const renderNodes = (nodes, level = 0) => nodes.map((node) => {
    const path = node._path || node.name;
    const kids = node.children || [];
    const expanded = state.expandedCategories && state.expandedCategories.has(path);
    return `<div class="cat-node">
      <div class="cat-row ${state.filters.category === path ? "active" : ""}">
        <button class="cat-toggle ${kids.length ? "" : "empty"}" data-cat-toggle="${esc(path)}">${expanded ? "▾" : "▸"}</button>
        <button class="cat-label" data-cat-select="${esc(path)}" title="${esc(path)}">${esc(node.name)}</button>
      </div>
      ${kids.length ? `<div class="cat-children ${expanded ? "" : "collapsed"}">${renderNodes(kids, level + 1)}</div>` : ""}
    </div>`;
  }).join("");

  // Build path metadata from flat paths, attach _path for category tree nodes.
  const pathByName = new Map();
  (state.taxonomy.paths || []).forEach((p) => {
    const key = p.parent ? `${p.parent}/${p.name}` : p.name;
    pathByName.set(key, p.path);
  });
  const attach = (nodes, parentPath = "") => nodes.forEach((n) => {
    const key = parentPath ? `${parentPath}/${n.name}` : n.name;
    n._path = pathByName.get(key) || key;
    if (n.children) attach(n.children, n._path);
  });
  attach(cats);
  state.expandedCategories = state.expandedCategories || new Set();
  tree.innerHTML =
    `<div class="cat-node cat-all"><div class="cat-row ${!state.filters.category ? "active" : ""}">
      <button class="cat-toggle empty"></button>
      <button class="cat-label" data-cat-select="">全部书籍</button>
    </div></div>` +
    `<div class="cat-node"><div class="cat-row ${state.filters.category === "未分类" ? "active" : ""}">
      <button class="cat-toggle empty"></button>
      <button class="cat-label" data-cat-select="未分类">未分类</button>
    </div></div>` +
    renderNodes(cats);
}
function renderTagFilter() {
  const box = $("#tag-filter");
  if (!box || !state.taxonomy) return;
  const tags = (state.taxonomy.tags || []).slice(0, 60);
  box.innerHTML = tags.map((tag) => `<button class="tag-chip ${state.filters.tag === tag ? "active" : ""}" data-tag="${esc(tag)}">${esc(tag)}</button>`).join("");
}

/* ---------- Books list ---------- */
function bookQueryParams() {
  const params = new URLSearchParams();
  const f = state.filters;
  if (f.q) params.set("q", f.q);
  if (f.category) params.set("category", f.category);
  if (f.status) params.set("status", f.status);
  if (f.format) params.set("format", f.format);
  if (f.duplicate) params.set("duplicate", f.duplicate);
  if (f.tag) params.set("tag", f.tag);
  params.set("page", state.page);
  params.set("page_size", state.page_size);
  params.set("sort", state.sort);
  return params;
}
async function loadBooks() {
  const container = $("#book-container");
  if (container) container.innerHTML = `<div class="loading">正在读取书库…</div>`;
  const res = await api(`/api/books?${bookQueryParams().toString()}`);
  if (!res.ok) {
    state.books = []; state.total = 0;
    if (container) container.innerHTML = `<div class="empty-state"><h3>读取失败</h3><p>${esc(res.error)}</p></div>`;
    return;
  }
  state.books = res.data.items || [];
  state.total = res.data.total || 0;
  renderBooks();
  renderPagination();
  renderActiveChips();
}
function renderBooks() {
  const container = $("#book-container");
  if (!container) return;
  $("#results-count").textContent = state.total ? `共 ${state.total} 本` : "";
  const books = state.books;
  if (!books.length) {
    const hasFolders = state.folders.length > 0;
    container.className = state.grid ? "book-grid" : "book-list";
    container.innerHTML = `<div class="empty-state">
      <h3>${hasFolders ? "没有符合条件的书" : "书库还是空的"}</h3>
      <p>${hasFolders ? "调整搜索词或左侧筛选条件试试。" : "先在「文件夹」页面添加本地书籍文件夹，再点右上角「扫描书库」。"}</p>
      ${hasFolders ? '<button class="btn small" onclick="clearFilters()">清除筛选</button>' : '<button class="btn small primary" onclick="switchView(\'folders\')">去添加文件夹</button>'}
    </div>`;
    return;
  }
  container.className = state.grid ? "book-grid" : "book-list";
  container.innerHTML = state.grid ? books.map(renderBookCard).join("") : books.map(renderBookRow).join("");
  $$("[data-book-open]", container).forEach((node) => node.addEventListener("click", (ev) => {
    const btn = ev.target.closest("[data-send-book]");
    if (btn) { ev.stopPropagation(); openSendModal(Number(btn.dataset.sendBook)); return; }
    openBookDetail(Number(node.dataset.bookOpen));
  }));
}
function renderCover(book, cls = "cover-wrap") {
  if (book.cover_url) {
    return `<div class="${cls}"><img src="${esc(book.cover_url)}" alt="${esc(book.title)} 封面" loading="lazy" onerror="this.style.display='none';this.nextElementSibling && (this.nextElementSibling.style.display='grid')"><div class="cover-fallback" style="display:none">${esc(book.title.slice(0, 12))}</div></div>`;
  }
  return `<div class="${cls}"><div class="cover-fallback">${esc(book.title.slice(0, 12))}</div></div>`;
}
function renderBookCard(book) {
  const badges = [
    `<span class="badge format">${esc(formatLabel(book.format))}</span>`,
    book.dup_group && book.is_primary ? '<span class="badge primary">保留版本</span>' : "",
    book.dup_group && !book.is_primary ? '<span class="badge dupe">重复</span>' : "",
    uploadBadge(book),
  ].join("");
  return `<article class="book-card" data-book-open="${book.id}">
    <div style="position:relative">
      ${renderCover(book)}
      <div class="cover-badges">${badges}</div>
      <button class="cover-action" data-send-book="${book.id}" title="发送到手机">发送到手机</button>
    </div>
    <div class="book-info">
      <div class="book-title" title="${esc(book.title)}">${esc(book.title)}</div>
      <div class="book-author">${esc(book.author || "作者未知")}</div>
      <div class="book-meta-row"><span class="book-category" title="${esc(book.category)}">${esc(book.category || "未分类")}</span></div>
      <div class="book-foot">
        <span>${esc(fmtWords(book.word_count))}</span>
        <span class="status-pill ${esc(book.status)}">${esc(statusLabel(book.status))}</span>
      </div>
    </div>
  </article>`;
}
function renderBookRow(book) {
  const cover = book.cover_url
    ? `<img class="mini-cover" src="${esc(book.cover_url)}" alt="" loading="lazy" onerror="this.outerHTML='<div class=&quot;mini-fallback&quot;>${esc(book.title.slice(0, 1))}</div>'">`
    : `<div class="mini-fallback">${esc(book.title.slice(0, 1))}</div>`;
  return `<div class="book-row" data-book-open="${book.id}">
    ${cover}
    <div style="min-width:0"><div class="row-title">${esc(book.title)}</div><div class="row-sub">${esc(book.author || "作者未知")} · ${esc(fmtWords(book.word_count))}</div></div>
    <div class="row-cell row-hide-mobile">${esc(book.category || "未分类")}</div>
    <div class="row-cell row-hide-mobile">${esc(formatLabel(book.format))}</div>
    <div class="row-cell row-hide-mobile"><span class="status-pill ${esc(book.status)}">${esc(statusLabel(book.status))}</span>${book.dup_group ? ` <span class="badge ${book.is_primary ? "primary" : "dupe"}">${book.is_primary ? "保留" : "重复"}</span>` : ""}</div>
    <div class="row-cell"><button class="btn small" data-send-book="${book.id}">发送</button></div>
  </div>`;
}
function renderActiveChips() {
  const box = $("#active-filter-chips");
  if (!box) return;
  const f = state.filters;
  const chips = [];
  const add = (key, label) => chips.push(`<span class="chip">${esc(label)}<button data-chip-clear="${key}">×</button></span>`);
  if (f.q) add("q", `搜索：${f.q}`);
  if (f.category) add("category", `分类：${f.category}`);
  if (f.status) add("status", `状态：${statusLabel(f.status)}`);
  if (f.format) add("format", `格式：${formatLabel(f.format)}`);
  if (f.duplicate) add("duplicate", f.duplicate === "only" ? "仅重复组" : f.duplicate === "unique" ? "仅非重复" : "重复副本");
  if (f.tag) add("tag", `标签：${f.tag}`);
  box.innerHTML = chips.join("");
  $$("[data-chip-clear]", box).forEach((btn) => btn.addEventListener("click", () => {
    const key = btn.dataset.chipClear;
    state.filters[key] = "";
    if (key === "q") $("#search-input").value = "";
    syncFilterControls();
    state.page = 1;
    loadBooks();
  }));
}
function syncFilterControls() {
  const f = state.filters;
  const st = $("#filter-status"); if (st) st.value = f.status;
  const fm = $("#filter-format"); if (fm) fm.value = f.format;
  const dp = $("#filter-duplicate"); if (dp) dp.value = f.duplicate;
  renderCategoryTree();
  renderTagFilter();
}
function renderPagination() {
  const box = $("#pagination");
  if (!box) return;
  const pages = Math.max(1, Math.ceil(state.total / state.page_size));
  if (pages <= 1) { box.innerHTML = ""; return; }
  box.innerHTML = `
    <button class="btn small" ${state.page <= 1 ? "disabled" : ""} data-page="${state.page - 1}">上一页</button>
    <span class="muted">第 ${state.page} / ${pages} 页</span>
    <button class="btn small" ${state.page >= pages ? "disabled" : ""} data-page="${state.page + 1}">下一页</button>`;
  $$("[data-page]", box).forEach((b) => b.addEventListener("click", () => {
    state.page = Number(b.dataset.page);
    loadBooks();
    window.scrollTo({ top: 0, behavior: "smooth" });
  }));
}
function clearFilters() {
  state.filters = { q: "", category: "", status: "", format: "", duplicate: "", tag: "" };
  state.page = 1;
  const input = $("#search-input"); if (input) input.value = "";
  syncFilterControls();
  loadBooks();
}
