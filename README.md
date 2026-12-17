# Freehand

Live voice control for the Mac. Start a conversation and talk: Freehand works out what is meant for it, starts while you are still speaking, and shows every click, keystroke and menu on screen with its own pointer. It answers in text and never speaks.

This is an early, experimental project. It controls your real Mac, so watch it while it works. Press **Esc** to stop it at any time.

## How it works

1. **Speech to text** runs on your Mac (Parakeet, through [FluidAudio](https://github.com/FluidInference/FluidAudio)).
2. **A small local model** (Llama 3.2 3B in Ollama) decides whether what you said is a request, a question, or not meant for Freehand.
3. **A larger model** looks at the screen and acts with tools: click, type, shortcuts, menus, opening apps and links, reading controls.

The larger model is either GPT-6.1 Terra through the Codex CLI, or an open model on a machine you control.

## Privacy

- Audio is transcribed on your Mac and is not sent anywhere.
- **By default, requests and screenshots of your screen go to OpenAI** through your own Codex sign-in. Freehand does not read or store that sign-in.
- With `FREEHAND_LOCAL_URL` set, requests and screenshots go only to that server.

## Safety

Rules in [Safety.swift](Sources/FreehandCore/Safety.swift) run on your Mac, whatever the model says:

- It will not type into password fields or touch password managers.
- It asks first before actions that look like sending, deleting, buying or installing, before running terminal commands, and before running AppleScript.

These rules look at labels, roles and app names, so they can miss something. Do not rely on them as your only protection.

## Requirements

- An Apple silicon Mac with macOS 14 or later, and Swift 6
- [Ollama](https://ollama.com) installed with Homebrew or in `/usr/local/bin`
- The Codex CLI, signed in with `codex login`, or a local model server

## Install

```sh
ollama pull llama3.2:3b
./scripts/build.sh
open dist/Freehand.app
```

Allow Microphone, Screen Recording and Accessibility when asked, then reopen Freehand. The speech model downloads the first time.

| Shortcut | What it does |
|---|---|
| ⌃⌥Space | Start or end a conversation |
| ⌃⌥T | Type a request |
| ⌃⌥Y | Approve what Freehand is asking about |
| Esc | Stop |

## Using a local model

Freehand works with OpenAI-compatible servers that support images and tool calls. The best open model in our tests was Inkling-2-Mini, using about 20 GB of GPU memory in llama.cpp:

```sh
llama-server --alias inkling-2-mini --host 127.0.0.1 --port 8960 \
  -m Inkling-2-Mini-NVFP4.gguf --mmproj mmproj-Inkling-2-Mini-BF16.gguf \
  -c 32768 -ngl 999 -fa on --jinja --parallel 1
```

Keep `inkling` in the alias: Freehand picks the model's settings by name. If the server is another machine, keep it on localhost there and use a tunnel, so that screenshots are encrypted on the way:

```sh
ssh -N -L 8960:127.0.0.1:8960 you@your-server
```

Quit Freehand if it is running, then:

```sh
open --env FREEHAND_LOCAL_URL=http://127.0.0.1:8960/v1 dist/Freehand.app
```

| Setting | Meaning |
|---|---|
| `FREEHAND_LOCAL_URL` | Use this server instead of Codex |
| `FREEHAND_LOCAL_COORDS` | `pixels`, or anything else for 0-1000 |
| `FREEHAND_LOCAL_BODY` | JSON merged into each request |
| `FREEHAND_MODEL`, `FREEHAND_EFFORT` | Model and reasoning effort for Codex |
| `FREEHAND_CODEX` | Path to the Codex CLI |

## Comparing models

`Bench` runs 36 tasks on a simulated Mac desktop with made-up data. It never touches your real screen.

```sh
swift run Bench --name my-model --url http://127.0.0.1:8960/v1 --out results.jsonl
```

Without `--url` it uses Codex. In our runs Inkling-2-Mini passed all 36 tasks three times, at a median of 10.7 s per task. Terra's median was 4.3 s. Freehand was tuned on these tasks with Inkling, so expect less on your own.

## Development

```sh
swift test              # unit tests
swift run Playground    # a harmless window to practise on
```

- `FreehandCore`: actions, safety rules, the agent loop and the model clients. No screen access.
- `FreehandMac`: screen capture, input, Accessibility and speech.
- `Freehand`: the menu bar app and overlay.

## Ideas for later

- A menu switch between Codex and a local model
- A fast model for simple requests and a stronger one for the rest

## Licence

[MIT](LICENSE). Models and dependencies have their own licences. Freehand is not affiliated with OpenAI.
