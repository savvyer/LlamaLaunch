#!/bin/sh
# Builds LlamaLaunch.app into build/. With "install", also copies it to ~/Applications.
set -eu
cd "$(dirname "$0")"

app=build/LlamaLaunch.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -swift-version 6 Sources/main.swift -o "$app/Contents/MacOS/LlamaLaunch"
cp Info.plist "$app/Contents/Info.plist"
cp server.ini.example Resources/llama.svg "$app/Contents/Resources/"
swift make-icon.swift Resources/llama.svg build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
echo "built $app"

if [ "${1:-}" = install ]; then
  mkdir -p "$HOME/Applications"
  # Quit a running copy, or "open" would only bring the old version forward.
  # Its server stops with it and starts again with the new one.
  running=
  copy="^$HOME/Applications/LlamaLaunch.app/Contents/MacOS/"
  if pkill -f "$copy"; then
    running=1
    while pgrep -f "$copy" >/dev/null; do sleep 0.2; done
  fi
  rm -rf "$HOME/Applications/LlamaLaunch.app"
  cp -R "$app" "$HOME/Applications/"
  echo "installed ~/Applications/LlamaLaunch.app"
  if [ -n "$running" ]; then
    open "$HOME/Applications/LlamaLaunch.app"
  fi
fi
