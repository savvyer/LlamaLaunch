# LlamaLaunch

A small macOS menu bar app that runs [llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server`, or [Splash](https://github.com/incoai/splash), while it is open and shows which model is loaded.

- Opening the app starts the server; quitting it stops the server.
- Menu bar icon at full strength: a model is loaded. Dimmed: none is, or it is still loading or asleep.
- Menu: the server's state, the model and its state, Unload Model when one is loaded, Server (llama.cpp or Splash), Splash Model, Port, API Key, Allow Local Network Access, Edit Server Settings, Edit Model Presets, Open Log, Quit.
- Changing the port, key or network access saves it to the server's settings file and restarts the server, which unloads the model. With network access on and no API key, anyone on your network can use the server.
- Only one copy of the app can run, so there is only one server.
- Choosing the other server under Server stops the running one first. Each has its own port, key and network access.
- A server left on the configured port, after the app crashed for example, is replaced at launch.

## Requirements

- macOS 14 or later
- Swift compiler (`xcode-select --install`)
- llama.cpp (`brew install llama.cpp`)
- For Splash: an M1 or M2 Mac with macOS 26 or later. Splash itself is included, so the app takes about 430 MB.

## Install

```sh
./build.sh install
open ~/Applications/LlamaLaunch.app
```

To start it at login, add it under System Settings → General → Login Items.

## Configure

These files live in `~/.config/llama/`:

| File | What it holds |
|---|---|
| `server.ini` | `llama-server` options. Created from [server.ini.example](server.ini.example) on first run. |
| `models.user.ini` | Your model presets. Created empty on first run; you fill it in. |
| `splash.ini` | Splash options and models. Created from [splash.ini.example](splash.ini.example) on first run; you add the models. |

`api-key` is given to the server as the `LLAMA_API_KEY` environment variable, so it does not show in the process list.

In `server.ini`, `key = value` becomes `--key value` and a key on its own becomes `--key`. `env.NAME = value` sets an environment variable and `binary` sets the server program. Quit and reopen the app to apply changes; the app does not need rebuilding.

`llama-server` also lists every model in the Hugging Face cache, with default settings. To list only your presets, add this line, and give each preset its files as full paths:

```ini
env.LLAMA_CACHE = ~/.cache/llama-presets-only
```

Anything the server downloads itself then goes into that folder and is listed.

## Splash

Splash serves one model, chosen under Splash Model; choosing another restarts it. In `splash.ini`, lines above the first `[name]` apply to every model and lines under a `[name]` to that one. The app saves the choice as `selected = name`, and the choice of server as `engine = splash` in `server.ini`.

Clients see a model on disk (`model-dir`) as `splash/name`, with a dash for any character Splash does not accept, and one from Hugging Face as its `model`. Splash has no llama.cpp router API, so add it to them as an OpenAI-compatible provider at `http://127.0.0.1:9932/v1`. A client that names a model Splash is not serving gets an error.

With network access on, macOS asks whether `python3.13` may accept incoming connections: that is Splash's server, which runs on the Python inside the app. Other devices can reach it only if you allow it.

After `idle-release` without a request, or after Unload Model, Splash frees the model's memory and loads it again at the next request.

`Splash/` holds version 1.9.2-m1 of the [M1/M2 fork](https://github.com/paperniuk/splash), built from source by GitHub Actions in [savvyer/splash](https://github.com/savvyer/splash). It is a compressed archive in parts, since GitHub refuses files over 100 MB; `build.sh` checks it against `splash.sha256` and unpacks it into the app. Splash's license and third-party notices are inside.

## Logs

The server log is at `~/Library/Logs/llama-server.log` or `~/Library/Logs/splash-server.log` and is overwritten on each start.

## Command line

```sh
~/Applications/LlamaLaunch.app/Contents/MacOS/LlamaLaunch --print-command   # the command of the chosen server
```

## Test

```sh
./test.sh
```

## Icon

The menu bar and app icons use the llama.cpp logo from [llama.app](https://llama.app/). The logo belongs to the llama.cpp project; this app is not affiliated with it.

## Uninstall

Quit the app, then delete `~/Applications/LlamaLaunch.app`.
