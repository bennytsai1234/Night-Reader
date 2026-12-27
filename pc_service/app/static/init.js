/* 夜读 PC 本地书库 - bindings & bootstrap */
"use strict";

function bindEvents() {
  $$(".nav-btn").forEach((btn) => btn.addEventListener("click", () => switchView(btn.dataset.view)));

  const search = $("#search-input");
  if (search) {
    const doSearch = debounce(() => {
      state.filters.q = search.value.trim();
      state.page = 1;
      loadBooks();
    }, 240);
    search.addEventListener("input", doSearch);
    search.addEventListener("keydown", (ev) => {
      if (ev.key === "Enter") { state.filters.q = search.value.trim(); state.page = 1; loadBooks(); }
    });
  }

  const bindSelect = (id, key) => {
    const el = $(id);
    if (!el) return;
    el.addEventListener("change", () => {
      state.filters[key] = el.value;
      state.page = 1;
      loadBooks();
    });
  };
  bindSelect("#filter-status", "status");
  bindSelect("#filter-format", "format");
  bindSelect("#filter-duplicate", "duplicate");

  const sort = $("#sort-select");
  if (sort) sort.addEventListener("change", () => { state.sort = sort.value; state.page = 1; loadBooks(); });

  const clear = $("#clear-filters");
  if (clear) clear.addEventListener("click", clearFilters);

  const tree = $("#category-tree");
  if (tree) {
    tree.addEventListener("click", (ev) => {
      const toggle = ev.target.closest("[data-cat-toggle]");
      if (toggle) {
        const path = toggle.dataset.catToggle;
        if (!path) return;
        if (state.expandedCategories.has(path)) state.expandedCategories.delete(path);
        else state.expandedCategories.add(path);
        renderCategoryTree();
        return;
      }
      const label = ev.target.closest("[data-cat-select]");
      if (label) {
        state.filters.category = label.dataset.catSelect || "";
        state.page = 1;
        syncFilterControls();
        loadBooks();
      }
    });
  }

  const tags = $("#tag-filter");
  if (tags) {
    tags.addEventListener("click", (ev) => {
      const chip = ev.target.closest("[data-tag]");
      if (!chip) return;
      const tag = chip.dataset.tag;
      state.filters.tag = state.filters.tag === tag ? "" : tag;
      state.page = 1;
      renderTagFilter();
      loadBooks();
    });
  }

  const gridBtn = $("#view-grid-btn");
  const listBtn = $("#view-list-btn");
  if (gridBtn && listBtn) {
    gridBtn.addEventListener("click", () => { state.grid = true; gridBtn.classList.add("active"); listBtn.classList.remove("active"); renderBooks(); });
    listBtn.addEventListener("click", () => { state.grid = false; listBtn.classList.add("active"); gridBtn.classList.remove("active"); renderBooks(); });
  }

  const scanBtn = $("#btn-scan");
  if (scanBtn) scanBtn.addEventListener("click", () => startScan());

  const addFolderBtn = $("#btn-add-folder");
  if (addFolderBtn) addFolderBtn.addEventListener("click", addFolder);
  const folderInput = $("#folder-path-input");
  if (folderInput) folderInput.addEventListener("keydown", (ev) => { if (ev.key === "Enter") addFolder(); });
  const scanFolderPage = $("#btn-scan-folder-page");
  if (scanFolderPage) scanFolderPage.addEventListener("click", () => startScan());
  const deleteOriginals = $("#scan-delete-originals");
  if (deleteOriginals) deleteOriginals.addEventListener("change", saveScanSettings);
  const autoDedupe = $("#scan-auto-dedupe");
  if (autoDedupe) autoDedupe.addEventListener("change", saveScanSettings);

  const reloadScans = $("#btn-reload-scans");
  if (reloadScans) reloadScans.addEventListener("click", loadScans);
  const reloadDup = $("#btn-reload-dup");
  if (reloadDup) reloadDup.addEventListener("click", loadDuplicates);
  const dedupeDryBtn = $("#btn-dedupe-dryrun");
  if (dedupeDryBtn) dedupeDryBtn.addEventListener("click", () => startAutoDedupe(true));
  const dedupeRunBtn = $("#btn-dedupe-run");
  if (dedupeRunBtn) dedupeRunBtn.addEventListener("click", () => startAutoDedupe(false));
  const saveAi = $("#btn-save-ai");
  if (saveAi) saveAi.addEventListener("click", saveAiSettings);
  const compactBtn = $("#btn-compact");
  if (compactBtn) compactBtn.addEventListener("click", compactLibrary);
  const snapshotBtn = $("#btn-snapshot");
  if (snapshotBtn) snapshotBtn.addEventListener("click", snapshotLibrary);
}

async function init() {
  bindEvents();
  await Promise.all([loadTaxonomy(), loadFolders(), loadStats(), loadScanSettings()]);
  renderCategoryTree();
  renderTagFilter();
  renderFilterFormats();
  await loadBooks();
  const current = await api("/api/scans/current");
  if (current.ok && current.data && current.data.status === "running") {
    state.currentScan = current.data;
    renderCurrentScan(current.data);
    pollScan();
  } else if (current.ok && current.data) {
    renderCurrentScan(current.data);
  }
}

document.addEventListener("DOMContentLoaded", init);
