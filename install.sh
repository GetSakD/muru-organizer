#!/bin/bash
# Installs Muru Organizer. Usage:
#   ./install.sh              install the app (automatic mode stays off)
#   ./install.sh --auto-on    turn on automatic mode (whenever Downloads/Desktop change + every 15 min)
#   ./install.sh --auto-off   turn automatic mode off
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
SUPPORT="$HOME/Library/Application Support/Muru Organizer"
APP="$HOME/Applications/Muru Organizer.app"
AGENT="$HOME/Library/LaunchAgents/com.muru.organizer.plist"
LABEL="com.muru.organizer"

if [[ "${1:-}" == "--auto-off" ]]; then
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  rm -f "$AGENT"; echo "Automatic mode is off."; exit 0
fi

if [[ "${1:-}" == "--auto-on" ]]; then
  SUPPORT="$HOME/Library/Application Support/Muru Organizer"
  [[ -x "$APP/Contents/MacOS/MuruOrganizer" ]] || { echo "Install first: ./install.sh"; exit 1; }
  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$AGENT" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/MuruOrganizer</string><string>run</string><string>--auto</string></array>
  <key>StartInterval</key><integer>900</integer>
  <key>WatchPaths</key><array><string>$HOME/Downloads</string><string>$HOME/Desktop</string></array>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>RunAtLoad</key><true/>
  <key>LowPriorityIO</key><true/>
  <key>ProcessType</key><string>Background</string>
  <key>StandardOutPath</key><string>$SUPPORT/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$SUPPORT/launchd.err.log</string>
</dict></plist>
PL
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$AGENT"
  echo "Automatic mode is on."; exit 0
fi

mkdir -p "$SUPPORT" "$HOME/Applications"
cp "$SRC/organizer.py" "$SUPPORT/organizer.py"

# Python with pypdf (reads PDFs)
PY3="$(command -v python3)"
[[ -d "$SUPPORT/venv" ]] || "$PY3" -m venv "$SUPPORT/venv"
"$SUPPORT/venv/bin/pip" install -q --upgrade pypdf
PYREAL="$("$SUPPORT/venv/bin/python3" -c 'import os,sys;print(os.path.realpath(sys.executable))')"

# Apple's built-in text recognition, for screenshots
if [[ -f "$SRC/ocr.swift" ]]; then
  swiftc -O -o "$SUPPORT/muru-ocr" "$SRC/ocr.swift" || echo "Could not build the screenshot reader; continuing without it."
fi

# The .app bundle. Only rebuilt when it changed, because a rebuild makes macOS forget Full Disk Access.
STAMP="$(shasum -a 256 "$SRC/launcher.c" | cut -d' ' -f1)"
if [[ ! -x "$APP/Contents/MacOS/MuruOrganizer" || "$(cat "$SUPPORT/launcher.sha" 2>/dev/null)" != "$STAMP" ]]; then
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.muru.organizer</string>
  <key>CFBundleName</key><string>Muru Organizer</string>
  <key>CFBundleExecutable</key><string>MuruOrganizer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PL
clang -O2 -o "$APP/Contents/MacOS/MuruOrganizer" "$SRC/launcher.c" \
  -DPY="\"$SUPPORT/venv/bin/python3\"" -DSCRIPT="\"$SUPPORT/organizer.py\""
codesign --force --deep -s - "$APP"
echo "$STAMP" > "$SUPPORT/launcher.sha"
fi

# command line shortcut
mkdir -p "$HOME/.local/bin"
ln -sf "$APP/Contents/MacOS/MuruOrganizer" "$HOME/.local/bin/muru-organize"
cp "$SRC/install.sh" "$SUPPORT/install.sh"
cat > "$HOME/.local/bin/muru-organize-auto" <<SH
#!/bin/bash
case "\${1:-}" in on) bash "$SUPPORT/install.sh" --auto-on ;; off) bash "$SUPPORT/install.sh" --auto-off ;; *) echo "usage: muru-organize-auto on|off" ;; esac
SH
chmod +x "$HOME/.local/bin/muru-organize-auto"

# if automatic mode was already on, restart it with the new settings
if [[ -f "$AGENT" ]]; then bash "$SUPPORT/install.sh" --auto-on; fi

echo "Installed: $APP"
echo "Python used: $PYREAL"
