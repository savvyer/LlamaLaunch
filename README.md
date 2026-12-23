# LlamaLaunch

A small macOS menu bar app that starts and stops [llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server` and shows whether it is running.

- Menu bar icon at full strength: running. Dimmed: stopped.
- Menu: Start / Stop, Edit Server Settings, Edit Model Presets, Open Log, Quit.
- Quitting the app leaves the server running.
- It detects any `llama-server` process, however it was started, and Stop stops all of them.

## Requirements

- macOS 14 or later
- Swift compiler (`xcode-select --install`)
- llama.cpp (`brew install llama.cpp`)

## Install

```sh
./build.sh install
open ~/Applications/LlamaLaunch.app
```

To start it at login, add it under System Settings → General → Login Items.

## Configure

Both files live in `~/.config/llama/`:

| File | What it holds |
|---|---|
| `server.ini` | `llama-server` options. Created from [server.ini.example](server.ini.example) on first run. |
| `models.user.ini` | Your model presets. Created empty on first run; you fill it in. |

In `server.ini`, `key = value` becomes `--key value` and a key on its own becomes `--key`. `env.NAME = value` sets an environment variable and `binary` sets the server program. Restart the server to apply changes; the app does not need rebuilding.

`llama-server` also lists every model in the Hugging Face cache, with default settings. To list only your presets, add this line, and give each preset its files as full paths:

```ini
env.LLAMA_CACHE = ~/.cache/llama-presets-only
```

Anything the server downloads itself then goes into that folder and is listed.

The server log is at `~/Library/Logs/llama-server.log` and is overwritten on each start.

## Command line

```sh
~/Applications/LlamaLaunch.app/Contents/MacOS/LlamaLaunch --status   # or --start, --stop, --print-command
```

## Test

```sh
./test.sh
```

## Icon

The menu bar and app icons use the llama.cpp logo from [llama.app](https://llama.app/). The logo belongs to the llama.cpp project; this app is not affiliated with it.

## Uninstall

Quit the app, then delete `~/Applications/LlamaLaunch.app`.
