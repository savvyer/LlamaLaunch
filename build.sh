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
codesign --force --sign - "$app"
echo "built $app"

if [ "${1:-}" = install ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/LlamaLaunch.app"
  cp -R "$app" "$HOME/Applications/"
  echo "installed ~/Applications/LlamaLaunch.app"
fi
