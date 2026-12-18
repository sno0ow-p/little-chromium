# Little Chromium

**English** | [한국어](README.ko.md)

A personal macOS utility that brings Arc's **Little Arc** workflow to **Chromium-based browsers** (**Google Chrome** and **ego lite**, side-by-side) with full multi-profile support.

## Features

- **Multi-Browser Coexistence**: Install and run **Google Chrome** (`Little Chrome`) and **ego lite** (`Little Ego`) side-by-side with isolated per-browser configuration, saved bounds, source-app restoration, Native Messaging Host binaries, and distinct icon themes (light Chrome theme vs. dark obsidian ego lite theme).
- **Real-time Bidirectional OAuth & Cookie Sharing**: Launches real browser windows with `--profile-directory` and `--app=<URL>`, so cookies, OAuth logins, password managers, and extensions stay 100% synced with the main browser window for that profile.
- **Per-Profile Direct Apps + Single Profile-Picker App**:
  - `Little Chrome (<Profile>).app` / `Little Ego (<Profile>).app`: Immediately opens a popup window in the bound browser profile without any prompt.
  - `Little Chrome.app` / `Little Ego.app`: Displays a lightweight native macOS profile picker near the cursor (`1`–`9`, `↑↓`, `Enter`, or click to open a popup; `⌘+Click` or `⌘+Enter` to open in the main browser window; `Esc` to cancel).
- **Minimal Floating Bar & Keyboard Shortcuts**:
  - Compact frosted-glass pill with only two icons: **Open in main window (`↗`)** and **Close popup (`✕`)**.
  - **Open in main window (`⇧⌘O`)**: Promotes the popup page into a new tab in the same profile's main browser window (reparenting without reload when permitted by the browser).
  - **Clean Close (`✕` or custom shortcut)**: Restores focus to the previous app (e.g., Slack) before closing the popup, preventing the main browser window from flashing.
  - **URL Bar Overlay (`⌘L`)**: Keeps the address hidden by default; press `⌘L` to open an Arc-style command bar to inspect, edit, or search (`Enter` navigates in the popup, `⌘+Enter` opens in the main browser window).
- **Persistent Popup Bounds**: Automatically remembers the last position and size you moved/resized a Little Chromium popup to.

---

## Setup

### 1. Build macOS `.app` Bundles & Register Native Host

Run the interactive setup script to choose a target browser (**Google Chrome** or **ego lite**), inspect its local profiles, and build apps only for the profiles you select:

```bash
./macos/sync-profiles.sh
```

Useful options:
```bash
# List detected profiles and installed apps across supported browsers
./macos/sync-profiles.sh --list

# Target Google Chrome or ego lite explicitly
./macos/sync-profiles.sh --browser chrome
./macos/sync-profiles.sh --browser ego-lite

# Non-interactively install specific profiles plus the single picker app
./macos/sync-profiles.sh --browser chrome --profiles "Work,Personal" --picker
./macos/sync-profiles.sh --browser ego-lite --profiles "Default" --picker

# Interactively remove installed apps (optionally filtered by --browser)
./macos/sync-profiles.sh --remove
```

### 2. Load the Browser Extension (Once per Profile)

In each Google Chrome or ego lite profile where you use Little Chromium:

1. Navigate to `chrome://extensions`
2. Enable **Developer mode** (top right)
3. Click **Load unpacked** and select the `extension/` directory in this repository
4. *(Optional)* Visit `chrome://extensions/shortcuts` to customize the **Open in main window** (default `⇧⌘O`) and **Close Little Chromium popup** shortcuts.

### 3. Connect as a macOS Browser

Each generated `Little Chrome.app`, `Little Chrome (<Profile>).app`, `Little Ego.app`, and `Little Ego (<Profile>).app` registers standard `http`/`https` and `public.html` handlers:
- Select it directly under **System Settings → Desktop & Dock → Default web browser**, or
- Target it from any macOS URL router or launcher.

---

## Tips & Troubleshooting

- **Open on the current Space without switching Desktops**: Right-click Google Chrome or ego lite in the Dock → **Options** → ensure **Assign To** is set to **None**.
- **After adding or renaming profiles**: Re-run `./macos/sync-profiles.sh --browser <chrome|ego-lite>` to refresh your `.app` bundles and `profiles.json`.
