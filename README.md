# Little Chromium

**English** | [한국어](README.ko.md)

A personal macOS utility that brings Arc's **Little Arc** workflow to **Chromium-based browsers** (starting with **Google Chrome**) with full multi-profile support.

## Features

- **Real-time Bidirectional OAuth & Cookie Sharing**: Launches real browser windows with `--profile-directory` and `--app=<URL>`, so cookies, OAuth logins, password managers, and extensions stay 100% synced with the main browser window for that profile.
- **Per-Profile Direct Apps + Single Profile-Picker App**:
  - `Little Chrome (<Profile>).app`: Immediately opens a popup window in the bound Chrome profile without any prompt.
  - `Little Chrome.app`: Displays a lightweight native macOS profile picker near the cursor (`1`–`9`, `↑↓`, `Enter`, or click to open a popup; `⌘+Click` or `⌘+Enter` to open in the main browser window; `Esc` to cancel).
- **Minimal Floating Bar & Keyboard Shortcuts**:
  - Compact frosted-glass pill with only two icons: **Open in main window (`↗`)** and **Close popup (`✕`)**.
  - **Open in main window (`⇧⌘O`)**: Promotes the popup page into a new tab in the same profile's main browser window (reparenting without reload when permitted by the browser).
  - **Clean Close (`✕` or custom shortcut)**: Restores focus to the previous app (e.g., Slack) before closing the popup, preventing the main browser window from flashing.
  - **URL Bar Overlay (`⌘L`)**: Keeps the address hidden by default; press `⌘L` to open an Arc-style command bar to inspect, edit, or search (`Enter` navigates in the popup, `⌘+Enter` opens in the main browser window).
- **Persistent Popup Bounds**: Automatically remembers the last position and size you moved/resized a Little Chromium popup to.

---

## Setup

### 1. Build macOS `.app` Bundles & Register Native Host

Run the interactive setup script to inspect your local Chrome profiles and build apps only for the profiles you select:

```bash
./macos/sync-profiles.sh
```

Useful options:
```bash
# List detected browser profiles and installed apps
./macos/sync-profiles.sh --list

# Non-interactively install specific profiles plus the single picker app
./macos/sync-profiles.sh --profiles "Work,Personal" --picker

# Interactively remove installed apps
./macos/sync-profiles.sh --remove
```

### 2. Load the Browser Extension (Once per Profile)

In each Chrome profile where you use Little Chromium:

1. Navigate to `chrome://extensions`
2. Enable **Developer mode** (top right)
3. Click **Load unpacked** and select the `extension/` directory in this repository
4. *(Optional)* Visit `chrome://extensions/shortcuts` to customize the **Open in main window** (default `⇧⌘O`) and **Close Little Chromium popup** shortcuts.

### 3. Connect as a macOS Browser

Each generated `Little Chrome.app` and `Little Chrome (<Profile>).app` registers standard `http`/`https` and `public.html` handlers:
- Select it directly under **System Settings → Desktop & Dock → Default web browser**, or
- Target it from any macOS URL router or launcher.

---

## Tips & Troubleshooting

- **Open on the current Space without switching Desktops**: Right-click Google Chrome in the Dock → **Options** → ensure **Assign To** is set to **None**.
- **After adding or renaming Chrome profiles**: Re-run `./macos/sync-profiles.sh` to refresh your `.app` bundles and `profiles.json`.
