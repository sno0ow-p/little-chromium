(() => {
  if (window.top !== window) return;
  if (document.getElementById("little-chromium-floating-host")) return;

  let hostEl = null;
  let shadow = null;
  let urlBarHostEl = null;
  let urlBarShadow = null;
  let urlBarOpen = false;
  let previousActiveEl = null;
  let currentSettings = null;
  let currentHost = "";
  let commandShortcuts = {};
  let suppressNextClick = false;
  let isDraggingBar = false;

  const OPEN_ICON = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"><path d="M6.5 3.5H3.5a1 1 0 0 0-1 1v8a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1v-3"/><path d="M9.5 2.5h4v4"/><path d="M7 9l6.5-6.5"/></svg>`;
  const CLOSE_ICON = `<svg width="13" height="13" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round"><path d="M4.2 4.2l7.6 7.6M11.8 4.2l-7.6 7.6"/></svg>`;
  const GLOBE_ICON = `<svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><circle cx="8" cy="8" r="5.5"/><path d="M2.8 8h10.4"/><path d="M8 2.5c1.5 1.5 2.2 3.5 2.2 5.5S9.5 12 8 13.5C6.5 12 5.8 10 5.8 8S6.5 4 8 2.5Z"/></svg>`;

  async function init() {
    let info;
    try {
      info = await chrome.runtime.sendMessage({ type: "checkLittleWindow" });
    } catch {
      return;
    }
    if (!info || !info.active) return;

    currentSettings = info.settings || {};
    currentHost = info.host || location.hostname;
    commandShortcuts = info.shortcuts || {};
    mountUI();
  }

  function escapeHtml(str) {
    return String(str)
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function parseShortcut(str) {
    if (!str || typeof str !== "string") return null;
    const s = str.trim();
    if (!s) return null;

    let meta = false;
    let ctrl = false;
    let alt = false;
    let shift = false;
    let keyToken = "";

    if (s.includes("+")) {
      const parts = s.split("+").map((p) => p.trim()).filter(Boolean);
      for (const p of parts) {
        const lower = p.toLowerCase();
        if (lower === "command" || lower === "cmd" || lower === "meta") meta = true;
        else if (lower === "ctrl" || lower === "control" || lower === "macctrl") ctrl = true;
        else if (lower === "alt" || lower === "option") alt = true;
        else if (lower === "shift") shift = true;
        else keyToken = p;
      }
    } else {
      let rest = s;
      if (rest.includes("⌘")) { meta = true; rest = rest.replaceAll("⌘", ""); }
      if (rest.includes("⌃")) { ctrl = true; rest = rest.replaceAll("⌃", ""); }
      if (rest.includes("⌥")) { alt = true; rest = rest.replaceAll("⌥", ""); }
      if (rest.includes("⇧")) { shift = true; rest = rest.replaceAll("⇧", ""); }
      keyToken = rest.trim();
    }

    if (!keyToken || (!meta && !ctrl && !alt)) return null;
    return { meta, ctrl, alt, shift, keyToken: keyToken.toUpperCase() };
  }

  function matchesEventShortcut(e, parsed) {
    if (!parsed) return false;
    if (e.metaKey !== parsed.meta) return false;
    if (e.ctrlKey !== parsed.ctrl) return false;
    if (e.altKey !== parsed.alt) return false;
    if (e.shiftKey !== parsed.shift) return false;

    const token = parsed.keyToken;
    if (token.length === 1 && token >= "A" && token <= "Z") {
      if (e.code === `Key${token}`) return true;
    }
    if (token.length === 1 && token >= "0" && token <= "9") {
      if (e.code === `Digit${token}`) return true;
    }
    if (e.key && e.key.toUpperCase() === token) return true;
    if (e.code && e.code.toUpperCase() === token) return true;
    return false;
  }

  function handleShortcutKeyDown(e) {
    if (e.repeat) return;

    const isCmdL =
      e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey &&
      (e.code === "KeyL" || (e.key && e.key.toLowerCase() === "l"));
    if (isCmdL) {
      e.preventDefault();
      e.stopPropagation();
      openUrlBar();
      return;
    }

    if (urlBarOpen && e.key === "Escape") {
      e.preventDefault();
      e.stopPropagation();
      closeUrlBar();
      return;
    }

    const openParsed = parseShortcut(commandShortcuts["open-in-browser"] || "⇧⌘O");
    if (matchesEventShortcut(e, openParsed)) {
      e.preventDefault();
      e.stopPropagation();
      unmountUI();
      chrome.runtime.sendMessage({ type: "promoteToMain" });
      return;
    }

    const closeParsed = parseShortcut(commandShortcuts["close-little-chromium"] || "⇧⌘W");
    if (matchesEventShortcut(e, closeParsed)) {
      e.preventDefault();
      e.stopPropagation();
      chrome.runtime.sendMessage({ type: "closeAndRestore" });
    }
  }

  function resolveUserInputToUrl(raw) {
    const trimmed = (raw || "").trim();
    if (!trimmed) return null;
    if (/^https?:\/\//i.test(trimmed)) return trimmed;
    if (/^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?(\/.*)?$/i.test(trimmed)) {
      return `http://${trimmed}`;
    }
    if (!/\s/.test(trimmed) && /^[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?(\/.*)?$/i.test(trimmed)) {
      return `https://${trimmed}`;
    }
    return `https://www.google.com/search?q=${encodeURIComponent(trimmed)}`;
  }

  function openUrlBar() {
    if (urlBarOpen && urlBarShadow) {
      const input = urlBarShadow.getElementById("lc-url-input");
      if (input) {
        input.focus();
        input.select();
      }
      return;
    }

    previousActiveEl = document.activeElement;

    if (!urlBarHostEl) {
      urlBarHostEl = document.createElement("div");
      urlBarHostEl.id = "little-chromium-urlbar-host";
      urlBarHostEl.style.cssText =
        "all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: auto;";
      urlBarShadow = urlBarHostEl.attachShadow({ mode: "closed" });
    }

    urlBarShadow.innerHTML = `
      <style>
        :host { all: initial; }
        * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Apple SD Gothic Neo", sans-serif; }
        .backdrop {
          position: fixed;
          inset: 0;
          background: rgba(15, 23, 42, 0.16);
          display: flex;
          justify-content: center;
          align-items: flex-start;
          padding-top: 56px;
        }
        .box {
          width: min(620px, calc(100vw - 32px));
          border-radius: 14px;
          background: rgba(250, 251, 254, 0.94);
          border: 1px solid rgba(15, 23, 42, 0.14);
          box-shadow: 0 20px 50px rgba(0, 0, 0, 0.24), 0 2px 8px rgba(0, 0, 0, 0.08);
          backdrop-filter: blur(20px) saturate(170%);
          -webkit-backdrop-filter: blur(20px) saturate(170%);
          padding: 10px 12px 9px;
          color: #0f172a;
        }
        .input-row {
          display: flex;
          align-items: center;
          gap: 8px;
        }
        .globe {
          color: #64748b;
          display: inline-flex;
          flex-shrink: 0;
        }
        input {
          flex: 1;
          border: none;
          outline: none;
          background: transparent;
          color: inherit;
          font-size: 14px;
          font-weight: 500;
          line-height: 1.4;
          padding: 4px 2px;
          min-width: 0;
        }
        .go-btn {
          appearance: none;
          border: none;
          background: rgba(37, 99, 235, 0.12);
          color: #1d4ed8;
          font-size: 12px;
          font-weight: 600;
          padding: 5px 10px;
          border-radius: 8px;
          cursor: pointer;
          flex-shrink: 0;
        }
        .go-btn:hover {
          background: rgba(37, 99, 235, 0.22);
        }
        .hint {
          margin-top: 7px;
          padding-top: 6px;
          border-top: 1px solid rgba(15, 23, 42, 0.08);
          font-size: 11px;
          color: rgba(15, 23, 42, 0.52);
          display: flex;
          justify-content: space-between;
          gap: 12px;
        }
        @media (prefers-color-scheme: dark) {
          .backdrop {
            background: rgba(0, 0, 0, 0.3);
          }
          .box {
            background: rgba(28, 32, 42, 0.94);
            border-color: rgba(255, 255, 255, 0.16);
            color: #f1f5f9;
            box-shadow: 0 22px 54px rgba(0, 0, 0, 0.55);
          }
          .globe {
            color: #94a3b8;
          }
          .go-btn {
            background: rgba(96, 165, 250, 0.22);
            color: #93c5fd;
          }
          .go-btn:hover {
            background: rgba(96, 165, 250, 0.32);
          }
          .hint {
            border-top-color: rgba(255, 255, 255, 0.1);
            color: rgba(241, 245, 249, 0.55);
          }
        }
      </style>
      <div class="backdrop" id="lc-url-backdrop">
        <div class="box" id="lc-url-box">
          <div class="input-row">
            <span class="globe">${GLOBE_ICON}</span>
            <input id="lc-url-input" type="text" spellcheck="false" autocomplete="off" placeholder="Enter URL or search..." />
            <button class="go-btn" id="lc-url-go" type="button">Go</button>
          </div>
          <div class="hint">
            <span>Enter: Open in popup  ·  ⌘Enter: Open in main browser window</span>
            <span>Esc: Close</span>
          </div>
        </div>
      </div>
    `;

    (document.documentElement || document.body).appendChild(urlBarHostEl);
    urlBarOpen = true;

    const backdrop = urlBarShadow.getElementById("lc-url-backdrop");
    const box = urlBarShadow.getElementById("lc-url-box");
    const input = urlBarShadow.getElementById("lc-url-input");
    const goBtn = urlBarShadow.getElementById("lc-url-go");

    input.value = window.location.href;

    const submit = async (openInMain) => {
      const targetUrl = resolveUserInputToUrl(input.value);
      if (!targetUrl) {
        closeUrlBar();
        return;
      }
      closeUrlBar();
      await chrome.runtime.sendMessage({
        type: "navigateToUrl",
        url: targetUrl,
        openInMain: Boolean(openInMain)
      });
    };

    backdrop.addEventListener("mousedown", (e) => {
      if (e.target === backdrop) {
        e.preventDefault();
        closeUrlBar();
      }
    });

    box.addEventListener("mousedown", (e) => {
      e.stopPropagation();
    });

    goBtn.addEventListener("click", (e) => {
      e.stopPropagation();
      submit(e.metaKey || e.ctrlKey);
    });

    input.addEventListener("keydown", (e) => {
      e.stopPropagation();
      if (e.key === "Escape") {
        e.preventDefault();
        closeUrlBar();
        return;
      }
      if (e.key === "Enter" && !e.isComposing) {
        e.preventDefault();
        submit(e.metaKey || e.ctrlKey);
      }
    });

    requestAnimationFrame(() => {
      input.focus();
      input.select();
    });
  }

  function closeUrlBar() {
    urlBarOpen = false;
    if (urlBarHostEl && urlBarHostEl.parentNode) {
      urlBarHostEl.parentNode.removeChild(urlBarHostEl);
    }
    if (previousActiveEl && typeof previousActiveEl.focus === "function") {
      try {
        previousActiveEl.focus();
      } catch {
        // Ignore
      }
    }
    previousActiveEl = null;
  }

  function mountUI() {
    if (hostEl) return;

    hostEl = document.createElement("div");
    hostEl.id = "little-chromium-floating-host";
    hostEl.style.cssText =
      "all: initial; position: fixed; z-index: 2147483647; pointer-events: none;";

    shadow = hostEl.attachShadow({ mode: "closed" });
    render();

    (document.documentElement || document.body).appendChild(hostEl);
    applyHostPosition();

    window.addEventListener("keydown", handleShortcutKeyDown, true);
    window.addEventListener("focus", verifyStillLittleWindow);
    window.addEventListener("resize", handleWindowResize);
    document.addEventListener("visibilitychange", verifyStillLittleWindow);
    chrome.storage.onChanged.addListener(handleStorageChange);
    chrome.runtime.onMessage.addListener(handleRuntimeMessage);
  }

  function handleWindowResize() {
    if (currentSettings?.barCustomPos) {
      applyHostPosition();
    }
    verifyStillLittleWindow();
  }

  let verifyTimer = null;
  function verifyStillLittleWindow() {
    if (!hostEl) return;
    clearTimeout(verifyTimer);
    verifyTimer = setTimeout(async () => {
      if (!hostEl) return;
      try {
        const res = await chrome.runtime.sendMessage({ type: "isStillLittleWindow" });
        if (!res || !res.active) {
          unmountUI();
        }
      } catch {
        // Extension reloaded or context invalidated
        unmountUI();
      }
    }, 60);
  }

  function handleRuntimeMessage(msg) {
    if (msg && msg.type === "unmountLittleBar") {
      unmountUI();
    }
  }

  function clampToViewport(left, top, width, height) {
    const margin = 8;
    const maxLeft = Math.max(margin, window.innerWidth - width - margin);
    const maxTop = Math.max(margin, window.innerHeight - height - margin);
    return {
      left: Math.min(Math.max(margin, Math.round(left)), maxLeft),
      top: Math.min(Math.max(margin, Math.round(top)), maxTop)
    };
  }

  function getPillSize() {
    const pill = shadow?.querySelector(".pill");
    if (pill) {
      const r = pill.getBoundingClientRect();
      if (r.width > 0 && r.height > 0) return { width: r.width, height: r.height };
    }
    return { width: 70, height: 36 };
  }

  function applyHostPosition() {
    if (!hostEl) return;
    const custom = currentSettings?.barCustomPos;
    if (
      custom &&
      typeof custom.offsetX === "number" &&
      typeof custom.offsetY === "number"
    ) {
      const { width, height } = getPillSize();
      const rawLeft = custom.anchorX === "right"
        ? window.innerWidth - width - custom.offsetX
        : custom.offsetX;
      const rawTop = custom.anchorY === "bottom"
        ? window.innerHeight - height - custom.offsetY
        : custom.offsetY;
      const clamped = clampToViewport(rawLeft, rawTop, width, height);
      hostEl.style.left = `${clamped.left}px`;
      hostEl.style.top = `${clamped.top}px`;
      hostEl.style.right = "auto";
      hostEl.style.bottom = "auto";
      hostEl.style.transform = "none";
      return;
    }

    const position = currentSettings?.barPosition || "top-right";
    hostEl.style.top = "10px";
    hostEl.style.bottom = "auto";
    if (position === "top-center") {
      hostEl.style.left = "50%";
      hostEl.style.right = "auto";
      hostEl.style.transform = "translateX(-50%)";
    } else {
      hostEl.style.left = "auto";
      hostEl.style.right = "12px";
      hostEl.style.transform = "none";
    }
  }

  function handleStorageChange(changes, area) {
    if (area !== "local" || !currentSettings) return;
    let posChanged = false;
    if (changes.barPosition) {
      currentSettings.barPosition = changes.barPosition.newValue;
      posChanged = true;
    }
    if (changes.barCustomPos) {
      currentSettings.barCustomPos = changes.barCustomPos.newValue || null;
      posChanged = true;
    }
    if (posChanged && !isDraggingBar) {
      applyHostPosition();
    }
    if (changes.excludedHosts) {
      const nextExcluded = changes.excludedHosts.newValue || [];
      if (nextExcluded.includes(currentHost)) {
        unmountUI();
      }
    }
  }

  function unmountUI() {
    clearTimeout(verifyTimer);
    closeUrlBar();
    window.removeEventListener("keydown", handleShortcutKeyDown, true);
    window.removeEventListener("focus", verifyStillLittleWindow);
    window.removeEventListener("resize", handleWindowResize);
    document.removeEventListener("visibilitychange", verifyStillLittleWindow);
    chrome.storage.onChanged.removeListener(handleStorageChange);
    chrome.runtime.onMessage.removeListener(handleRuntimeMessage);
    if (hostEl && hostEl.parentNode) {
      hostEl.parentNode.removeChild(hostEl);
    }
    const stray = document.getElementById("little-chromium-floating-host");
    if (stray && stray.parentNode) {
      stray.parentNode.removeChild(stray);
    }
    hostEl = null;
    shadow = null;
  }

  function render() {
    if (!shadow) return;

    const openShortcutLabel = commandShortcuts["open-in-browser"] || "⇧⌘O";
    const closeShortcutLabel = commandShortcuts["close-little-chromium"] || "⇧⌘W";

    shadow.innerHTML = `
      <style>
        :host { all: initial; }
        * { box-sizing: border-box; }
        .pill {
          pointer-events: auto;
          display: inline-flex;
          align-items: center;
          gap: 2px;
          padding: 4px;
          border-radius: 999px;
          background: rgba(248, 249, 252, 0.86);
          border: 1px solid rgba(15, 23, 42, 0.12);
          box-shadow: 0 6px 20px rgba(0, 0, 0, 0.14), 0 1px 3px rgba(0, 0, 0, 0.08);
          backdrop-filter: blur(14px) saturate(160%);
          -webkit-backdrop-filter: blur(14px) saturate(160%);
          color: #0f172a;
          opacity: 0.84;
          transition: opacity 0.16s ease, box-shadow 0.16s ease;
          user-select: none;
          cursor: grab;
          touch-action: none;
        }
        .pill:hover {
          opacity: 1;
          box-shadow: 0 8px 24px rgba(0, 0, 0, 0.18), 0 1px 4px rgba(0, 0, 0, 0.1);
        }
        .pill.dragging,
        .pill.dragging .btn {
          cursor: grabbing;
          opacity: 1;
        }
        .btn {
          appearance: none;
          border: none;
          background: transparent;
          color: inherit;
          width: 28px;
          height: 28px;
          padding: 0;
          border-radius: 999px;
          display: inline-flex;
          align-items: center;
          justify-content: center;
          cursor: pointer;
          transition: background 0.14s ease, color 0.14s ease;
        }
        .btn.open:hover {
          background: rgba(37, 99, 235, 0.14);
          color: #1d4ed8;
        }
        .btn.close:hover {
          background: rgba(220, 38, 38, 0.12);
          color: #dc2626;
        }
        .btn:active {
          transform: scale(0.94);
        }
        .sep {
          width: 1px;
          height: 14px;
          background: rgba(15, 23, 42, 0.12);
        }

        @media (prefers-color-scheme: dark) {
          .pill {
            background: rgba(28, 32, 42, 0.86);
            border-color: rgba(255, 255, 255, 0.14);
            color: #f1f5f9;
            box-shadow: 0 8px 24px rgba(0, 0, 0, 0.42);
          }
          .btn.open:hover {
            background: rgba(96, 165, 250, 0.22);
            color: #93c5fd;
          }
          .btn.close:hover {
            background: rgba(248, 113, 113, 0.18);
            color: #fca5a5;
          }
          .sep {
            background: rgba(255, 255, 255, 0.14);
          }
        }
      </style>
      <div class="pill" id="lc-pill">
        <button class="btn open" id="lc-open-main" type="button" aria-label="Open in main window" title="Open in main window (${escapeHtml(openShortcutLabel)})">${OPEN_ICON}</button>
        <div class="sep"></div>
        <button class="btn close" id="lc-close" type="button" aria-label="Close popup" title="Close popup (${escapeHtml(closeShortcutLabel)})">${CLOSE_ICON}</button>
      </div>
    `;

    const pill = shadow.getElementById("lc-pill");
    setupDrag(pill);

    shadow.getElementById("lc-open-main").addEventListener("click", async (e) => {
      e.stopPropagation();
      if (suppressNextClick) {
        suppressNextClick = false;
        return;
      }
      unmountUI();
      await chrome.runtime.sendMessage({ type: "promoteToMain" });
    });

    shadow.getElementById("lc-close").addEventListener("click", async (e) => {
      e.stopPropagation();
      if (suppressNextClick) {
        suppressNextClick = false;
        return;
      }
      await chrome.runtime.sendMessage({ type: "closeAndRestore" });
    });
  }

  function setupDrag(pill) {
    let pointerId = null;
    let startClientX = 0;
    let startClientY = 0;
    let originLeft = 0;
    let originTop = 0;
    let pillWidth = 70;
    let pillHeight = 36;
    let movedBeyondThreshold = false;

    const onPointerMove = (e) => {
      if (e.pointerId !== pointerId || !hostEl) return;
      const dx = e.clientX - startClientX;
      const dy = e.clientY - startClientY;

      if (!movedBeyondThreshold) {
        if (Math.hypot(dx, dy) < 4) return;
        movedBeyondThreshold = true;
        isDraggingBar = true;
        pill.classList.add("dragging");
        try {
          pill.setPointerCapture(pointerId);
        } catch {
          // Ignore
        }
      }

      const next = clampToViewport(originLeft + dx, originTop + dy, pillWidth, pillHeight);
      hostEl.style.left = `${next.left}px`;
      hostEl.style.top = `${next.top}px`;
      hostEl.style.right = "auto";
      hostEl.style.bottom = "auto";
      hostEl.style.transform = "none";
    };

    const finishDrag = (e) => {
      if (e.pointerId !== pointerId) return;
      window.removeEventListener("pointermove", onPointerMove, true);
      window.removeEventListener("pointerup", finishDrag, true);
      window.removeEventListener("pointercancel", finishDrag, true);

      try {
        if (pill.hasPointerCapture(pointerId)) {
          pill.releasePointerCapture(pointerId);
        }
      } catch {
        // Ignore
      }

      pointerId = null;
      pill.classList.remove("dragging");

      if (movedBeyondThreshold && hostEl) {
        suppressNextClick = true;
        setTimeout(() => {
          suppressNextClick = false;
        }, 50);

        const rect = pill.getBoundingClientRect();
        const distLeft = Math.max(8, Math.round(rect.left));
        const distRight = Math.max(8, Math.round(window.innerWidth - rect.right));
        const distTop = Math.max(8, Math.round(rect.top));
        const distBottom = Math.max(8, Math.round(window.innerHeight - rect.bottom));

        const customPos = {
          anchorX: distLeft <= distRight ? "left" : "right",
          offsetX: Math.min(distLeft, distRight),
          anchorY: distTop <= distBottom ? "top" : "bottom",
          offsetY: Math.min(distTop, distBottom)
        };

        if (currentSettings) {
          currentSettings.barCustomPos = customPos;
        }
        chrome.storage.local.set({ barCustomPos: customPos }).catch(() => {});
      }

      isDraggingBar = false;
      movedBeyondThreshold = false;
    };

    pill.addEventListener("pointerdown", (e) => {
      if (e.button !== 0 || !hostEl) return;
      const rect = pill.getBoundingClientRect();
      pointerId = e.pointerId;
      startClientX = e.clientX;
      startClientY = e.clientY;
      originLeft = rect.left;
      originTop = rect.top;
      pillWidth = rect.width;
      pillHeight = rect.height;
      movedBeyondThreshold = false;

      window.addEventListener("pointermove", onPointerMove, true);
      window.addEventListener("pointerup", finishDrag, true);
      window.addEventListener("pointercancel", finishDrag, true);
    });
  }

  init();
})();
