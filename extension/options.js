const DEFAULT_SETTINGS = {
  autoResize: true,
  rememberBounds: true,
  restoreSourceAppOnClose: true,
  windowWidth: 1040,
  windowHeight: 780,
  lastBounds: null,
  barPosition: "top-right",
  barCustomPos: null,
  profileLabel: "",
  excludedHosts: []
};

const elStatus = document.getElementById("native-status");
const elRememberBounds = document.getElementById("remember-bounds");
const elSavedBoundsInfo = document.getElementById("saved-bounds-info");
const elResetBounds = document.getElementById("reset-bounds");
const elRestoreSource = document.getElementById("restore-source");
const elAutoResize = document.getElementById("auto-resize");
const elSizeInputs = document.getElementById("size-inputs");
const elWinWidth = document.getElementById("win-width");
const elWinHeight = document.getElementById("win-height");
const elBarPosition = document.getElementById("bar-position");
const elBarPosInfo = document.getElementById("bar-pos-info");
const elResetBarPos = document.getElementById("reset-bar-pos");
const elOpenShortcuts = document.getElementById("open-shortcuts");
const elExcludedList = document.getElementById("excluded-list");
const elExcludedEmpty = document.getElementById("excluded-empty");
const elToast = document.getElementById("saved-toast");

let toastTimer = null;

function showSaved() {
  elToast.textContent = "Saved";
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => {
    elToast.textContent = "";
  }, 1200);
}

async function savePartial(patch) {
  await chrome.storage.local.set(patch);
  showSaved();
}

function renderSavedBounds(bounds) {
  if (bounds && typeof bounds.left === "number" && typeof bounds.width === "number") {
    elSavedBoundsInfo.textContent = `(${bounds.left}, ${bounds.top}) · ${bounds.width}×${bounds.height}`;
    elResetBounds.disabled = false;
    elResetBounds.style.opacity = "1";
  } else {
    elSavedBoundsInfo.textContent = "Not set (move/resize any popup to save)";
    elResetBounds.disabled = true;
    elResetBounds.style.opacity = "0.45";
  }
}

function renderBarPos(customPos) {
  if (customPos && typeof customPos.offsetX === "number") {
    elBarPosInfo.textContent = `Custom (${customPos.anchorY}-${customPos.anchorX}: ${customPos.offsetX}px, ${customPos.offsetY}px)`;
    elResetBarPos.disabled = false;
    elResetBarPos.style.opacity = "1";
  } else {
    elBarPosInfo.textContent = "Using preset (drag the floating bar to move)";
    elResetBarPos.disabled = true;
    elResetBarPos.style.opacity = "0.45";
  }
}

function renderExcludedHosts(hosts) {
  elExcludedList.innerHTML = "";
  const list = Array.isArray(hosts) ? hosts : [];
  elExcludedEmpty.style.display = list.length ? "none" : "block";

  for (const host of list) {
    const item = document.createElement("div");
    item.className = "host-item";

    const label = document.createElement("span");
    label.textContent = host;

    const btn = document.createElement("button");
    btn.className = "host-remove";
    btn.type = "button";
    btn.title = "Remove exclusion";
    btn.textContent = "×";
    btn.addEventListener("click", async () => {
      const next = list.filter((h) => h !== host);
      await savePartial({ excludedHosts: next });
      renderExcludedHosts(next);
    });

    item.appendChild(label);
    item.appendChild(btn);
    elExcludedList.appendChild(item);
  }
}

async function loadAll() {
  const settings = await chrome.storage.local.get(DEFAULT_SETTINGS);
  elRememberBounds.checked = Boolean(settings.rememberBounds);
  renderSavedBounds(settings.lastBounds);
  elRestoreSource.checked = Boolean(settings.restoreSourceAppOnClose);
  elAutoResize.checked = Boolean(settings.autoResize);
  elWinWidth.value = settings.windowWidth || DEFAULT_SETTINGS.windowWidth;
  elWinHeight.value = settings.windowHeight || DEFAULT_SETTINGS.windowHeight;
  elSizeInputs.style.opacity = elAutoResize.checked ? "1" : "0.45";
  elBarPosition.value = settings.barPosition || "top-right";
  renderBarPos(settings.barCustomPos);
  renderExcludedHosts(settings.excludedHosts);

  const status = await chrome.runtime.sendMessage({ type: "nativeStatus" });
  if (status && status.connected) {
    const count = status.profiles ? status.profiles.length : 0;
    elStatus.textContent = `Host connected (${count})`;
    elStatus.className = "status-badge ok";
    elStatus.title = status.browser ? `Connected browser: ${status.browser}` : "";
  } else {
    elStatus.textContent = "Host disconnected";
    elStatus.className = "status-badge warn";
    elStatus.title = status?.error || "Run ./macos/sync-profiles.sh to register the native host.";
  }
}

elRememberBounds.addEventListener("change", () => {
  savePartial({ rememberBounds: elRememberBounds.checked });
});

elResetBounds.addEventListener("click", async () => {
  await savePartial({ lastBounds: null });
  renderSavedBounds(null);
});

elRestoreSource.addEventListener("change", () => {
  savePartial({ restoreSourceAppOnClose: elRestoreSource.checked });
});

elAutoResize.addEventListener("change", () => {
  elSizeInputs.style.opacity = elAutoResize.checked ? "1" : "0.45";
  savePartial({ autoResize: elAutoResize.checked });
});

elWinWidth.addEventListener("change", () => {
  const v = Math.max(480, Math.min(2200, Number(elWinWidth.value) || DEFAULT_SETTINGS.windowWidth));
  elWinWidth.value = v;
  savePartial({ windowWidth: v });
});

elWinHeight.addEventListener("change", () => {
  const v = Math.max(400, Math.min(1600, Number(elWinHeight.value) || DEFAULT_SETTINGS.windowHeight));
  elWinHeight.value = v;
  savePartial({ windowHeight: v });
});

elBarPosition.addEventListener("change", async () => {
  await savePartial({ barPosition: elBarPosition.value, barCustomPos: null });
  renderBarPos(null);
});

elResetBarPos.addEventListener("click", async () => {
  await savePartial({ barCustomPos: null });
  renderBarPos(null);
});

elOpenShortcuts.addEventListener("click", () => {
  chrome.tabs.create({ url: "chrome://extensions/shortcuts" });
});

loadAll();
