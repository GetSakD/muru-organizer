#!/bin/bash
# Installs File Organizer, or updates it:
#   curl -fsSL https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.sh | bash
set -euo pipefail

# Everything is in a function so bash reads the whole script before running any of it.
main() {
  local url="https://github.com/GetSakD/muru-organizer/releases/latest/download/File-Organizer.zip"
  local id="com.murusak.fileorganizer"
  local app="$HOME/Applications/File Organizer.app"

  [ "$(uname -s)" = Darwin ] || { echo "File Organizer only runs on a Mac."; exit 1; }
  # sysctl, because uname says x86_64 in a Terminal that runs under Rosetta
  [ "$(sysctl -in hw.optional.arm64)" = 1 ] || { echo "File Organizer needs a Mac with an Apple chip (M1 or newer)."; exit 1; }
  [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 14 ] || { echo "File Organizer needs macOS 14 or newer."; exit 1; }

  echo "Downloading File Organizer..."
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fL --progress-bar "$url" -o "$tmp/app.zip"
  ditto -x -k "$tmp/app.zip" "$tmp"
  codesign --verify --deep --strict "$tmp/File Organizer.app"

  mkdir -p "$HOME/Applications"
  if [ -e "$app" ]; then
    if [ "$(defaults read "$app/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "$id" ]; then
      echo "Replacing the version you have. Your settings and undo history stay."
      pkill -x FileOrganizer 2>/dev/null && sleep 1 || true
      mv "$app" "$tmp/previous.app"
    else
      local kept="$HOME/Applications/File Organizer (other) $(date +%Y-%m-%d-%H%M%S).app"
      echo "You have a different app with the same name. It is kept as: $kept"
      mv "$app" "$kept"
    fi
  fi
  if ! mv "$tmp/File Organizer.app" "$app"; then
    [ -e "$tmp/previous.app" ] && mv "$tmp/previous.app" "$app"
    echo "Could not install into $HOME/Applications."; exit 1
  fi

  # the first version of this project was a Terminal tool that sorted files on its own; stop it so they don't both run
  local old="$HOME/Library/LaunchAgents/com.muru.organizer.plist"
  if [ -f "$old" ]; then
    launchctl bootout "gui/$(id -u)/com.muru.organizer" 2>/dev/null || true
    rm -f "$old"
    echo "Turned off the older Muru Organizer."
  fi

  open "$app"
  echo "Done. File Organizer is open. It's in the Applications folder inside your home folder."
  echo "The first time, it downloads its AI model (about 3 GB), so give it a few minutes."
}

main "$@" </dev/null
