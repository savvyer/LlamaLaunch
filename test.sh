#!/bin/sh
# Checks config parsing and start/stop against a stand-in server, so a real
# llama-server is left alone.
set -eu
cd "$(dirname "$0")"
./build.sh >/dev/null

tmp=$(mktemp -d)
trap 'pkill -x llama-fake 2>/dev/null || true; rm -rf "$tmp"' EXIT
printf 'import Foundation\nsleep(60)\n' >"$tmp/fake.swift"
swiftc "$tmp/fake.swift" -o "$tmp/llama-fake"
printf '# comment\nbinary = %s\nport = 1234\nmodels-preset = ~/x.ini\nspec-default\n' \
  "$tmp/llama-fake" >"$tmp/server.ini"

export LLAMALAUNCH_CONFIG="$tmp/server.ini" LLAMALAUNCH_LOG="$tmp/server.log"
bin=build/LlamaLaunch.app/Contents/MacOS/LlamaLaunch

check() {
  if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got '$2', want '$3'"; exit 1; fi
}

check command "$("$bin" --print-command | tr '\n' ' ')" \
  "$tmp/llama-fake --port 1234 --models-preset $HOME/x.ini --spec-default "
check "stopped at first" "$("$bin" --status)" stopped
"$bin" --start
sleep 1
check "running after start" "$("$bin" --status)" running
"$bin" --stop
sleep 1
check "stopped after stop" "$("$bin" --status)" stopped
