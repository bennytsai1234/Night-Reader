/* 夜读 PC 本地书库 - book detail, transfer modal, duplicates */
"use strict";

let modalKeyHandler = null;
let sendCountdownTimer = null;

function openModal(html, className = "") {
  closeModal();
  const root = $("#modal-root");
  root.innerHTML = `<div class="modal-backdrop" data-modal-backdrop><div class="modal ${className}">${html}</div></div>`;
  root.querySelector("[data-modal-backdrop]").addEventListener("click", (ev) => {
    if (ev.target.hasAttribute("data-modal-backdrop")) closeModal();
  });
  $$("[data-modal-close]", root).forEach((btn) => btn.addEventListener("click", closeModal));
  modalKeyHandler = (ev) => { if (ev.key === "Escape") closeModal(); };
  document.addEventListener("keydown", modalKeyHandler);
}
function closeModal() {
  if (sendCountdownTimer) { clearInterval(sendCountdownTimer); sendCountdownTimer = null; }
  if (modalKeyHandler) { document.removeEventListener("keydown", modalKeyHandler); modalKeyHandler = null; }
  const root = $("#modal-root");
  if (root) root.innerHTML = "";
}

function categoryOptions(selected) {
  const paths = (state.taxonomy && state.taxonomy.paths) || [];
  const opts = [`<option value="未分类" ${selected === "未分类" || !selected ? "selected" : ""}>未分类</option>`];
  paths.forEach((p) => {
    const indent = "　".repeat(Math.max(0, (p.level || 1) - 1));
    opts.push(`<option value="${esc(p.path)}" ${selected === p.path ? "selected" : ""}>${esc(indent + p.name)}</option>`);
  });
  if (selected && selected !== "未分类" && !paths.some((p) => p.path === selected)) {
    opts.push(`<option value="${esc(selected)}" selected>${esc(selected)}</option>`);
  }
  return opts.join("");
}

async function openBookDetail(bookId) {
  openModal(`<div class="modal-body"><div class="loading">正在读取书籍详情…</div></div>`, "narrow");
  const res = await api(`/api/books/${bookId}`);
  if (!res.ok) {
    openModal(`<div class="modal-head"><h2>读取失败</h2><button class="modal-close" data-modal-close>×</button></div><div class="modal-body"><p>${esc(res.error)}</p></div>`, "narrow");
    return;
  }
  renderDetailModal(res.data);
}

function renderDetailModal(book) {
  const dupMembers = book.duplicates || [];
  const cover = book.cover_url
    ? `<img src="${esc(book.cover_url)}" alt="${esc(book.title)} 封面" onerror="this.style.display='none'">`
    : `<div class="cover-fallback">${esc(book.title.slice(0, 12))}</div>`;
  const badges = [
    `<span class="badge format">${esc(formatLabel(book.format))}</span>`,
    `<span class="status-pill ${esc(book.status)}">${esc(statusLabel(book.status))}</span>`,
    book.dup_group && book.is_primary ? '<span class="badge primary">重复组保留版本</span>' : "",
    book.dup_group && !book.is_primary ? '<span class="badge dupe">重复副本</span>' : "",
    uploadBadge(book),
  ].filter(Boolean).join("");
  const sourceInfo = book.source_archive
    ? `<span><b>来源压缩包</b>${esc(book.source_archive)}${book.archive_chain && book.archive_chain.length ? ` → ${esc(book.archive_chain.join(" → "))}` : ""}</span>`
    : "";
  const dupSection = dupMembers.length ? `
    <div class="detail-section">
      <h4>重复关系（${dupMembers.length + 1} 本，均保留，不删除源文件）</h4>
      <div class="dup-member-row ${book.is_primary ? "primary" : ""}">
        <div class="dup-member-main"><strong>${esc(book.title)}</strong>
          <span class="small muted">${esc(formatLabel(book.format))} · ${esc(fmtWords(book.word_count))} · 当前查看</span>
        </div>
        ${book.is_primary ? '<span class="badge primary">保留版本</span>' : ""}
      </div>
      ${dupMembers.map((m) => `
        <div class="dup-member-row ${m.is_primary ? "primary" : ""}">
          <div class="dup-member-main"><strong>${esc(m.title)}</strong>
            <span class="small muted">${esc(formatLabel(m.format))} · ${esc(fmtWords(m.word_count))} · ${esc(m.source_archive || m.source_path || "")}</span>
          </div>
          ${m.is_primary ? '<span class="badge primary">保留版本</span>' : `<button class="btn small" data-set-primary="${m.id}">设为保留版本</button>`}
          <button class="btn small ghost" data-open-other="${m.id}">查看</button>
        </div>`).join("")}
    </div>` : "";

  const convertButton = book.needs_conversion
    ? `<button class="btn" id="btn-convert-book">${book.upload_state === "conversion_failed" ? "重试转换 EPUB" : "转换为 EPUB"}</button>`
    : "";
  const sendDisabled = !book.can_send && book.upload_state !== "convertible";

  openModal(`
    <div class="modal-head">
      <h2>书籍详情</h2>
      <button class="modal-close" data-modal-close>×</button>
    </div>
    <div class="modal-body">
      <div class="detail-layout">
        <div>
          <div class="detail-cover">${cover}</div>
          <div class="detail-badges" style="margin-top:12px">${badges}</div>
        </div>
        <div>
          <h3 class="detail-title">${esc(book.title)}</h3>
          <div class="detail-author">${esc(book.author || "作者未知")}</div>
          ${book.upload_note ? `<div class="small muted" style="margin-bottom:10px">${esc(book.upload_note)}</div>` : ""}
          <div class="detail-intro">${esc(book.intro || "暂无简介")}</div>
          <div class="detail-section">
            <h4>书目信息</h4>
            <div class="meta-grid">
              <span><b>分类</b>${esc(book.category || "未分类")}${book.category_locked ? "（已锁定）" : ""}</span>
              <span><b>状态</b>${esc(statusLabel(book.status))}${book.status_locked ? "（已锁定）" : ""}</span>
              <span><b>字数</b>${esc(fmtWords(book.word_count))}</span>
              <span><b>大小</b>${esc(fmtSize(book.file_size))}</span>
              <span><b>格式</b>${esc(formatLabel(book.format))}</span>
              <span><b>标签</b>${esc((book.tags || []).join("、") || "—")}</span>
              <span><b>添加时间</b>${esc(fmtDate(book.added_at))}</span>
              <span><b>文件路径</b>${esc(book.file_path)}</span>
              ${sourceInfo}
            </div>
          </div>
          ${dupSection}
          <div class="detail-section">
            <h4>手动编辑（分类与状态可锁定，重新扫描不会覆盖）</h4>
            <form id="detail-edit-form" class="form-grid">
              <label>书名<input type="text" name="title" value="${esc(book.title)}" required></label>
              <label>作者<input type="text" name="author" value="${esc(book.author || "")}"></label>
              <label>分类<select name="category">${categoryOptions(book.category)}</select></label>
              <label>状态
                <select name="status">
                  <option value="unknown" ${book.status === "unknown" ? "selected" : ""}>状态未知</option>
                  <option value="serializing" ${book.status === "serializing" ? "selected" : ""}>连载中</option>
                  <option value="completed" ${book.status === "completed" ? "selected" : ""}>已完结</option>
                </select>
              </label>
              <label class="check-row"><input type="checkbox" name="category_locked" ${book.category_locked ? "checked" : ""}> 锁定分类</label>
              <label class="check-row"><input type="checkbox" name="status_locked" ${book.status_locked ? "checked" : ""}> 锁定状态</label>
              <label class="full">标签（用逗号或顿号分隔）
                <input type="text" name="tags" value="${esc((book.tags || []).join("，"))}">
              </label>
              <label class="full">简介
                <textarea name="intro" rows="3">${esc(book.intro || "")}</textarea>
              </label>
            </form>
          </div>
          <div class="modal-actions">
            <button class="btn primary" id="btn-save-book">保存修改</button>
            <button class="btn" id="btn-send-book" ${sendDisabled ? "disabled" : ""}>${book.upload_state === "convertible" ? "转换并发送到手机" : "发送到手机"}</button>
            ${convertButton}
            ${book.category_locked || book.status_locked ? '<button class="btn ghost" id="btn-unlock-book">解锁并重新识别</button>' : ""}
            <button class="btn ghost" data-modal-close>关闭</button>
          </div>
        </div>
      </div>
    </div>
  `);

  $("#btn-save-book").addEventListener("click", () => saveBookEdits(book.id));
  $("#btn-send-book").addEventListener("click", () => openSendModal(book.id));
  const convertBtn = $("#btn-convert-book");
  if (convertBtn) convertBtn.addEventListener("click", () => convertBook(book.id, convertBtn));
  const unlockBtn = $("#btn-unlock-book");
  if (unlockBtn) unlockBtn.addEventListener("click", () => unlockBook(book.id));
  $$("[data-set-primary]", $("#modal-root")).forEach((btn) => btn.addEventListener("click", async () => {
    const res = await api(`/api/books/${btn.dataset.setPrimary}/set-primary`, { method: "POST" });
    if (!res.ok) { toast(res.error, "error"); return; }
    toast("已设为保留版本", "success");
    await Promise.all([loadStats(), loadBooks()]);
    renderDetailModal(res.data);
  }));
  $$("[data-open-other]", $("#modal-root")).forEach((btn) => btn.addEventListener("click", () => openBookDetail(Number(btn.dataset.openOther))));
}

function parseTagsInput(raw) {
  return String(raw || "").split(/[,，、;；\n]+/).map((s) => s.trim()).filter(Boolean);
}
async function saveBookEdits(bookId) {
  const form = $("#detail-edit-form");
  if (!form) return;
  const fd = new FormData(form);
  const payload = {
    title: String(fd.get("title") || "").trim(),
    author: String(fd.get("author") || "").trim(),
    category: String(fd.get("category") || "未分类"),
    category_locked: form.elements.category_locked.checked,
    status: String(fd.get("status") || "unknown"),
    status_locked: form.elements.status_locked.checked,
    tags: parseTagsInput(fd.get("tags")),
    intro: String(fd.get("intro") || "").trim(),
  };
  const btn = $("#btn-save-book");
  if (btn) { btn.disabled = true; btn.textContent = "保存中…"; }
  const res = await api(`/api/books/${bookId}`, { method: "PATCH", body: payload });
  if (!res.ok) {
    toast(res.error, "error");
    if (btn) { btn.disabled = false; btn.textContent = "保存修改"; }
    return;
  }
  toast("已保存", "success");
  await Promise.all([loadStats(), loadBooks()]);
  renderDetailModal(res.data);
  if (state.view === "duplicates") loadDuplicates();
}
async function unlockBook(bookId) {
  const res = await api(`/api/books/${bookId}`, { method: "PATCH", body: { category_locked: false, status_locked: false } });
  if (!res.ok) { toast(res.error, "error"); return; }
  toast("已解锁并按规则重新识别", "success");
  await Promise.all([loadStats(), loadBooks()]);
  renderDetailModal(res.data);
}
async function convertBook(bookId, btn) {
  if (btn) { btn.disabled = true; btn.textContent = "转换中…"; }
  const res = await api(`/api/books/${bookId}/convert`, { method: "POST" });
  if (!res.ok) {
    toast("转换失败：" + res.error, "error");
    if (btn) { btn.disabled = false; btn.textContent = "重试转换 EPUB"; }
    await openBookDetail(bookId);
    return;
  }
  toast("已转换为 EPUB，可发送到手机", "success");
  await Promise.all([loadStats(), loadBooks()]);
  renderDetailModal(res.data);
}

/* ---------- Send to phone ---------- */
async function openSendModal(bookId) {
  openModal(`
    <div class="modal-head"><h2>发送到手机</h2><button class="modal-close" data-modal-close>×</button></div>
    <div class="modal-body"><div class="loading">正在生成一次性传输链接…</div></div>
  `, "narrow");
  const res = await api(`/api/books/${bookId}/transfer-token`, { method: "POST" });
  if (!res.ok) {
    openModal(`
      <div class="modal-head"><h2>无法发送</h2><button class="modal-close" data-modal-close>×</button></div>
      <div class="modal-body">
        <p class="warning-text">${esc(res.error)}</p>
        <p class="send-note">如果本机安装了 Calibre（ebook-convert），可在书籍详情里先转换为 EPUB。也可以在环境变量 CALIBRE_EBOOK_CONVERT 指定 ebook-convert 路径。</p>
        <div class="modal-actions"><button class="btn" data-modal-close>关闭</button></div>
      </div>
    `, "narrow");
    return;
  }
  const data = res.data;
  openModal(`
    <div class="modal-head"><h2>发送到手机</h2><button class="modal-close" data-modal-close>×</button></div>
    <div class="modal-body">
      <div class="send-book">
        ${data.book && data.book.cover_url ? `<img class="send-cover" src="${esc(data.book.cover_url)}" alt="">` : `<div class="send-cover"></div>`}
        <div>
          <h3>${esc(data.title)}</h3>
          <div class="small muted">${esc(data.author || "作者未知")} · ${esc(formatLabel(data.format))}${data.converted ? " · 已转换 EPUB" : ""}</div>
        </div>
      </div>
      <div class="qr-box"><img src="${esc(data.qr_url)}" alt="传输二维码" onerror="this.parentElement.textContent='二维码加载失败，可直接复制链接';"></div>
      <div class="send-countdown" id="send-countdown">剩余时间计算中…</div>
      <div class="send-url" id="send-page-url">${esc(data.transfer_page_url)}</div>
      <div class="modal-actions" style="justify-content:center">
        <button class="btn small" id="btn-copy-transfer-url">复制传输页链接</button>
        <button class="btn small" id="btn-copy-deeplink">复制深链</button>
      </div>
      <div class="detail-section">
        <a class="send-deeplink" href="${esc(data.deep_link)}">用「夜读」App 接收</a>
        <div class="send-note">用手机扫描二维码打开传输页，再点「用夜读 App 接收」。链接 5 分钟内有效，仅可下载一次，只对应这本书。需要手机和电脑连接同一个 WiFi。</div>
      </div>
      <div class="detail-section">
        <div class="send-fileinfo">
          <span><b>文件名</b> ${esc(data.filename)}</span>
          <span><b>大小</b> ${esc(fmtSize(data.size))}</span>
          <span><b>格式</b> ${esc(formatLabel(data.format))}</span>
          <span><b>字数</b> ${esc(fmtWords(data.book ? data.book.word_count : 0))}</span>
          <span style="grid-column:1/-1"><b>SHA-256</b> <span style="word-break:break-all">${esc(data.sha256)}</span></span>
        </div>
      </div>
    </div>
  `, "narrow");
  const expiresAt = new Date(data.expires_at).getTime();
  const tick = () => {
    const el = $("#send-countdown");
    if (!el) return;
    const left = Math.max(0, Math.floor((expiresAt - Date.now()) / 1000));
    if (left <= 0) {
      el.textContent = "链接已过期，请重新生成";
      clearInterval(sendCountdownTimer);
      sendCountdownTimer = null;
    } else {
      const m = String(Math.floor(left / 60)).padStart(2, "0");
      const s = String(left % 60).padStart(2, "0");
      el.textContent = `链接剩余 ${m}:${s}（一次性）`;
    }
  };
  tick();
  sendCountdownTimer = setInterval(tick, 1000);
  $("#btn-copy-transfer-url").addEventListener("click", () => copyText(data.transfer_page_url));
  $("#btn-copy-deeplink").addEventListener("click", () => copyText(data.deep_link));
}
async function copyText(text) {
  try {
    await navigator.clipboard.writeText(text);
    toast("已复制", "success");
  } catch (_) {
    window.prompt("复制下面的内容：", text);
  }
}

/* ---------- Duplicates view ---------- */
async function loadDuplicates() {
  const box = $("#duplicates-container");
  if (!box) return;
  box.innerHTML = `<div class="loading">正在读取重复关系…</div>`;
  const res = await api("/api/duplicates");
  if (!res.ok) { box.innerHTML = `<div class="empty-state"><h3>读取失败</h3><p>${esc(res.error)}</p></div>`; return; }
  state.duplicates = res.data.groups || [];
  renderDuplicates();
}
function renderDuplicates() {
  const box = $("#duplicates-container");
  if (!box) return;
  const groups = state.duplicates;
  if (!groups.length) {
    box.innerHTML = `<div class="empty-state"><h3>没有发现重复书籍</h3><p>扫描后会自动按 SHA-256、规范化文本指纹、书名与作者检测重复关系。</p></div>`;
    return;
  }
  const summaryText = `共 ${groups.length} 组重复，涉及 ${groups.reduce((n, g) => n + g.members.length, 0)} 本书。自动清理会保留每组最佳副本并删除其余副本；手动「设为保留版本」会锁定该副本。`;
  box.innerHTML = `<p class="muted" style="margin-bottom:12px">${esc(summaryText)}</p>` + groups.map((group) => `
    <div class="card dup-group">
      <div class="dup-group-head">
        <h3>${esc(group.members[0].title)} <span class="small muted">· ${group.members.length} 本</span></h3>
        <div>${(group.reasons || []).map((r) => `<span class="dup-reason">${esc(DUP_REASON_LABELS[r] || r)}</span>`).join("")}</div>
      </div>
      ${group.members.map((m) => `
        <div class="dup-item ${m.is_primary ? "primary" : ""}">
          ${m.cover_url ? `<img class="dup-item-cover" src="${esc(m.cover_url)}" alt="" loading="lazy">` : `<div class="dup-item-cover"></div>`}
          <div class="dup-item-main">
            <div class="dup-item-title">${esc(m.title)}</div>
            <div class="dup-item-sub">${esc(m.author || "作者未知")} · ${esc(formatLabel(m.format))} · ${esc(fmtWords(m.word_count))} · ${esc(fmtSize(m.file_size))} · ${esc(m.source_archive || m.file_path || "")}</div>
          </div>
          <div class="dup-item-actions">
            ${m.is_primary ? '<span class="badge primary">保留版本</span>' : `<button class="btn small" data-dup-primary="${m.id}">设为保留版本</button>`}
            <button class="btn small ghost" data-dup-open="${m.id}">详情</button>
          </div>
        </div>`).join("")}
    </div>`).join("");
  $$("[data-dup-primary]", box).forEach((btn) => btn.addEventListener("click", async () => {
    const res = await api(`/api/books/${btn.dataset.dupPrimary}/set-primary`, { method: "POST" });
    if (!res.ok) { toast(res.error, "error"); return; }
    toast("已设为保留版本", "success");
    await loadDuplicates();
    await Promise.all([loadStats(), loadBooks()]);
  }));
  $$("[data-dup-open]", box).forEach((btn) => btn.addEventListener("click", () => openBookDetail(Number(btn.dataset.dupOpen))));
}

function renderDedupeStatus(data) {
  const el = $("#dedupe-status");
  if (!el) return;
  if (!data || data.status === "idle") {
    el.textContent = "尚未运行自动清理。可先用 Dry-run 预览，再执行清理。";
    return;
  }
  if (data.status === "running") {
    el.innerHTML = `自动清理进行中：${esc(data.phase || "准备中")} ${Number(data.processed || 0)}/${Number(data.total || 0)}`;
    return;
  }
  if (data.status !== "completed") {
    el.innerHTML = `<span class="warning-text">自动清理失败：${esc(data.error || "未知错误")}</span>`;
    return;
  }
  const r = data.report || data;
  const mode = r.dry_run ? "预览（未删除）" : "已清理";
  const deleted = r.dry_run ? (r.planned_deleted_books || 0) : (r.deleted_books || 0);
  const saved = r.dry_run ? (r.estimated_saved_bytes || 0) : (r.saved_bytes || 0);
  el.innerHTML = `${esc(mode)}完成 · 重复组 ${Number(r.groups_total || 0)} · 保留 ${Number(r.kept_books || r.groups_processed || 0)} 本 · ` +
    `删除 ${Number(deleted)} 本 · 跳过 ${Number(r.groups_skipped || 0)} 组 · ` +
    `回收空间 ${esc(fmtSize(saved))}（${esc(fmtSize(r.deleted_file_bytes || 0))} 逻辑体积） · ` +
    `AI：${esc(r.ai_status || "")} · 耗时 ${Number(r.duration_seconds || 0).toFixed(1)}s`;
}

async function loadDedupeStatus() {
  const res = await api("/api/duplicates/auto");
  if (!res.ok) return;
  renderDedupeStatus(res.data);
}
async function startAutoDedupe(dryRun) {
  if (!dryRun) {
    const ok = window.confirm("确认自动清理重复？每组保留评分最高的一本，删除其余副本与孤立 blob；本次操作不可撤销，请确认已有备份。");
    if (!ok) return;
  }
  const dryBtn = $("#btn-dedupe-dryrun");
  const runBtn = $("#btn-dedupe-run");
  if (dryBtn) dryBtn.disabled = true;
  if (runBtn) runBtn.disabled = true;
  const res = await api("/api/duplicates/auto", { method: "POST", body: { dry_run: !!dryRun } });
  if (dryBtn) dryBtn.disabled = false;
  if (runBtn) runBtn.disabled = false;
  if (!res.ok) { toast(res.error, "error"); return; }
  toast(dryRun ? "已开始预览清理" : "已开始自动清理", "success");
  renderDedupeStatus(res.data);
  pollDedupeStatus();
}
async function pollDedupeStatus() {
  clearTimeout(state.dedupePollTimer);
  const res = await api("/api/duplicates/auto");
  if (!res.ok) return;
  renderDedupeStatus(res.data);
  if (res.data.status === "running") {
    state.dedupePollTimer = setTimeout(pollDedupeStatus, 1500);
    return;
  }
  if (res.data.status === "completed") {
    await Promise.all([loadDuplicates(), loadStats(), loadBooks()]);
  }
}
