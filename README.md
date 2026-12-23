# LlamaLaunch

A small macOS menu bar app that runs [llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server` while it is open and shows which model is loaded.

- Opening the app starts the server; quitting it stops the server.
- Menu bar icon at full strength: a model is loaded. Dimmed: none is, or it is still loading or asleep.
- Menu: the server's state, the model and its state, Unload Model when one is loaded, Port, API Key, Allow Local Network Access, Edit Server Settings, Edit Model Presets, Open Log, Quit.
- Changing the port, key or network access saves it to `server.ini` and restarts the server, which unloads the model. With network access on and no API key, anyone on your network can use the server.
- Only one copy of the app can run, so there is only one server.
- A server left on the configured port, after the app crashed for example, is replaced at launch.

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

`api-key` is given to the server as the `LLAMA_API_KEY` environment variable, so it does not show in the process list.

In `server.ini`, `key = value` becomes `--key value` and a key on its own becomes `--key`. `env.NAME = value` sets an environment variable and `binary` sets the server program. Quit and reopen the app to apply changes; the app does not need rebuilding.

`llama-server` also lists every model in the Hugging Face cache, with default settings. To list only your presets, add this line, and give each preset its files as full paths:

```ini
env.LLAMA_CACHE = ~/.cache/llama-presets-only
```

Anything the server downloads itself then goes into that folder and is listed.

The server log is at `~/Library/Logs/llama-server.log` and is overwritten on each start.

## Command line

```sh
~/Applications/LlamaLaunch.app/Contents/MacOS/LlamaLaunch --print-command   # the server command from server.ini
```

## Test

```sh
./test.sh
```

## Icon

The menu bar and app icons use the llama.cpp logo from [llama.app](https://llama.app/). The logo belongs to the llama.cpp project; this app is not affiliated with it.

## Uninstall

Quit the app, then delete `~/Applications/LlamaLaunch.app`.
