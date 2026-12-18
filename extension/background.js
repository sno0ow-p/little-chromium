const NATIVE_HOST_NAME = "dev.sno0ow.little_chromium";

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

const programmaticResizeUntil = new Map();
const boundsSaveTimers = new Map();
const memLittleWindows = new Map(); // windowId -> sourceBundleId (in-memory 0ms fast-path mirror)
const memWebOpenedTabIds = new Set();
const memExcludedWindowIds = new Set();
let memSettings = { ...DEFAULT_SETTINGS };
let memSettingsReady = false;
let memRestoreOnClose = true;
let sessionLockChain = Promise.resolve();
let warmNativePort = null;
let warmPortIdleTimer = null;

function ensureWarmNativePort() {
  if (warmPortIdleTimer) {
    clearTimeout(warmPortIdleTimer);
    warmPortIdleTimer = null;
  }
  if (warmNativePort) return warmNativePort;
  try {
    const port = chrome.runtime.connectNative(NATIVE_HOST_NAME);
    port.onDisconnect.addListener(() => {
      if (warmNativePort === port) {
        warmNativePort = null;
      }
    });
    warmNativePort = port;
    return port;
  } catch {
    return null;
  }
}

function scheduleWarmPortRelease(delayMs = 2000) {
  if (warmPortIdleTimer) clearTimeout(warmPortIdleTimer);
  warmPortIdleTimer = setTimeout(() => {
    warmPortIdleTimer = null;
    if (memLittleWindows.size === 0 && warmNativePort) {
      try {
        warmNativePort.disconnect();
      } catch {
        // Ignore
      }
      warmNativePort = null;
    }
  }, delayMs);
}

function postFastNativeRestore(bundleId) {
  const payload = { action: "restoreSourceApp", bundleId: bundleId || "" };
  if (warmNativePort) {
    try {
      warmNativePort.postMessage(payload);
      scheduleWarmPortRelease(2000);
      return;
    } catch {
      warmNativePort = null;
    }
  }
  sendNativeMessage(payload);
}

function postFastNativeBounds(bounds) {
  const payload = { action: "saveLastBounds", bounds: bounds || null };
  if (warmNativePort) {
    try {
      warmNativePort.postMessage(payload);
      return;
    } catch {
      warmNativePort = null;
    }
  }
  sendNativeMessage(payload);
}

// Hydrate fast-path memory mirror on service worker startup
chrome.storage.local.get(DEFAULT_SETTINGS).then((s) => {
  memSettings = {
    ...DEFAULT_SETTINGS,
    ...s,
    excludedHosts: Array.isArray(s.excludedHosts) ? s.excludedHosts : []
  };
  memSettingsReady = true;
  memRestoreOnClose = Boolean(memSettings.restoreSourceAppOnClose);
}).catch(() => {});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area !== "local") return;
  for (const [k, v] of Object.entries(changes)) {
    memSettings[k] = v.newValue;
  }
  if (changes.excludedHosts) {
    memSettings.excludedHosts = Array.isArray(changes.excludedHosts.newValue)
      ? changes.excludedHosts.newValue
      : [];
  }
  if (changes.restoreSourceAppOnClose) {
    memRestoreOnClose = Boolean(changes.restoreSourceAppOnClose.newValue);
  }
  if (changes.lastBounds) {
    postFastNativeBounds(changes.lastBounds.newValue || null);
  }
});

function syncMemMirrorFromState(state) {
  memLittleWindows.clear();
  for (const id of state.littleWindowIds) {
    memLittleWindows.set(id, state.windowSourceApps[String(id)] || "");
  }
  memExcludedWindowIds.clear();
  for (const id of state.excludedWindowIds) {
    memExcludedWindowIds.add(id);
  }
  memWebOpenedTabIds.clear();
  for (const id of state.webOpenedTabIds) {
    memWebOpenedTabIds.add(id);
  }
  if (memLittleWindows.size > 0) {
    ensureWarmNativePort();
  } else {
    scheduleWarmPortRelease(2000);
  }
}

function withSessionLock(fn) {
  const next = sessionLockChain.then(fn, fn);
  sessionLockChain = next.catch(() => {});
  return next;
}

async function pruneClosedLittleWindows(state) {
  let liveIds;
  try {
    const allWins = await chrome.windows.getAll();
    liveIds = new Set(allWins.map((w) => w.id));
  } catch {
    return false;
  }
  let changed = false;
  for (const id of Array.from(state.littleWindowIds)) {
    if (!liveIds.has(id)) {
      state.littleWindowIds.delete(id);
      delete state.windowSourceApps[String(id)];
      changed = true;
    }
  }
  for (const id of Array.from(state.excludedWindowIds)) {
    if (!liveIds.has(id)) {
      state.excludedWindowIds.delete(id);
      changed = true;
    }
  }
  return changed;
}

// MARK: - Storage Helpers

async function getSettings() {
  const stored = await chrome.storage.local.get(DEFAULT_SETTINGS);
  return {
    ...DEFAULT_SETTINGS,
    ...stored,
    excludedHosts: Array.isArray(stored.excludedHosts) ? stored.excludedHosts : []
  };
}

async function getSessionState() {
  const data = await chrome.storage.session.get({
    littleWindowIds: [],
    excludedWindowIds: [],
    webOpenedTabIds: [],
    windowSourceApps: {},
    lastFocusedNormalWindowId: null
  });
  return {
    littleWindowIds: new Set(data.littleWindowIds),
    excludedWindowIds: new Set(data.excludedWindowIds),
    webOpenedTabIds: new Set(data.webOpenedTabIds),
    windowSourceApps: data.windowSourceApps && typeof data.windowSourceApps === "object"
      ? { ...data.windowSourceApps }
      : {},
    lastFocusedNormalWindowId: data.lastFocusedNormalWindowId
  };
}

async function saveSessionState(state) {
  syncMemMirrorFromState(state);
  await chrome.storage.session.set({
    littleWindowIds: Array.from(state.littleWindowIds),
    excludedWindowIds: Array.from(state.excludedWindowIds),
    webOpenedTabIds: Array.from(state.webOpenedTabIds),
    windowSourceApps: state.windowSourceApps,
    lastFocusedNormalWindowId: state.lastFocusedNormalWindowId
  });
}

function sendNativeMessage(payload) {
  return new Promise((resolve) => {
    try {
      chrome.runtime.sendNativeMessage(NATIVE_HOST_NAME, payload, (response) => {
        if (chrome.runtime.lastError) {
          resolve({ ok: false, error: chrome.runtime.lastError.message });
          return;
        }
        resolve(response || { ok: false, error: "Empty response from native host" });
      });
    } catch (err) {
      resolve({ ok: false, error: String(err) });
    }
  });
}

function isStandaloneWindowType(type) {
  return type === "popup" || type === "app";
}

function extractHost(urlString) {
  try {
    return new URL(urlString).hostname.toLowerCase();
  } catch {
    return "";
  }
}

async function attachSourceAppIfMissing(windowId, state) {
  const key = String(windowId);
  if (state.windowSourceApps[key]) return false;
  const resp = await sendNativeMessage({ action: "getLastSourceApp" });
  if (resp.ok && resp.sourceApp && resp.sourceApp.bundleId) {
    state.windowSourceApps[key] = resp.sourceApp.bundleId;
    return true;
  }
  return false;
}

// MARK: - Track Web-Opened Popups (OAuth / Payment Dialogs)

chrome.webNavigation.onCreatedNavigationTarget.addListener(async (details) => {
  if (!details || typeof details.tabId !== "number") return;
  memWebOpenedTabIds.add(details.tabId);
  let winToExclude = null;
  try {
    const tab = await chrome.tabs.get(details.tabId);
    if (tab && typeof tab.windowId === "number") {
      const win = await chrome.windows.get(tab.windowId);
      if (win && isStandaloneWindowType(win.type)) {
        winToExclude = win.id;
        memExcludedWindowIds.add(win.id);
      }
    }
  } catch {
    // Tab/window may already be gone
  }
  await withSessionLock(async () => {
    const state = await getSessionState();
    state.webOpenedTabIds.add(details.tabId);
    if (winToExclude !== null) {
      state.excludedWindowIds.add(winToExclude);
      state.littleWindowIds.delete(winToExclude);
      delete state.windowSourceApps[String(winToExclude)];
    }
    await saveSessionState(state);
  });
});

chrome.tabs.onCreated.addListener(async (tab) => {
  if (!tab || typeof tab.openerTabId !== "number") return;
  if (typeof tab.id === "number") {
    memWebOpenedTabIds.add(tab.id);
  }
  let winToExclude = null;
  if (typeof tab.windowId === "number") {
    try {
      const win = await chrome.windows.get(tab.windowId);
      if (win && isStandaloneWindowType(win.type)) {
        winToExclude = win.id;
        memExcludedWindowIds.add(win.id);
      }
    } catch {
      // Ignore
    }
  }
  await withSessionLock(async () => {
    const state = await getSessionState();
    if (typeof tab.id === "number") {
      state.webOpenedTabIds.add(tab.id);
    }
    if (winToExclude !== null) {
      state.excludedWindowIds.add(winToExclude);
      state.littleWindowIds.delete(winToExclude);
      delete state.windowSourceApps[String(winToExclude)];
    }
    await saveSessionState(state);
  });
});

chrome.tabs.onRemoved.addListener(async (tabId) => {
  await withSessionLock(async () => {
    const state = await getSessionState();
    if (state.webOpenedTabIds.delete(tabId)) {
      await saveSessionState(state);
    }
  });
});

// MARK: - Track Normal Window Focus, Little Chromium Bounds & Close Restore

chrome.windows.onFocusChanged.addListener(async (windowId) => {
  if (windowId === chrome.windows.WINDOW_ID_NONE) return;
  try {
    const win = await chrome.windows.get(windowId);
    if (win && win.type === "normal") {
      await withSessionLock(async () => {
        const state = await getSessionState();
        state.lastFocusedNormalWindowId = win.id;
        await saveSessionState(state);
      });
    }
  } catch {
    // Window closed before inspection
  }
});

chrome.windows.onBoundsChanged.addListener((win) => {
  if (!win || typeof win.id !== "number") return;
  if (!isStandaloneWindowType(win.type) || win.state !== "normal") return;

  const ignoreUntil = programmaticResizeUntil.get(win.id) || 0;
  if (Date.now() < ignoreUntil) return;

  const prevTimer = boundsSaveTimers.get(win.id);
  if (prevTimer) clearTimeout(prevTimer);

  const timer = setTimeout(async () => {
    boundsSaveTimers.delete(win.id);
    const state = await getSessionState();
    if (!state.littleWindowIds.has(win.id)) return;

    const settings = await getSettings();
    if (!settings.rememberBounds) return;

    try {
      const latest = await chrome.windows.get(win.id);
      if (!latest || latest.state !== "normal") return;
      if (
        typeof latest.left === "number" &&
        typeof latest.top === "number" &&
        typeof latest.width === "number" &&
        typeof latest.height === "number"
      ) {
        await chrome.storage.local.set({
          lastBounds: {
            left: latest.left,
            top: latest.top,
            width: latest.width,
            height: latest.height
          }
        });
      }
    } catch {
      // Window closed before save
    }
  }, 250);

  boundsSaveTimers.set(win.id, timer);
});

chrome.windows.onRemoved.addListener(async (windowId) => {
  // 0ms fast-path: fire native restore IMMEDIATELY before any async storage awaits
  let fastRestored = false;
  if (memLittleWindows.has(windowId)) {
    const fastBundleId = memLittleWindows.get(windowId) || "";
    memLittleWindows.delete(windowId);
    if (memLittleWindows.size === 0 && memRestoreOnClose) {
      fastRestored = true;
      postFastNativeRestore(fastBundleId);
    }
  }

  const pendingTimer = boundsSaveTimers.get(windowId);
  if (pendingTimer) {
    clearTimeout(pendingTimer);
    boundsSaveTimers.delete(windowId);
  }
  programmaticResizeUntil.delete(windowId);

  const restoreInfo = await withSessionLock(async () => {
    const state = await getSessionState();
    const wasLittleWindow = state.littleWindowIds.delete(windowId);
    const sourceBundleId = state.windowSourceApps[String(windowId)] || null;
    delete state.windowSourceApps[String(windowId)];

    let changed = wasLittleWindow || Boolean(sourceBundleId);
    if (state.excludedWindowIds.delete(windowId)) changed = true;
    if (state.lastFocusedNormalWindowId === windowId) {
      state.lastFocusedNormalWindowId = null;
      changed = true;
    }
    if (await pruneClosedLittleWindows(state)) {
      changed = true;
    }
    if (changed) {
      await saveSessionState(state);
    }

    return {
      shouldRestore: wasLittleWindow && state.littleWindowIds.size === 0,
      sourceBundleId
    };
  });

  // Fallback if service worker woke up cold and fast-path didn't fire
  if (!fastRestored && restoreInfo.shouldRestore) {
    const settings = await getSettings();
    if (settings.restoreSourceAppOnClose) {
      await sendNativeMessage({
        action: "restoreSourceApp",
        bundleId: restoreInfo.sourceBundleId || ""
      });
    }
  }
});

chrome.windows.onCreated.addListener(async (win) => {
  if (!win || !isStandaloneWindowType(win.type)) return;
  if (memExcludedWindowIds.has(win.id)) return;

  // Query tab immediately (no 80ms sleep) so window is placed before it finishes appearing
  let tabs = [];
  try {
    tabs = await chrome.tabs.query({ windowId: win.id });
  } catch {
    return;
  }

  const primaryTab = tabs[0];
  if (primaryTab && (typeof primaryTab.openerTabId === "number" || memWebOpenedTabIds.has(primaryTab.id))) {
    memExcludedWindowIds.add(win.id);
    await withSessionLock(async () => {
      const state = await getSessionState();
      state.excludedWindowIds.add(win.id);
      await saveSessionState(state);
    });
    return;
  }

  const settings = memSettingsReady ? memSettings : await getSettings();
  if (primaryTab && primaryTab.url) {
    const host = extractHost(primaryTab.url);
    if (host && settings.excludedHosts.includes(host)) {
      memExcludedWindowIds.add(win.id);
      await withSessionLock(async () => {
        const state = await getSessionState();
        state.excludedWindowIds.add(win.id);
        await saveSessionState(state);
      });
      return;
    }
  }

  // Apply saved bounds IMMEDIATELY before session/native-host bookkeeping to prevent visible jumping
  const existingCount = memLittleWindows.has(win.id)
    ? Math.max(0, memLittleWindows.size - 1)
    : memLittleWindows.size;
  memLittleWindows.set(win.id, memLittleWindows.get(win.id) || "");
  ensureWarmNativePort();
  applyPopupGeometry(win, settings, existingCount);

  // Run session persistence & source-app attachment in background after window is already positioned
  await withSessionLock(async () => {
    const state = await getSessionState();
    await pruneClosedLittleWindows(state);
    if (state.excludedWindowIds.has(win.id)) return;
    state.littleWindowIds.add(win.id);
    await attachSourceAppIfMissing(win.id, state);
    await saveSessionState(state);
  });
});

async function applyPopupGeometry(win, settings, existingCount) {
  const cascadeIndex = existingCount % 6;
  const cascadeOffset = cascadeIndex * 26;

  const saved = settings.rememberBounds && settings.lastBounds ? settings.lastBounds : null;
  let updateInfo = null;

  if (
    saved &&
    typeof saved.left === "number" &&
    typeof saved.top === "number" &&
    typeof saved.width === "number" &&
    typeof saved.height === "number"
  ) {
    updateInfo = {
      left: Math.round(saved.left + cascadeOffset),
      top: Math.round(saved.top + cascadeOffset),
      width: Math.max(480, Math.min(2400, Math.round(saved.width))),
      height: Math.max(400, Math.min(1800, Math.round(saved.height)))
    };
  } else if (settings.autoResize) {
    const width = Math.max(480, Math.min(2200, Number(settings.windowWidth) || DEFAULT_SETTINGS.windowWidth));
    const height = Math.max(400, Math.min(1600, Number(settings.windowHeight) || DEFAULT_SETTINGS.windowHeight));
    updateInfo = { width, height };
    if (typeof win.left === "number" && typeof win.top === "number" && cascadeOffset > 0) {
      updateInfo.left = win.left + cascadeOffset;
      updateInfo.top = win.top + cascadeOffset;
    }
  }

  const updatePayload = updateInfo ? { ...updateInfo, focused: true } : { focused: true };

  programmaticResizeUntil.set(win.id, Date.now() + 900);
  try {
    await chrome.windows.update(win.id, updatePayload);
  } catch {
    // Fallback if saved coordinates were on a disconnected monitor
    try {
      const fallback = updateInfo
        ? { width: updateInfo.width, height: updateInfo.height, focused: true }
        : { focused: true };
      await chrome.windows.update(win.id, fallback);
    } catch {
      // Window may have been closed or locked
    }
  }

  // Re-assert focus briefly after launch so the main browser window cannot steal Cmd+W focus
  setTimeout(async () => {
    try {
      const state = await getSessionState();
      if (!state.littleWindowIds.has(win.id)) return;
      await chrome.windows.update(win.id, { focused: true });
    } catch {
      // Ignore if window already closed
    }
  }, 220);
}

async function notifyUnmountLittleBar(tabId) {
  if (typeof tabId !== "number") return;
  try {
    await chrome.tabs.sendMessage(tabId, { type: "unmountLittleBar" });
  } catch {
    // Ignore if content script is not loaded on this tab
  }
}

chrome.tabs.onAttached.addListener(async (tabId, attachInfo) => {
  if (!attachInfo || typeof attachInfo.newWindowId !== "number") return;
  try {
    const win = await chrome.windows.get(attachInfo.newWindowId);
    if (win && win.type === "normal") {
      await notifyUnmountLittleBar(tabId);
      setTimeout(() => notifyUnmountLittleBar(tabId), 150);
    }
  } catch {
    // Ignore
  }
});

chrome.tabs.onActivated.addListener(async (activeInfo) => {
  if (!activeInfo || typeof activeInfo.windowId !== "number") return;
  try {
    const win = await chrome.windows.get(activeInfo.windowId);
    if (win && win.type === "normal") {
      await notifyUnmountLittleBar(activeInfo.tabId);
    }
  } catch {
    // Ignore
  }
});

// MARK: - Promote Little Chromium Tab to Main Browser Window

async function findTargetNormalWindow(state) {
  const normalWindows = await chrome.windows.getAll({ windowTypes: ["normal"] });
  if (!normalWindows.length) return null;

  if (state.lastFocusedNormalWindowId !== null) {
    const preferred = normalWindows.find((w) => w.id === state.lastFocusedNormalWindowId);
    if (preferred) return preferred;
  }

  return normalWindows.find((w) => w.state !== "minimized") || normalWindows[0];
}

async function clearLittleWindowTracking(windowId) {
  memLittleWindows.delete(windowId);
  await withSessionLock(async () => {
    const state = await getSessionState();
    state.littleWindowIds.delete(windowId);
    delete state.windowSourceApps[String(windowId)];
    await pruneClosedLittleWindows(state);
    await saveSessionState(state);
  });
}

async function closePopupAndRestore(windowId) {
  const info = await withSessionLock(async () => {
    const state = await getSessionState();
    const bundleId = state.windowSourceApps[String(windowId)] || memLittleWindows.get(windowId) || "";
    state.littleWindowIds.delete(windowId);
    delete state.windowSourceApps[String(windowId)];
    memLittleWindows.delete(windowId);
    await pruneClosedLittleWindows(state);
    await saveSessionState(state);
    return {
      shouldRestore: state.littleWindowIds.size === 0,
      bundleId
    };
  });

  // Zero-flash close: activate Slack FIRST while popup is still open, then close popup in background
  if (info.shouldRestore) {
    const settings = await getSettings();
    if (settings.restoreSourceAppOnClose) {
      await sendNativeMessage({
        action: "restoreSourceApp",
        bundleId: info.bundleId
      });
    }
  }

  try {
    await chrome.windows.remove(windowId);
  } catch {
    // Already closed
  }
  return { ok: true };
}

async function promoteTabToMainWindow(tab) {
  if (!tab || typeof tab.id !== "number" || typeof tab.windowId !== "number") {
    return { ok: false, error: "Invalid tab" };
  }

  let sourceWindow;
  try {
    sourceWindow = await chrome.windows.get(tab.windowId);
  } catch {
    return { ok: false, error: "Source window not found" };
  }

  if (!sourceWindow || !isStandaloneWindowType(sourceWindow.type)) {
    return { ok: false, error: "Not a Little Chromium popup window" };
  }

  const state = await getSessionState();
  const targetNormalWin = await findTargetNormalWindow(state);

  // Unmount floating bar BEFORE reparenting (while tab message channel is guaranteed attached)
  await notifyUnmountLittleBar(tab.id);

  // Clear tracking BEFORE removing/moving so windows.onRemoved does NOT jump back to Slack
  await clearLittleWindowTracking(tab.windowId);

  if (!targetNormalWin) {
    try {
      const created = await chrome.windows.create({
        tabId: tab.id,
        type: "normal",
        focused: true
      });
      if (created && created.id) {
        state.lastFocusedNormalWindowId = created.id;
        await saveSessionState(state);
      }
      await notifyUnmountLittleBar(tab.id);
      setTimeout(() => notifyUnmountLittleBar(tab.id), 150);
      return { ok: true, method: "adopt-new-normal" };
    } catch {
      const created = await chrome.windows.create({
        url: tab.url,
        type: "normal",
        focused: true
      });
      if (created && created.id) {
        state.lastFocusedNormalWindowId = created.id;
        await saveSessionState(state);
      }
      try {
        await chrome.windows.remove(tab.windowId);
      } catch {
        // Already closed
      }
      return { ok: true, method: "recreate-new-normal" };
    }
  }

  // Tier 1: Direct move
  try {
    await chrome.tabs.move(tab.id, { windowId: targetNormalWin.id, index: -1 });
    await chrome.tabs.update(tab.id, { active: true });
    await chrome.windows.update(targetNormalWin.id, { focused: true });
    await notifyUnmountLittleBar(tab.id);
    setTimeout(() => notifyUnmountLittleBar(tab.id), 150);
    return { ok: true, method: "direct-move" };
  } catch {
    // Expected if browser restricts cross-type tabs.move
  }

  // Tier 2: Reload-free 2-step reparent
  let tempWinId = null;
  try {
    const tempWin = await chrome.windows.create({
      tabId: tab.id,
      type: "normal",
      focused: false
    });
    tempWinId = tempWin ? tempWin.id : null;
    await chrome.tabs.move(tab.id, { windowId: targetNormalWin.id, index: -1 });
    await chrome.tabs.update(tab.id, { active: true });
    await chrome.windows.update(targetNormalWin.id, { focused: true });
    await notifyUnmountLittleBar(tab.id);
    setTimeout(() => notifyUnmountLittleBar(tab.id), 150);
    return { ok: true, method: "two-step-reparent" };
  } catch {
    if (tempWinId !== null) {
      try {
        const remaining = await chrome.tabs.query({ windowId: tempWinId });
        if (remaining.length === 0) {
          await chrome.windows.remove(tempWinId);
        }
      } catch {
        // Ignore
      }
    }
  }

  // Tier 3: Safe fallback
  try {
    await chrome.tabs.create({
      windowId: targetNormalWin.id,
      url: tab.url,
      active: true
    });
    await chrome.windows.update(targetNormalWin.id, { focused: true });
    try {
      await chrome.windows.remove(tab.windowId);
    } catch {
      // Ignore
    }
    return { ok: true, method: "create-and-close" };
  } catch (err) {
    return { ok: false, error: String(err) };
  }
}

// MARK: - Keyboard Command (Cmd+Shift+O)

async function getActiveStandaloneTab(providedTab) {
  if (providedTab && typeof providedTab.windowId === "number") {
    try {
      const win = await chrome.windows.get(providedTab.windowId);
      if (win && isStandaloneWindowType(win.type)) {
        return providedTab;
      }
    } catch {
      // Ignore
    }
  }
  try {
    const allWins = await chrome.windows.getAll({ populate: true });
    const focusedStandalone = allWins.find((w) => w.focused && isStandaloneWindowType(w.type));
    if (focusedStandalone && focusedStandalone.tabs && focusedStandalone.tabs.length > 0) {
      return focusedStandalone.tabs.find((t) => t.active) || focusedStandalone.tabs[0];
    }
  } catch {
    // Ignore
  }
  return null;
}

async function getCommandShortcuts() {
  try {
    const cmds = await chrome.commands.getAll();
    const map = {};
    for (const c of cmds) {
      if (c && c.name) {
        map[c.name] = c.shortcut || "";
      }
    }
    return map;
  } catch {
    return {};
  }
}

chrome.commands.onCommand.addListener(async (command, tab) => {
  if (command === "open-in-browser") {
    const targetTab = await getActiveStandaloneTab(tab);
    if (targetTab) {
      await promoteTabToMainWindow(targetTab);
    }
    return;
  }

  if (command === "close-little-chromium") {
    const targetTab = await getActiveStandaloneTab(tab);
    if (targetTab && typeof targetTab.windowId === "number") {
      await closePopupAndRestore(targetTab.windowId);
    }
  }
});

// MARK: - Messages from Content Script & Options UI

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  handleMessage(message, sender).then(sendResponse).catch((err) => {
    sendResponse({ ok: false, error: String(err) });
  });
  return true;
});

async function handleMessage(message, sender) {
  switch (message?.type) {
    case "isStillLittleWindow": {
      const tab = sender?.tab;
      if (!tab || typeof tab.windowId !== "number") {
        return { active: false };
      }
      try {
        const win = await chrome.windows.get(tab.windowId);
        return { active: Boolean(win && isStandaloneWindowType(win.type)) };
      } catch {
        return { active: false };
      }
    }

    case "checkLittleWindow": {
      const tab = sender?.tab;
      if (!tab || typeof tab.windowId !== "number") {
        return { active: false };
      }
      let win;
      try {
        win = await chrome.windows.get(tab.windowId);
      } catch {
        return { active: false };
      }
      if (!win || !isStandaloneWindowType(win.type)) {
        return { active: false };
      }

      const settings = await getSettings();
      const host = extractHost(tab.url || "");
      if (host && settings.excludedHosts.includes(host)) {
        return { active: false };
      }

      const allowed = await withSessionLock(async () => {
        const state = await getSessionState();
        await pruneClosedLittleWindows(state);
        if (
          state.excludedWindowIds.has(win.id) ||
          typeof tab.openerTabId === "number" ||
          state.webOpenedTabIds.has(tab.id)
        ) {
          return false;
        }
        // Double-check window is still open before recording
        try {
          await chrome.windows.get(win.id);
        } catch {
          return false;
        }
        let stateChanged = false;
        if (!state.littleWindowIds.has(win.id)) {
          state.littleWindowIds.add(win.id);
          stateChanged = true;
        }
        if (await attachSourceAppIfMissing(win.id, state)) {
          stateChanged = true;
        }
        if (stateChanged) {
          await saveSessionState(state);
        }
        return true;
      });

      if (!allowed) {
        return { active: false };
      }

      const nativeResp = await sendNativeMessage({ action: "listProfiles" });
      const profiles = nativeResp.ok && Array.isArray(nativeResp.profiles) ? nativeResp.profiles : [];
      const shortcuts = await getCommandShortcuts();

      return {
        active: true,
        settings,
        host,
        profiles,
        shortcuts
      };
    }

    case "promoteToMain": {
      const tab = sender?.tab;
      if (!tab) return { ok: false, error: "No sender tab" };
      return await promoteTabToMainWindow(tab);
    }

    case "closeAndRestore": {
      const tab = sender?.tab;
      if (!tab || typeof tab.windowId !== "number") {
        return { ok: false, error: "No sender window" };
      }
      return await closePopupAndRestore(tab.windowId);
    }

    case "navigateToUrl": {
      const tab = sender?.tab;
      const targetUrl = typeof message.url === "string" ? message.url.trim() : "";
      if (!tab || !/^https?:\/\//i.test(targetUrl)) {
        return { ok: false, error: "Invalid URL" };
      }

      if (message.openInMain) {
        const state = await getSessionState();
        const targetNormalWin = await findTargetNormalWindow(state);
        if (targetNormalWin) {
          await chrome.tabs.create({
            windowId: targetNormalWin.id,
            url: targetUrl,
            active: true
          });
          await chrome.windows.update(targetNormalWin.id, { focused: true });
        } else {
          const created = await chrome.windows.create({
            url: targetUrl,
            type: "normal",
            focused: true
          });
          if (created && created.id) {
            await withSessionLock(async () => {
              const s = await getSessionState();
              s.lastFocusedNormalWindowId = created.id;
              await saveSessionState(s);
            });
          }
        }
        return { ok: true };
      }

      await chrome.tabs.update(tab.id, { url: targetUrl });
      return { ok: true };
    }

    case "switchProfile": {
      const tab = sender?.tab;
      const profileDirectory = message.profileDirectory;
      const mode = message.mode === "normal" ? "normal" : "popup";
      if (!tab || !tab.url || !profileDirectory) {
        return { ok: false, error: "Missing tab or profileDirectory" };
      }

      const resp = await sendNativeMessage({
        action: "openInProfile",
        profileDirectory,
        url: tab.url,
        mode
      });

      if (resp.ok) {
        await clearLittleWindowTracking(tab.windowId);
        try {
          await chrome.windows.remove(tab.windowId);
        } catch {
          // Ignore
        }
      }
      return resp;
    }

    case "excludeHost": {
      const host = (message.host || "").toLowerCase().trim();
      if (!host) return { ok: false };
      const settings = await getSettings();
      if (!settings.excludedHosts.includes(host)) {
        settings.excludedHosts.push(host);
        await chrome.storage.local.set({ excludedHosts: settings.excludedHosts });
      }
      return { ok: true };
    }

    case "nativeStatus": {
      const ping = await sendNativeMessage({ action: "ping" });
      const list = ping.ok ? await sendNativeMessage({ action: "listProfiles" }) : { ok: false, profiles: [] };
      return {
        connected: Boolean(ping.ok),
        browser: ping.ok ? (ping.browser || null) : null,
        error: ping.ok ? null : ping.error,
        profiles: list.ok && Array.isArray(list.profiles) ? list.profiles : [],
        extensionId: chrome.runtime.id
      };
    }

    default:
      return { ok: false, error: "Unknown message type" };
  }
}
