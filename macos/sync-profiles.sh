#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

LAUNCHER_SRC="$SCRIPT_DIR/Launcher/main.swift"
PLIST_TEMPLATE="$SCRIPT_DIR/Launcher/Info.plist.template"
ICON_SRC="$SCRIPT_DIR/Assets/generate-icon.swift"
NATIVE_HOST_SRC="$SCRIPT_DIR/NativeHost/main.swift"
CHROMIUM_IPC_SRC="$SCRIPT_DIR/Shared/ChromiumIPC.swift"
BROWSER_TARGET_SRC="$SCRIPT_DIR/Shared/BrowserTarget.swift"

APP_DIR="/Applications"
NATIVE_MANIFEST_NAME="dev.sno0ow.little_chromium"
EXTENSION_ID="bpgkgbfbkkagdbkhmjnhjlmbmkllddne"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

BROWSER_ARG=""
MODE_LIST=false
MODE_REMOVE=false
INSTALL_PICKER="ask"
PROFILES_ARG=""
SKIP_NATIVE_HOST=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --browser <chrome|ego-lite> Target browser (default: prompt interactively, or chrome with --profiles)
  --list                      List detected browser profiles and installed Little Chromium apps
  --profiles "Work,Personal"  Non-interactively build only the specified profiles (by name or directory)
  --picker                    Also install the single profile-picker app (Little Chrome.app / Little Ego.app)
  --no-picker                 Skip installing the single profile-picker app
  --app-dir <path>            Override .app install directory (default: /Applications)
  --remove                    Interactively remove installed Little Chromium apps
  --skip-native-host          Skip registering the Native Messaging Host
  -h, --help                  Show this help message
EOF
}

normalize_browser() {
  local raw
  raw="$(printf "%s" "$1" | tr '[:upper:]' '[:lower:]')"
  case "$raw" in
    chrome|google-chrome|google_chrome)
      echo "chrome"
      ;;
    ego-lite|ego_lite|egolite|ego)
      echo "ego-lite"
      ;;
    *)
      echo ""
      ;;
  esac
}

configure_browser() {
  local browser="$1"
  TARGET_BROWSER="$browser"
  case "$browser" in
    chrome)
      BROWSER_DISPLAY_NAME="Google Chrome"
      APP_BASE_NAME="Little Chrome"
      ICON_THEME="chrome"
      BUNDLE_PREFIX="dev.sno0ow.little-chromium.chrome"
      BROWSER_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
      BROWSER_LOCAL_STATE="$HOME/Library/Application Support/Google/Chrome/Local State"
      SUPPORT_SUBDIR="LittleChromium/chrome"
      NATIVE_MANIFEST_DIR="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
      ;;
    ego-lite)
      BROWSER_DISPLAY_NAME="ego lite"
      APP_BASE_NAME="Little Ego"
      ICON_THEME="ego-lite"
      BUNDLE_PREFIX="dev.sno0ow.little-chromium.ego-lite"
      BROWSER_PATH="/Applications/ego lite.app/Contents/MacOS/ego lite"
      BROWSER_LOCAL_STATE="$HOME/Library/Application Support/Citro Labs/ego lite/Local State"
      SUPPORT_SUBDIR="LittleChromium/ego-lite"
      NATIVE_MANIFEST_DIR="$HOME/Library/Application Support/Citro Labs/ego lite/NativeMessagingHosts"
      ;;
    *)
      echo "Error: Unsupported browser: $browser (expected chrome or ego-lite)" >&2
      exit 1
      ;;
  esac
  CONFIG_DIR="$HOME/Library/Application Support/$SUPPORT_SUBDIR"
  CONFIG_FILE="$CONFIG_DIR/profiles.json"
  NATIVE_HOST_WRAPPER="$CONFIG_DIR/native-host"
  NATIVE_MANIFEST_FILE="$NATIVE_MANIFEST_DIR/$NATIVE_MANIFEST_NAME.json"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --browser)
      BROWSER_ARG="${2:-}"
      shift 2
      ;;
    --browser=*)
      BROWSER_ARG="${1#--browser=}"
      shift
      ;;
    --list)
      MODE_LIST=true
      shift
      ;;
    --remove)
      MODE_REMOVE=true
      shift
      ;;
    --profiles)
      PROFILES_ARG="${2:-}"
      shift 2
      ;;
    --picker)
      INSTALL_PICKER="yes"
      shift
      ;;
    --no-picker)
      INSTALL_PICKER="no"
      shift
      ;;
    --app-dir)
      APP_DIR="${2:-/Applications}"
      shift 2
      ;;
    --skip-native-host)
      SKIP_NATIVE_HOST=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

PYTHON_BIN="$(command -v python3)"
if [[ -z "$PYTHON_BIN" ]]; then
  echo "Error: python3 not found." >&2
  exit 1
fi

NORMALIZED_BROWSER=""
if [[ -n "$BROWSER_ARG" ]]; then
  NORMALIZED_BROWSER="$(normalize_browser "$BROWSER_ARG")"
  if [[ -z "$NORMALIZED_BROWSER" ]]; then
    echo "Error: Unsupported --browser value: $BROWSER_ARG (expected: chrome or ego-lite)" >&2
    exit 1
  fi
fi

sanitize_app_profile_name() {
  printf "%s" "$1" | sed -E 's/[\/:]+/-/g; s/^[[:space:]]+|[[:space:]]+$//g'
}

slugify() {
  "$PYTHON_BIN" - "$1" <<'PY'
import re, sys, hashlib
s = sys.argv[1].lower()
slug = re.sub(r'[^a-z0-9]+', '-', s).strip('-')
if not slug:
    slug = hashlib.sha1(s.encode('utf-8')).hexdigest()[:8]
print(slug)
PY
}

load_profiles_for_current_browser() {
  PROFILE_DIRS=()
  PROFILE_NAMES=()
  PROFILE_EMAILS=()

  while IFS=$'\t' read -r p_dir p_name p_email; do
    [[ -z "$p_dir" ]] && continue
    PROFILE_DIRS+=("$p_dir")
    PROFILE_NAMES+=("$p_name")
    PROFILE_EMAILS+=("$p_email")
  done < <("$PYTHON_BIN" - "$BROWSER_LOCAL_STATE" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path, encoding="utf-8"))
cache = data.get("profile", {}).get("info_cache", {})
excluded_dirs = {"Ego Auth", "Guest Profile", "System Profile"}
items = []
for directory, meta in cache.items():
    if directory in excluded_dirs:
        continue
    if isinstance(meta, dict) and meta.get("is_omitted_from_profile_list") is True:
        continue
    name = (meta.get("name") or directory).replace("\t", " ").strip() or directory
    email = (meta.get("user_name") or "").replace("\t", " ").strip()
    items.append((directory, name, email))
items.sort(key=lambda x: (0 if x[0] == "Default" else 1, x[1].lower()))
for d, n, e in items:
    print(f"{d}\t{n}\t{e}")
PY
  )
}

print_profiles_table() {
  echo ""
  echo "Detected $BROWSER_DISPLAY_NAME profiles ($APP_BASE_NAME):"
  for i in "${!PROFILE_DIRS[@]}"; do
    local safe_name app_path status email_str
    safe_name="$(sanitize_app_profile_name "${PROFILE_NAMES[$i]}")"
    app_path="$APP_DIR/$APP_BASE_NAME ($safe_name).app"
    if [[ -d "$app_path" ]]; then
      status=" [installed]"
    else
      status=""
    fi
    if [[ -n "${PROFILE_EMAILS[$i]}" ]]; then
      email_str=" - ${PROFILE_EMAILS[$i]}"
    else
      email_str=""
    fi
    printf "  [%d] %s (%s)%s%s\n" "$((i + 1))" "${PROFILE_NAMES[$i]}" "${PROFILE_DIRS[$i]}" "$email_str" "$status"
  done
  if [[ -d "$APP_DIR/$APP_BASE_NAME.app" ]]; then
    echo ""
    echo "  Profile picker app: $APP_BASE_NAME.app [installed]"
  fi
  echo ""
}

# Handle --remove mode
if [[ "$MODE_REMOVE" == true ]]; then
  installed_apps=()
  if [[ -n "$NORMALIZED_BROWSER" ]]; then
    configure_browser "$NORMALIZED_BROWSER"
    while IFS= read -r app; do
      [[ -n "$app" ]] && installed_apps+=("$app")
    done < <(find "$APP_DIR" -maxdepth 1 -name "$APP_BASE_NAME*.app" -type d 2>/dev/null | sort)
  else
    while IFS= read -r app; do
      [[ -n "$app" ]] && installed_apps+=("$app")
    done < <(find "$APP_DIR" -maxdepth 1 \( -name "Little Chrome*.app" -o -name "Little Ego*.app" \) -type d 2>/dev/null | sort)
  fi

  if [[ ${#installed_apps[@]} -eq 0 ]]; then
    echo "No Little Chromium apps found in $APP_DIR."
    exit 0
  fi

  echo ""
  echo "Installed Little Chromium apps ($APP_DIR):"
  for i in "${!installed_apps[@]}"; do
    printf "  [%d] %s\n" "$((i + 1))" "$(basename "${installed_apps[$i]}")"
  done
  echo ""
  read -r -p "Enter app numbers to remove (e.g. 1,2 / all / q to cancel): " remove_input
  if [[ -z "$remove_input" || "$remove_input" == "q" || "$remove_input" == "Q" ]]; then
    echo "Cancelled."
    exit 0
  fi

  to_remove=()
  if [[ "$remove_input" == "all" || "$remove_input" == "ALL" ]]; then
    to_remove=("${installed_apps[@]}")
  else
    cleaned="${remove_input//,/ }"
    for tok in $cleaned; do
      if [[ "$tok" =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#installed_apps[@]} )); then
        to_remove+=("${installed_apps[$((tok - 1))]}")
      fi
    done
  fi

  for app in "${to_remove[@]}"; do
    rm -rf "$app"
    echo "Removed: $app"
  done
  exit 0
fi

# Handle --list mode
if [[ "$MODE_LIST" == true ]]; then
  if [[ -n "$NORMALIZED_BROWSER" ]]; then
    configure_browser "$NORMALIZED_BROWSER"
    if [[ ! -f "$BROWSER_LOCAL_STATE" ]]; then
      echo "Error: $BROWSER_DISPLAY_NAME Local State file not found: $BROWSER_LOCAL_STATE" >&2
      exit 1
    fi
    load_profiles_for_current_browser
    print_profiles_table
    exit 0
  fi

  found_any=false
  for candidate in chrome ego-lite; do
    configure_browser "$candidate"
    if [[ -f "$BROWSER_LOCAL_STATE" ]]; then
      found_any=true
      load_profiles_for_current_browser
      print_profiles_table
    fi
  done

  if [[ "$found_any" == false ]]; then
    echo "Error: No supported browser Local State files found (Google Chrome or ego lite)." >&2
    exit 1
  fi
  exit 0
fi

# Determine target browser for installation
if [[ -n "$NORMALIZED_BROWSER" ]]; then
  configure_browser "$NORMALIZED_BROWSER"
elif [[ -n "$PROFILES_ARG" ]]; then
  # Preserve non-interactive default for existing callers
  configure_browser "chrome"
else
  available_browsers=()
  available_labels=()
  for candidate in chrome ego-lite; do
    configure_browser "$candidate"
    if [[ -f "$BROWSER_LOCAL_STATE" ]]; then
      available_browsers+=("$candidate")
      available_labels+=("$BROWSER_DISPLAY_NAME ($APP_BASE_NAME)")
    fi
  done

  if [[ ${#available_browsers[@]} -eq 0 ]]; then
    echo "Error: Neither Google Chrome nor ego lite Local State was found." >&2
    echo "Please launch your browser at least once and try again." >&2
    exit 1
  elif [[ ${#available_browsers[@]} -eq 1 ]]; then
    configure_browser "${available_browsers[0]}"
  else
    echo ""
    echo "Detected Chromium browsers:"
    for i in "${!available_browsers[@]}"; do
      printf "  [%d] %s\n" "$((i + 1))" "${available_labels[$i]}"
    done
    echo ""
    read -r -p "Select target browser [1-${#available_browsers[@]}] (or q to cancel): " browser_choice
    if [[ -z "$browser_choice" || "$browser_choice" == "q" || "$browser_choice" == "Q" ]]; then
      echo "Cancelled."
      exit 0
    fi
    if [[ "$browser_choice" =~ ^[0-9]+$ ]] && (( browser_choice >= 1 && browser_choice <= ${#available_browsers[@]} )); then
      configure_browser "${available_browsers[$((browser_choice - 1))]}"
    else
      echo "Error: Invalid browser selection: $browser_choice" >&2
      exit 1
    fi
  fi
fi

# Verify browser Local State exists
if [[ ! -f "$BROWSER_LOCAL_STATE" ]]; then
  echo "Error: Browser Local State file not found: $BROWSER_LOCAL_STATE" >&2
  echo "Please launch $BROWSER_DISPLAY_NAME at least once and try again." >&2
  exit 1
fi

load_profiles_for_current_browser

if [[ ${#PROFILE_DIRS[@]} -eq 0 ]]; then
  echo "Error: No $BROWSER_DISPLAY_NAME profiles found." >&2
  exit 1
fi

# Determine selected profile indices
SELECTED_INDICES=()

if [[ -n "$PROFILES_ARG" ]]; then
  IFS=',' read -r -a requested <<< "$PROFILES_ARG"
  for req in "${requested[@]}"; do
    req_trimmed="$(printf "%s" "$req" | sed -E 's/^[[:space:]]+|[[:space:]]+$//g')"
    [[ -z "$req_trimmed" ]] && continue
    matched=false
    for i in "${!PROFILE_DIRS[@]}"; do
      if [[ "${PROFILE_NAMES[$i]}" == "$req_trimmed" || "${PROFILE_DIRS[$i]}" == "$req_trimmed" ]]; then
        SELECTED_INDICES+=("$i")
        matched=true
        break
      fi
    done
    if [[ "$matched" == false ]]; then
      echo "Warning: No matching profile found for: $req_trimmed" >&2
    fi
  done
  if [[ ${#SELECTED_INDICES[@]} -eq 0 ]]; then
    echo "Error: None of the requested profiles matched." >&2
    exit 1
  fi
  if [[ "$INSTALL_PICKER" == "ask" ]]; then
    INSTALL_PICKER="yes"
  fi
else
  print_profiles_table
  read -r -p "Select profile numbers to build (e.g. 1,2 / all / q to cancel): " selection
  if [[ -z "$selection" || "$selection" == "q" || "$selection" == "Q" ]]; then
    echo "Cancelled."
    exit 0
  fi

  if [[ "$selection" == "all" || "$selection" == "ALL" ]]; then
    for i in "${!PROFILE_DIRS[@]}"; do
      SELECTED_INDICES+=("$i")
    done
  else
    cleaned="${selection//,/ }"
    seen_list=" "
    for tok in $cleaned; do
      if [[ "$tok" =~ ^[0-9]+$ ]] && (( tok >= 1 && tok <= ${#PROFILE_DIRS[@]} )); then
        idx=$((tok - 1))
        if [[ "$seen_list" != *" $idx "* ]]; then
          SELECTED_INDICES+=("$idx")
          seen_list="${seen_list}${idx} "
        fi
      else
        echo "Warning: Ignoring invalid selection: $tok" >&2
      fi
    done
  fi

  if [[ ${#SELECTED_INDICES[@]} -eq 0 ]]; then
    echo "Error: No valid profiles selected." >&2
    exit 1
  fi

  if [[ "$INSTALL_PICKER" == "ask" ]]; then
    read -r -p "Also install the single profile-picker app ($APP_BASE_NAME.app)? [Y/n]: " picker_ans
    if [[ "$picker_ans" == "n" || "$picker_ans" == "N" ]]; then
      INSTALL_PICKER="no"
    else
      INSTALL_PICKER="yes"
    fi
  fi
fi

# Compile Swift launcher & icon generator once into temp dir
BUILD_TMP="$(mktemp -d /tmp/little-chromium-build.XXXXXX)"
trap 'rm -rf "$BUILD_TMP"' EXIT

MODULE_CACHE="/tmp/little-chromium-swift-module-cache"
mkdir -p "$MODULE_CACHE"

echo "1/4. Compiling macOS launcher and icon generator for $BROWSER_DISPLAY_NAME..."
swiftc -module-cache-path "$MODULE_CACHE" -O -framework AppKit "$LAUNCHER_SRC" "$BROWSER_TARGET_SRC" "$CHROMIUM_IPC_SRC" -o "$BUILD_TMP/LittleChromium"
swiftc -module-cache-path "$MODULE_CACHE" -O -framework AppKit "$ICON_SRC" -o "$BUILD_TMP/generate-icon"

# Helper to build a single .app bundle
build_app_bundle() {
  local app_name="$1"
  local bundle_id="$2"
  local mode="$3"
  local profile_dir="$4"
  local profile_name="$5"
  local badge="$6"
  local color_index="$7"

  local target_app="$APP_DIR/$app_name.app"
  local staging_app="$BUILD_TMP/$app_name.app"

  mkdir -p "$staging_app/Contents/MacOS" "$staging_app/Contents/Resources"
  cp "$BUILD_TMP/LittleChromium" "$staging_app/Contents/MacOS/LittleChromium"
  chmod +x "$staging_app/Contents/MacOS/LittleChromium"

  if [[ -n "$badge" ]]; then
    "$BUILD_TMP/generate-icon" --icns "$staging_app/Contents/Resources/AppIcon.icns" --theme "$ICON_THEME" --badge "$badge" --color-index "$color_index"
  else
    "$BUILD_TMP/generate-icon" --icns "$staging_app/Contents/Resources/AppIcon.icns" --theme "$ICON_THEME"
  fi

  "$PYTHON_BIN" - "$PLIST_TEMPLATE" "$staging_app/Contents/Info.plist" "$app_name" "$bundle_id" "$TARGET_BROWSER" "$BROWSER_PATH" "$SUPPORT_SUBDIR" "$mode" "$profile_dir" "$profile_name" <<'PY'
import html, sys
(
    template_path,
    out_path,
    display_name,
    bundle_id,
    browser_id,
    browser_path,
    support_dir,
    mode,
    profile_dir,
    profile_name,
) = sys.argv[1:]
text = open(template_path, encoding="utf-8").read()
replacements = {
    "__DISPLAY_NAME__": html.escape(display_name),
    "__BUNDLE_ID__": html.escape(bundle_id),
    "__BROWSER__": html.escape(browser_id),
    "__BROWSER_PATH__": html.escape(browser_path),
    "__SUPPORT_DIR__": html.escape(support_dir),
    "__MODE__": html.escape(mode),
    "__PROFILE_DIRECTORY__": html.escape(profile_dir),
    "__PROFILE_NAME__": html.escape(profile_name),
}
for k, v in replacements.items():
    text = text.replace(k, v)
with open(out_path, "w", encoding="utf-8") as f:
    f.write(text)
PY

  codesign --force --deep --sign - "$staging_app" >/dev/null 2>&1

  mkdir -p "$APP_DIR"
  rm -rf "$target_app"
  mv "$staging_app" "$target_app"
  pkill -f "$target_app/Contents/MacOS/LittleChromium" >/dev/null 2>&1 || true

  if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$target_app" >/dev/null 2>&1 || true
  fi
}

echo "2/4. Saving profile configuration ($CONFIG_FILE)..."
mkdir -p "$CONFIG_DIR"

# Preserve legacy Chrome saved bounds when migrating from root LittleChromium/ to LittleChromium/chrome/
LEGACY_BOUNDS="$HOME/Library/Application Support/LittleChromium/last-bounds.json"
if [[ "$TARGET_BROWSER" == "chrome" && -f "$LEGACY_BOUNDS" && ! -f "$CONFIG_DIR/last-bounds.json" ]]; then
  cp "$LEGACY_BOUNDS" "$CONFIG_DIR/last-bounds.json"
fi

SELECTED_JSON_ARGS=()
for idx in "${SELECTED_INDICES[@]}"; do
  SELECTED_JSON_ARGS+=("${PROFILE_DIRS[$idx]}" "${PROFILE_NAMES[$idx]}" "${PROFILE_EMAILS[$idx]}")
done

"$PYTHON_BIN" - "$CONFIG_FILE" "$BROWSER_PATH" "${SELECTED_JSON_ARGS[@]}" <<'PY'
import json, sys
out_path = sys.argv[1]
browser_path = sys.argv[2]
rest = sys.argv[3:]
profiles = []
for i in range(0, len(rest), 3):
    d, n, e = rest[i], rest[i + 1], rest[i + 2]
    profiles.append({
        "directory": d,
        "name": n,
        "email": e if e else None,
    })
payload = {
    "browserPath": browser_path,
    "profiles": profiles,
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(payload, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY

echo "3/4. Building and installing .app bundles ($APP_DIR)..."
INSTALLED_LIST=()

color_idx=0
for idx in "${SELECTED_INDICES[@]}"; do
  p_dir="${PROFILE_DIRS[$idx]}"
  p_name="${PROFILE_NAMES[$idx]}"
  safe_name="$(sanitize_app_profile_name "$p_name")"
  slug="$(slugify "$p_dir")"
  app_title="$APP_BASE_NAME ($safe_name)"
  bundle_id="$BUNDLE_PREFIX.profile.$slug"

  build_app_bundle "$app_title" "$bundle_id" "direct" "$p_dir" "$p_name" "$p_name" "$color_idx"
  INSTALLED_LIST+=("$APP_DIR/$app_title.app")
  color_idx=$((color_idx + 1))
done

if [[ "$INSTALL_PICKER" == "yes" ]]; then
  build_app_bundle "$APP_BASE_NAME" "$BUNDLE_PREFIX.picker" "picker" "" "" "" 0
  INSTALLED_LIST+=("$APP_DIR/$APP_BASE_NAME.app")
fi

# Register Native Messaging Host (compiled native Swift binary for instant response)
if [[ "$SKIP_NATIVE_HOST" == false ]]; then
  echo "4/4. Compiling and registering Native Messaging Host ($BROWSER_DISPLAY_NAME)..."
  swiftc -module-cache-path "$MODULE_CACHE" -O -framework AppKit "$NATIVE_HOST_SRC" "$BROWSER_TARGET_SRC" "$CHROMIUM_IPC_SRC" -o "$BUILD_TMP/native-host"
  codesign --force --sign - "$BUILD_TMP/native-host" >/dev/null 2>&1
  mv "$BUILD_TMP/native-host" "$NATIVE_HOST_WRAPPER"
  chmod +x "$NATIVE_HOST_WRAPPER"

  mkdir -p "$NATIVE_MANIFEST_DIR"
  "$PYTHON_BIN" - "$NATIVE_MANIFEST_FILE" "$NATIVE_MANIFEST_NAME" "$NATIVE_HOST_WRAPPER" "$EXTENSION_ID" "$BROWSER_DISPLAY_NAME" <<'PY'
import json, sys
out_path, name, host_path, ext_id, browser_name = sys.argv[1:]
manifest = {
    "name": name,
    "description": f"Little Chromium Native Messaging Host ({browser_name})",
    "path": host_path,
    "type": "stdio",
    "allowed_origins": [f"chrome-extension://{ext_id}/"],
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(manifest, f, ensure_ascii=False, indent=2)
    f.write("\n")
PY
else
  echo "4/4. Skipping Native Messaging Host registration."
fi

echo ""
echo "Installation complete! ($BROWSER_DISPLAY_NAME)"
for item in "${INSTALLED_LIST[@]}"; do
  echo "  - $item"
done
echo ""
echo "Next steps:"
echo "  1. Open chrome://extensions (enable Developer mode) in each $BROWSER_DISPLAY_NAME profile you use and load:"
echo "     $REPO_ROOT/extension"
echo "  2. Select your installed Little Chromium app (e.g. $APP_BASE_NAME.app) in macOS System Settings -> Default web browser or in your preferred URL router."
