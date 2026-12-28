#!/bin/sh
# Checks config parsing and that the server starts and stops with the app, against
# a stand-in server, so a real llama-server is left alone.
set -eu
cd "$(dirname "$0")"
./build.sh >/dev/null

tmp=$(mktemp -d)
app_pid=
trap 'kill $app_pid 2>/dev/null || true; pkill -f "$tmp/llama-fake" 2>/dev/null || true; rm -rf "$tmp"' EXIT
cat >"$tmp/fake.swift" <<'SWIFT'
import Foundation
print(ProcessInfo.processInfo.environment["FAKE_DIR"] ?? "unset")
print(ProcessInfo.processInfo.environment["LLAMA_API_KEY"] ?? "unset")
print(ProcessInfo.processInfo.environment["SPLASH_API_KEY"] ?? "unset")
fflush(stdout)
// Listens on --port, as a server left behind would.
if let i = CommandLine.arguments.firstIndex(of: "--port"),
   let port = UInt16(CommandLine.arguments[i + 1]) {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    listen(fd, 1)
}
sleep(60)
SWIFT
swiftc "$tmp/fake.swift" -o "$tmp/llama-fake"
printf '# comment\nbinary = %s\nport = 47213\nmodels-preset = ~/x.ini\nurl = http://x//y/\n=\nempty =\nenv.FAKE_DIR = ~/d\napi-key = secret\nspec-default\n' \
  "$tmp/llama-fake" >"$tmp/server.ini"

export LLAMALAUNCH_CONFIG="$tmp/server.ini" LLAMALAUNCH_LOG="$tmp/server.log"
bin=build/LlamaLaunch.app/Contents/MacOS/LlamaLaunch

check() {
  if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got '$2', want '$3'"; exit 1; fi
}

check command "$("$bin" --print-command | tr '\n' ' ')" \
  "$tmp/llama-fake --port 47213 --models-preset $HOME/x.ini --url http://x//y/ --spec-default "
# The pids of running stand-in servers.
servers() { pgrep -f "^$tmp/llama-fake" | tr '\n' ' '; }
open_app() { "$bin" 2>/dev/null & app_pid=$!; sleep 3; }
close_app() { kill "$app_pid"; wait "$app_pid" || true; app_pid=; }

open_app
first=$(servers)
check "server starts with the app" "$(echo $first | wc -w | tr -d ' ')" 1
check "environment variables" "$(cat "$tmp/server.log" | tr '\n' ' ')" "$HOME/d secret unset "
"$bin" 2>/dev/null & second=$!
sleep 3
check "a second app quits" "$(kill -0 $second 2>/dev/null && echo running || echo quit)" quit
check "and leaves the server alone" "$(servers)" "$first"
close_app
check "server stops with the app" "$(servers)" ""

open_app
first=$(servers)
kill -9 "$app_pid"; wait "$app_pid" 2>/dev/null || true
check "server survives a crash" "$(servers)" "$first"
open_app
check "leftover server is replaced" "$(servers | wc -w | tr -d ' ')" 1
check "by a new one" "$([ "$(servers)" != "$first" ] && echo new)" new
close_app

# Splash: its own settings and port, and only the selected model's lines.
printf 'engine = splash\nbinary = %s\nport = 47213\n' "$tmp/llama-fake" >"$tmp/server.ini"
printf 'binary = %s\nport = 47214\napi-key = other\n%s\n[one]\nmodel = a/b:Q4\n[two/b:Q4 x]\nmodel-dir = ~/m.gguf\nlanguage-only\n' \
  "$tmp/llama-fake" "selected = two/b:Q4 x" >"$tmp/splash.ini"
check "selected Splash model" "$("$bin" --print-command | tr '\n' ' ')" \
  "$tmp/llama-fake serve --port 47214 --model-dir $HOME/m.gguf --language-only --model splash/two-b-Q4-x "
open_app
check "only Splash runs" "$(servers | wc -w | tr -d ' ') $(pgrep -f "^$tmp/llama-fake serve" | wc -l | tr -d ' ')" "1 1"
check "with its own key" "$(tr '\n' ' ' <"$tmp/server.log")" "unset unset other "
close_app
sed -i '' /selected/d "$tmp/splash.ini"
check "first Splash model by default" "$("$bin" --print-command | grep -A1 -x -- --model | tail -1)" a/b:Q4
sed -i '' /binary/d "$tmp/splash.ini"
usage=$(IFS='
'; PYTHONDONTWRITEBYTECODE=1 $("$bin" --print-command | sed '/^serve$/q') --help | head -1)
check "Splash inside the app runs" "$(echo "$usage" | cut -c1-19)" "usage: splash serve"

# The app shows an alert for this one, and must still quit while it is open.
printf 'binary = /usr/bin/false\nport = 47213\n' >"$tmp/server.ini"
open_app
sleep 3
kill "$app_pid"
sleep 2
check "quits with an error showing" "$(kill -0 $app_pid 2>/dev/null && echo running || echo quit)" quit
