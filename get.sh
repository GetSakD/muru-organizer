#!/bin/bash
# One-line installer:
#   curl -fsSL https://raw.githubusercontent.com/GetSakD/muru-organizer/main/get.sh | bash
set -euo pipefail

# Everything is in a function so bash reads the whole script before running any of it.
main() {
REPO="GetSakD/muru-organizer"
echo "==> Installing Muru Organizer"

[[ "$(uname)" == "Darwin" ]] || { echo "This app only runs on macOS."; exit 1; }

if ! xcode-select -p >/dev/null 2>&1; then
  echo "==> Apple's developer tools are needed. A window will pop up: click Install, then run this command again."
  xcode-select --install || true
  exit 1
fi

if ! command -v ollama >/dev/null 2>&1 && [[ ! -d /Applications/Ollama.app ]]; then
  if command -v brew >/dev/null 2>&1; then
    echo "==> Installing Ollama (free local AI)"
    brew install --cask ollama-app
  else
    echo "==> Ollama is needed. Download it from https://ollama.com/download, open it once, then run this command again."
    open "https://ollama.com/download"
    exit 1
  fi
fi
open -a Ollama 2>/dev/null || true
for i in {1..20}; do curl -s http://127.0.0.1:11434/api/tags >/dev/null && break; sleep 1; done
OLLAMA="$(command -v ollama || echo /Applications/Ollama.app/Contents/Resources/ollama)"
if ! curl -s http://127.0.0.1:11434/api/tags | grep -q '"name"'; then
  echo "==> Downloading the AI model (about 2 GB, one time)"
  "$OLLAMA" pull qwen2.5:3b
fi

TMP="$(mktemp -d)"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/main" | tar -xz -C "$TMP" --strip-components=1
bash "$TMP/install.sh"
rm -rf "$TMP"

echo
echo "==> Almost done. In the window that opens, turn on Full Disk Access for 'Muru Organizer'"
echo "    (click +, press Cmd+Shift+G, paste ~/Applications/Muru Organizer.app)."
open "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles" || true
echo
echo "Then preview what it would do:   ~/.local/bin/muru-organize run --dry-run"
echo "Type your own rules:            ~/.local/bin/muru-organize chat"
echo "Turn on automatic mode:         ~/.local/bin/muru-organize-auto on"
}

main "$@" </dev/null
