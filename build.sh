#!/usr/bin/env bash
# Compila o Luka, instala o motor de vozes Microsoft e monta build/Luka.app. Uso: ./build.sh [--open]
set -euo pipefail
cd "$(dirname "$0")"

# Motor de vozes neurais (edge-tts) em venv próprio — precisa de internet na 1ª vez / para atualizar
SUPPORT="$HOME/Library/Application Support/Luka"
if [ ! -x "$SUPPORT/venv/bin/python" ]; then
  mkdir -p "$SUPPORT"
  python3 -m venv "$SUPPORT/venv"
fi
"$SUPPORT/venv/bin/pip" install -q -U edge-tts || echo "AVISO: não foi possível instalar/atualizar edge-tts"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP="build.noindex/Luka.app"   # .noindex: o Spotlight não lista cópia duplicada

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Luka" "$APP/Contents/MacOS/Luka"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Helper/luka_tts.py "$APP/Contents/Resources/luka_tts.py"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "OK: $(pwd)/$APP"
if [ "${1:-}" = "--open" ]; then open "$APP"; fi
