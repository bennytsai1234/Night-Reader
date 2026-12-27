/* 夜读 PC 本地书库 - folders, scans, settings */
"use strict";

async function loadFolders() {
  const res = await api("/api/folders");
  if (!res.ok) { toast(res.error, "error"); return; }
  state.folders = res.data.items || [];
  renderFolders();
  renderFolderHint();
}
function renderFolderHint() {
  const el = $("#folder-hint");
  if (!el) return;
  el.innerHTML = state.folders.length
    ? `已添加 ${state.folders.length} 个文件夹，扫描时递归处理所有子目录。`
    : "还没有添加文件夹，添加后点击「扫描书库」即可导入。";
}
function renderFolders() {
  const box = $("#folders-container");
  if (!box) return;
  if (!state.folders.length) {
    box.innerHTML = `<div class="empty-state"><h3>尚未添加文件夹</h3><p>在上方输入本机文件夹路径，例如 D:\\Books。</p></div>`;
    return;
  }
  box.innerHTML = state.folders.map((f) => `
    <div class="card folder-card">
      <div class="folder-icon">📁</div>
      <div class="folder-main">
        <div class="folder-path">${esc(f.path)}</div>
        <div class="small muted">${f.book_count || 0} 本书 · ${f.last_scanned_at ? "上次扫描 " + esc(fmtDate(f.last_scanned_at)) : "尚未扫描"}</div>
      </div>
      <div class="folder-actions">
        <button class="btn small" data-scan-folder="${f.id}">扫描此文件夹</button>
        <button class="btn small ghost" data-remove-folder="${f.id}">移除</button>
      </div>
    </div>`).join("");
  $$("[data-scan-folder]", box).forEach((btn) => btn.addEventListener("click", () => startScan([Number(btn.dataset.scanFolder)])));
  $$("[data-remove-folder]", box).forEach((btn) => btn.addEventListener("click", async () => {
    if (!confirm("仅从书库服务移除这个文件夹，不会删除磁盘上的任何文件。确定继续？")) return;
    const res = await api(`/api/folders/${btn.dataset.removeFolder}`, { method: "DELETE" });
    if (!res.ok) { toast(res.error, "error"); return; }
    toast("已移除文件夹", "success");
    await loadFolders();
  }));
}

async function addFolder() {
  const input = $("#folder-path-input");
  const path = input.value.trim();
  if (!path) { toast("请填写文件夹路径", "error"); return; }
  const res = await api("/api/folders", { method: "POST", body: { path } });
  if (!res.ok) { toast(res.error, "error"); return; }
  input.value = "";
  toast("已添加文件夹，可以开始扫描", "success");
  await loadFolders();
}

/* ---------- Scans ---------- */
async function loadScans() {
  const box = $("#scans-container");
  if (!box) return;
  box.innerHTML = `<div class="loading">正在读取扫描记录…</div>`;
  const res = await api("/api/scans?limit=30");
  if (!res.ok) { box.innerHTML = `<div class="empty-state"><h3>读取失败</h3><p>${esc(res.error)}</p></div>`; return; }
  state.scans = res.data.items || [];
  renderScans();
}
function scanReportHtml(report, status, error) {
  if (error) return `<div class="warning-text">扫描失败：${esc(error)}</div>`;
  if (!report) return `<div class="muted">暂无报告</div>`;
  const stats = [
    ["扫描候选文件", report.files_scanned],
    ["新增书籍", report.books_added],
    ["更新书籍", report.books_updated],
    ["未变化", report.books_unchanged],
    ["来自压缩包", report.books_from_archives],
    ["压缩包已解压", (report.archives || []).filter((a) => a.status === "extracted").length],
    ["重复组", report.duplicate_groups],
    ["重复涉及书籍", report.duplicate_books],
    ["删除源文件", report.deleted_files != null ? report.deleted_files + " 个" : "0 个"],
    ["释放空间", report.deleted_bytes != null ? fmtStorageBytes(report.deleted_bytes) : "—"],
    ["新增封面", report.covers_generated != null ? report.covers_generated : 0],
    ["补齐分类", report.categories_filled != null ? report.categories_filled : 0],
    ["耗时", report.duration_seconds != null ? Number(report.duration_seconds).toFixed(2) + " 秒" : "—"],
  ];
  const skipped = report.skipped || [];
  const errors = report.errors || [];
  const warnings = report.warnings || [];
  const archives = report.archives || [];
  return `
    <div class="report-stats">${stats.map(([k, v]) => `<div class="report-stat"><span>${esc(k)}</span><strong>${esc(v == null ? "—" : v)}</strong></div>`).join("")}</div>
    ${skipped.length ? `<div class="report-section"><h4>跳过 / 未导入（${skipped.length}）</h4><ul class="report-list">${skipped.map((s) => `<li><span class="skip-reason">${esc(SKIP_REASON_LABELS[s.reason] || s.reason)}</span><code>${esc(s.path || "")}${s.member ? " !/" + esc(s.member) : ""}</code>${s.message ? ` <span class="muted">${esc(s.message)}</span>` : ""}</li>`).join("")}</ul></div>` : ""}
    ${errors.length ? `<div class="report-section"><h4>错误（${errors.length}）</h4><ul class="report-list">${errors.map((s) => `<li><span class="skip-reason error">错误</span><code>${esc(s.path || "")}</code> <span class="muted">${esc(s.error || "")}</span></li>`).join("")}</ul></div>` : ""}
    ${warnings.length ? `<div class="report-section"><h4>提示（${warnings.length}）</h4><ul class="report-list">${warnings.map((s) => `<li><span class="skip-reason">${esc(s.reason || "提示")}</span><code>${esc(s.path || "")}</code> <span class="muted">${esc(s.message || "")}</span></li>`).join("")}</ul></div>` : ""}
    ${archives.length ? `<div class="report-section"><h4>压缩包处理（${archives.length}）</h4><ul class="report-list">${archives.map((a) => `<li><span class="skip-reason ${a.status === "extracted" ? "ok" : ""}">${esc(a.status === "extracted" ? "已解压" : a.reason || a.status)}</span><code>${esc(a.path || "")}${a.member ? " !/" + esc(a.member) : ""}</code> <span class="muted">${a.files != null ? a.files + " 个文件" : ""} ${a.message ? esc(a.message) : ""}</span></li>`).join("")}</ul></div>` : ""}
  `;
}
function renderScans() {
  const box = $("#scans-container");
  if (!box) return;
  if (!state.scans.length) {
    box.innerHTML = `<div class="empty-state"><h3>还没有扫描记录</h3><p>添加文件夹后点击「扫描书库」。</p></div>`;
    return;
  }
  box.innerHTML = state.scans.map((s, idx) => `
    <details class="card scan-card" ${idx === 0 ? "open" : ""}>
      <summary>
        <div>
          <strong>#${s.scan_id}</strong>
          <span class="scan-status ${esc(s.status)}">${esc({ running: "进行中", completed: "已完成", failed: "失败", interrupted: "已中断" }[s.status] || s.status)}</span>
          <span class="small muted">${esc(fmtDate(s.started_at))} 开始${s.finished_at ? " · " + esc(fmtDate(s.finished_at)) + " 结束" : ""}</span>
        </div>
        <span class="small muted">${s.report && s.report.files_scanned != null ? esc(s.report.files_scanned) + " 个候选文件" : ""}</span>
      </summary>
      <div class="scan-card-body">${scanReportHtml(s.report, s.status, s.error)}</div>
    </details>`).join("");
}
const SCAN_PHASE_LABELS = {
  preparing: "准备候选文件",
  scanning: "扫描中",
  enriching: "整理封面与分类",
  deduplicating: "去重整理",
  done: "完成",
};
function scanProgressHtml(scan, compact = false) {
  const total = scan.total || scan.progress?.total || 0;
  const processed = scan.processed != null ? scan.processed : (scan.progress?.processed || 0);
  const pct = scan.percent != null ? scan.percent : (total > 0 ? Math.min(100, Math.round((processed / total) * 100)) : 0);
  const current = scan.current || scan.progress?.current || "";
  const phase = SCAN_PHASE_LABELS[scan.phase] || scan.phase || "";
  const parts = [];
  if (total) parts.push(`${processed} / ${total}`);
  if (scan.speed) parts.push(`${Number(scan.speed).toFixed(1)} 文件/秒`);
  if (scan.eta_seconds != null) parts.push(`剩余约 ${Math.max(0, Math.round(scan.eta_seconds))} 秒`);
  if (scan.enrich_total) parts.push(`封面/分类 ${scan.enrich_processed || 0}/${scan.enrich_total}`);
  const detail = parts.join(" · ");
  return `<div class="progress-head"><strong>${esc(phase || "正在扫描…")}</strong><span>${esc(phase)} ${esc(detail)}</span></div><div class="progress-bar"><i style="width:${Math.min(100, Math.max(0, pct))}%"></i></div><div class="small muted ellipsis">${esc(current)}</div>`;
}
function renderCurrentScan(scan) {
  const running = !!(scan && scan.status === "running");
  const currentBox = $("#scan-current");
  if (currentBox) {
    if (!scan || scan.status === "idle") {
      currentBox.innerHTML = "";
    } else if (running) {
      currentBox.innerHTML = `<div class="card live-scan">${scanProgressHtml(scan)}</div>`;
    } else if (scan.status === "completed") {
      currentBox.innerHTML = `<div class="card live-scan"><strong>最近一次扫描已完成</strong><span class="small muted">#${esc(scan.scan_id)}</span>${scanReportHtml(scan.report, scan.status, scan.error)}</div>`;
    } else if (scan.status === "failed") {
      currentBox.innerHTML = `<div class="card live-scan"><strong>扫描失败</strong>${scanReportHtml(null, scan.status, scan.error)}</div>`;
    } else if (scan.status === "interrupted") {
      currentBox.innerHTML = `<div class="card live-scan"><strong>上次扫描已中断</strong><span class="small muted">#${esc(scan.scan_id)}</span>${scanReportHtml(scan.report, scan.status, scan.error)}</div>`;
    }
  }
  const prog = $("#scan-progress");
  if (prog) {
    if (running) {
      prog.classList.remove("hidden");
      prog.innerHTML = scanProgressHtml(scan, true);
    } else {
      prog.classList.add("hidden");
      prog.innerHTML = "";
    }
  }
  const globalProg = $("#global-scan-progress");
  if (globalProg) {
    if (running) {
      globalProg.classList.remove("hidden");
      globalProg.innerHTML = scanProgressHtml(scan, true);
    } else {
      globalProg.classList.add("hidden");
      globalProg.innerHTML = "";
    }
  }
  const btn = $("#btn-scan");
  if (btn) {
    btn.disabled = running;
    btn.textContent = running ? "扫描中…" : "扫描书库";
  }
  const folderBtn = $("#btn-scan-folder-page");
  if (folderBtn) {
    folderBtn.disabled = running;
    folderBtn.textContent = running ? "扫描中…" : "扫描全部文件夹";
  }
  $$("[data-scan-folder]").forEach((b) => { b.disabled = running; });
}
async function startScan(folderIds = null) {
  if (state.currentScan && state.currentScan.status === "running") { toast("已有扫描正在进行", "error"); return; }
  const payload = folderIds ? { folder_ids: folderIds } : {};
  const res = await api("/api/scan", { method: "POST", body: payload });
  if (!res.ok) {
    if (res.status === 409) { toast("已有扫描正在进行", "error"); pollScan(); }
    else toast(res.error, "error");
    return;
  }
  toast("已开始扫描书库", "success");
  state.currentScan = { scan_id: res.data.scan_id, status: "running", phase: "准备中", processed: 0, total: 0, current: "" };
  renderCurrentScan(state.currentScan);
  pollScan();
}
async function pollScan() {
  if (state.pollTimer) { clearTimeout(state.pollTimer); state.pollTimer = null; }
  const res = await api("/api/scans/current");
  if (res.ok) {
    const scan = res.data;
    state.currentScan = scan;
    renderCurrentScan(scan);
    if (scan.status === "running") {
      state.pollTimer = setTimeout(pollScan, 700);
      return;
    }
    if (scan.status === "completed" || scan.status === "failed") {
      await Promise.all([loadStats(), loadBooks(), loadFolders(), loadScans(), loadDuplicates()]);
      toast(scan.status === "completed" ? "扫描完成" : "扫描失败", scan.status === "completed" ? "success" : "error");
    }
  } else {
    state.pollTimer = setTimeout(pollScan, 2000);
  }
}

/* ---------- Settings / AI ---------- */
async function loadAiSettings() {
  const res = await api("/api/settings/ai");
  if (!res.ok) { toast(res.error, "error"); return; }
  const s = res.data;
  state.aiSettings = s;
  const ck = (id, v) => { const el = $(id); if (el) el.checked = !!v; };
  const val = (id, v) => { const el = $(id); if (el) el.value = v || ""; };
  ck("#ai-enabled", s.enabled);
  val("#ai-base-url", s.base_url);
  val("#ai-model", s.model);
  const keyEl = $("#ai-api-key");
  if (keyEl) { keyEl.value = ""; keyEl.placeholder = s.has_api_key ? "已配置密钥，留空保持不变" : "填写 OpenAI 兼容接口的 API Key"; }
  ck("#ai-send-intro", s.send_intro);
  ck("#ai-send-metadata", s.send_metadata);
  const status = $("#ai-config-status");
  if (status) {
    status.textContent = s.configured
      ? "AI 分类已配置。规则分类优先，只有规则无法归类的书才会调用 AI。"
      : "AI 分类未配置完整，不会启用；未启用时完全离线运行。";
  }
}
async function saveAiSettings() {
  const body = {
    enabled: $("#ai-enabled").checked,
    base_url: $("#ai-base-url").value.trim(),
    model: $("#ai-model").value.trim(),
    send_intro: $("#ai-send-intro").checked,
    send_metadata: $("#ai-send-metadata").checked,
  };
  const key = $("#ai-api-key").value.trim();
  if (key) body.api_key = key;
  const btn = $("#btn-save-ai");
  if (btn) { btn.disabled = true; btn.textContent = "保存中…"; }
  const res = await api("/api/settings/ai", { method: "PUT", body });
  if (btn) { btn.disabled = false; btn.textContent = "保存 AI 设置"; }
  if (!res.ok) { toast(res.error, "error"); return; }
  toast("AI 设置已保存", "success");
  await loadAiSettings();
}


function fmtStorageBytes(n) {
  const v = Number(n || 0);
  if (v >= 1024 * 1024 * 1024) return (v / 1024 / 1024 / 1024).toFixed(2) + " GB";
  if (v >= 1024 * 1024) return (v / 1024 / 1024).toFixed(2) + " MB";
  if (v >= 1024) return (v / 1024).toFixed(1) + " KB";
  return v + " B";
}

async function loadLibraryInfo() {
  const box = $("#storage-info");
  if (!box) return;
  const res = await api("/api/library/info");
  if (!res.ok) { box.innerHTML = `<div class="muted small">${esc(res.error)}</div>`; return; }
  const s = res.data;
  const codecs = (s.codecs || []).map((c) => `${esc(c.codec)} ${c.count} 个 / ${esc(fmtStorageBytes(c.raw_bytes))} → ${esc(fmtStorageBytes(c.stored_bytes))}`).join("；");
  box.innerHTML = `
    <div class="storage-path" style="grid-column:1/-1"><strong>容器：</strong>${esc(s.container_path)}（${esc(fmtStorageBytes(s.container_size))}）</div>
    <div class="storage-tile"><span>书籍 / 内容块</span><strong>${esc(s.books)} / ${esc(s.blobs)}</strong></div>
    <div class="storage-tile"><span>原始总大小</span><strong>${esc(fmtStorageBytes(s.raw_bytes))}</strong></div>
    <div class="storage-tile"><span>容器内有效大小</span><strong>${esc(fmtStorageBytes(s.stored_bytes))}</strong></div>
    <div class="storage-tile"><span>压缩节省</span><strong>${esc(s.savings_percent)}%</strong></div>
    <div class="storage-tile"><span>压缩比</span><strong>${esc(s.compression_ratio)}×</strong></div>
    <div class="storage-tile"><span>单文件 / 日志模式</span><strong>${s.single_file ? "是" : "否"} · ${esc(s.journal_mode)}</strong></div>
    <div class="muted small" style="grid-column:1/-1">编码分布：${codecs || "—"}</div>`;
}

async function compactLibrary() {
  const btn = $("#btn-compact");
  if (btn) { btn.disabled = true; btn.textContent = "合并中…"; }
  const res = await api("/api/library/compact", { method: "POST" });
  if (btn) { btn.disabled = false; btn.textContent = "合并压缩（VACUUM）"; }
  if (!res.ok) { toast(res.error, "error"); return; }
  toast(`已合并压缩：节省空间 ${fmtStorageBytes(res.data.saved_bytes || 0)}`, "success");
  await loadLibraryInfo();
  await loadStats();
}

async function snapshotLibrary() {
  const btn = $("#btn-snapshot");
  if (btn) { btn.disabled = true; btn.textContent = "导出中…"; }
  const res = await api("/api/library/snapshot", { method: "POST", body: {} });
  if (btn) { btn.disabled = false; btn.textContent = "导出快照"; }
  if (!res.ok) { toast(res.error, "error"); return; }
  toast(`快照已导出：${res.data.path}（${fmtStorageBytes(res.data.size || 0)}）`, "success");
  await loadLibraryInfo();
}


/* ---------- Scan settings ---------- */
async function loadScanSettings() {
  const res = await api("/api/settings/scan");
  if (!res.ok) return;
  const s = res.data;
  state.scanSettings = s;
  const cb = $("#scan-delete-originals");
  if (cb) cb.checked = !!s.delete_originals;
  const autoDedupe = $("#scan-auto-dedupe");
  if (autoDedupe) autoDedupe.checked = !!s.auto_dedupe;
}
async function saveScanSettings() {
  const cb = $("#scan-delete-originals");
  const autoDedupe = $("#scan-auto-dedupe");
  if (!cb && !autoDedupe) return;
  const payload = {
    delete_originals: cb ? cb.checked : !!(state.scanSettings && state.scanSettings.delete_originals),
    auto_dedupe: autoDedupe ? autoDedupe.checked : !!(state.scanSettings && state.scanSettings.auto_dedupe),
  };
  const res = await api("/api/settings/scan", { method: "PUT", body: payload });
  if (!res.ok) {
    toast(res.error || "保存设置失败", "error");
    if (cb) cb.checked = !cb.checked;
    if (autoDedupe) autoDedupe.checked = !autoDedupe.checked;
    return;
  }
  state.scanSettings = res.data;
  toast("扫描设置已保存", "success");
}

/* ---------- Network diagnostics ---------- */
async function loadNetworkStatus() {
  const el = $("#lan-status");
  if (!el) return;
  const res = await api("/api/health");
  if (!res.ok) { el.textContent = "无法读取服务监听状态。"; return; }
  const h = res.data;
  const warning = h.warning ? `<div class="warning-text">${esc(h.warning)}</div>` : "";
  const fw = h.firewall || {};
  el.innerHTML = `当前监听：<code>${esc(h.listen_host)}:${esc(h.listen_port)}</code> · ` +
    `局域网地址：<code>${esc(h.lan_url || "")}</code> · 二维码地址：<code>${esc(h.public_base_url || "")}</code>` +
    warning +
    `<div>${esc(fw.hint || "若手机无法打开扫码页面，请检查防火墙 TCP 端口入站设置。")}</div>`;
}
