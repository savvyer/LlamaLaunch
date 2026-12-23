#!/bin/sh
# Checks config parsing and start/stop against a stand-in server, so a real
# llama-server is left alone.
set -eu
cd "$(dirname "$0")"
./build.sh >/dev/null

tmp=$(mktemp -d)
trap 'pkill -f "$tmp/llama-fake" 2>/dev/null || true; rm -rf "$tmp"' EXIT
cat >"$tmp/fake.swift" <<'SWIFT'
import Foundation
print(ProcessInfo.processInfo.environment["FAKE_DIR"] ?? "unset")
fflush(stdout)
sleep(60)
SWIFT
swiftc "$tmp/fake.swift" -o "$tmp/llama-fake"
printf '# comment\nbinary = %s\nport = 1234\nmodels-preset = ~/x.ini\nurl = http://x//y/\n=\nempty =\nenv.FAKE_DIR = ~/d\nspec-default\n' \
  "$tmp/llama-fake" >"$tmp/server.ini"

export LLAMALAUNCH_CONFIG="$tmp/server.ini" LLAMALAUNCH_LOG="$tmp/server.log"
bin=build/LlamaLaunch.app/Contents/MacOS/LlamaLaunch

check() {
  if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got '$2', want '$3'"; exit 1; fi
}

check command "$("$bin" --print-command | tr '\n' ' ')" \
  "$tmp/llama-fake --port 1234 --models-preset $HOME/x.ini --url http://x//y/ --spec-default "
check "stopped at first" "$("$bin" --status)" stopped
"$bin" --start
sleep 1
check "running after start" "$("$bin" --status)" running
check "environment variable" "$(cat "$tmp/server.log")" "$HOME/d"
"$bin" --stop
sleep 1
check "stopped after stop" "$("$bin" --status)" stopped

# A name full of regex characters, and a server that dies at once.
printf 'binary = /usr/bin/false\n' >"$tmp/server.ini"
check "failed start is reported" "$("$bin" --start 2>/dev/null && echo 0 || echo $?)" 1
cp "$tmp/llama-fake" "$tmp/llama-fake++"
printf 'binary = %s\n' "$tmp/llama-fake++" >"$tmp/server.ini"
"$bin" --start
check "odd name runs" "$("$bin" --status)" running
"$bin" --stop
sleep 1
check "odd name stops" "$("$bin" --status)" stopped
