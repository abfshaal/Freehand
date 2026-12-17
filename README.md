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
- You can approve with the button, ⌃⌥Y, or your voice. Only short, clear answers count, such as "yes" or "go ahead", and "send" cannot approve a delete.

These rules look at labels, roles and app names, so they can miss something. Do not rely on them as your only protection.

## Requirements

- An Apple silicon Mac with macOS 14 or later, and Swift 6
- [Ollama](https://ollama.com) installed with Homebrew or in `/usr/local/bin`
- For the larger model, one of these:
  - the Codex CLI, signed in with `codex login`
  - a local model server: see [Running fully locally with open models](#running-fully-locally-with-open-models)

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

## Running fully locally with open models

In this setup no speech, text or screenshot goes to a cloud service, and the Codex CLI is not needed. You need three models:

| Job | Model | Runs on | Size | Licence |
|---|---|---|---|---|
| Speech to text | Parakeet Ultra, through FluidAudio | Your Mac | 0.6 GB on disk | CC BY 4.0 |
| Deciding what is meant for Freehand | Llama 3.2 3B, through Ollama | Your Mac | 2.0 GB on disk, about 2.3 GB of memory | Llama 3.2 Community License |
| Seeing the screen and acting | Inkling-2-Mini, through llama.cpp | A GPU machine | about 19 GB on disk, about 20 GB of GPU memory | Apache 2.0 |

All three have open weights, but the Llama licence adds its own conditions and is not a standard open source licence. A small Silero model (MIT) also detects when you are speaking.

### Hardware

| | What we tested on | Notes |
|---|---|---|
| Mac | M1 Pro, 32 GB, macOS 15.1 | The app targets macOS 14 or later on Apple silicon |
| Model server | NVIDIA DGX Spark, 128 GB of shared memory, CUDA 13.0 | Allow at least 20 GB of free GPU memory for Inkling |

We have not tested other GPUs, or running all three models on one Mac. Inkling might fit on a Mac with 32 GB, but it would leave little room for anything else and reading screenshots would probably be slower.

You need the internet to download the models and build the software. After that, only the connection between the Mac and the model server is needed. We have not tested with the internet switched off.

### 1. Set up the Mac

Follow [Install](#install), but skip the Codex CLI.

### 2. Set up the model server

We used llama.cpp v1.2.0, built with CUDA:

```sh
git clone --depth 1 -b v1.2.0 https://github.com/ggml-org/llama.cpp
cd llama.cpp
cmake -B build -DCMAKE_BUILD_TYPE=Release -DGGML_CUDA=ON -DCMAKE_CUDA_ARCHITECTURES=native -DLLAMA_CURL=OFF
cmake --build build -j --target llama-server
```

Download the model, its image reader and a small drafter that speeds up its replies. `hf` is the Hugging Face command line tool:

```sh
hf download ggml-org/Inkling-2-Mini-GGUF Inkling-2-Mini-NVFP4.gguf mmproj-Inkling-2-Mini-BF16.gguf --local-dir models
hf download unsloth/Inkling-2-Mini-GGUF dspark-Inkling-2-Mini-Q8_0.gguf --local-dir models
```

Start the server with the settings we tested:

```sh
build/bin/llama-server --alias inkling-2-mini --host 127.0.0.1 --port 8960 \
  -m models/Inkling-2-Mini-NVFP4.gguf --mmproj models/mmproj-Inkling-2-Mini-BF16.gguf \
  -md models/dspark-Inkling-2-Mini-Q8_0.gguf --spec-type draft-dspark --spec-draft-n-max 4 \
  -c 32768 --image-max-tokens 4096 -ngl 999 -fa on --jinja --parallel 1
```

Do not leave out `--image-max-tokens 4096`. Without it the server shrinks large screenshots, and clicks land beside their targets. Keep `inkling` in the alias: Freehand picks the model's settings by name. If the drafter does not load, leave out the `-md` line. Freehand works without it, but replies are slower.

### 3. Connect Freehand

If the server is another machine, keep it on localhost there and use a tunnel, so that screenshots are encrypted on the way:

```sh
ssh -N -L 8960:127.0.0.1:8960 you@your-server
```

Quit Freehand if it is running, then:

```sh
open --env FREEHAND_LOCAL_URL=http://127.0.0.1:8960/v1 dist/Freehand.app
```

**Set `FREEHAND_LOCAL_URL` every time you start Freehand.** If you open it normally, it uses Codex and sends screenshots to OpenAI.

### Other models and settings

Freehand works with OpenAI-compatible servers that support images and tool calls.

| Setting | Meaning |
|---|---|
| `FREEHAND_LOCAL_URL` | Use this server instead of Codex |
| `FREEHAND_LOCAL_COORDS` | `pixels`, or anything else for 0-1000 |
| `FREEHAND_WIDTH` | Widest screenshot to send, in pixels. Normally 2560 for a local server and 1440 for Codex. Smaller is faster, but small targets are missed |
| `FREEHAND_LOCAL_BODY` | JSON merged into each request |
| `FREEHAND_MODEL`, `FREEHAND_EFFORT` | Model and reasoning effort for Codex |
| `FREEHAND_CODEX` | Path to the Codex CLI |
| `FREEHAND_CONTEXT` | Size in tokens above which the next request starts a new conversation from short notes about the earlier ones (default 20000) |

## Model tests

We ran these tests on 16 and 17 December 2026. The open models ran on the DGX Spark described above, one at a time, sharing it with other services.

### Seeing the screen and acting

Each model got three kinds of test:

- **Simulated:** tasks on a pretend Mac desktop with made-up data. They cover opening apps, dictation, forms, mail, questions, finding things on screen, corrections, and safety cases such as passwords and a malicious email.
- **On screen:** 7 typed requests on a real Mac, in the Playground practice window.
- **Speech:** 5 recordings of generated speech played through the whole app, including pauses, long dictation and a correction.

| Model | Version | Simulated | On screen | Speech | Median time per simulated task | GPU memory |
|---|---|---|---|---|---|---|
| GPT-6.1 Terra (cloud) | low effort | 52/52 | 7/7 | 5/5 | 4.3 s | none |
| **Inkling-2-Mini** | NVFP4 | **108/108** | **7/7** | **5/5** | 10.7 s | 20 GB |
| Qwen3.8-Flash-Next | UD-IQ3_XXS | 49/52 | 5/7 | 4/5 | 15.8 s | 54 GB |
| Qwen4-35B-A3B | Q8_0 | 46/52 | 6/7 | 5/5 | 13.2 s | 39 GB |
| Qwen3.8-27B | UD-Q4_K_XL | 46/52 | 7/7 | 4/5 | 23.7 s | 21 GB |
| Gemma 4 26B-A4B | QAT Q4_0 | 40/52 | 5/7 | 3/5 | 5.8 s | 16 GB |
| Holo4-35B-A3B | Q4_K_M | 33/52 | 6/7 | 1/5 | 14.0 s | 22 GB |
| UI-Mate-27B | Q4_K_M | 7/26 | 3/7 | 1/5 | 13.0 s | 20 GB |
| UI-Mate-9B | Q8_0 | 2/26 | 2/7 | 0/5 | 5.4 s | 11 GB |

**The simulated scores are not a like-for-like ranking:**

- Inkling's score is from the final version of Freehand: 36 tasks, three times each. The other scores are from 26 of those tasks, run twice (once for UI-Mate).
- We tuned Freehand for Inkling on these same tasks, so expect less on your own. Before any tuning it passed 23 of 26, at a median of 18.3 s. The last three runs during tuning passed 67, 69 and 70 of 72.
- The other open models ran before the last fixes to Freehand, so their scores may be a little low. We started repeating Flash-Next with the final version: it passed all 44 runs before we stopped, at a median of 15.7 s.
- Terra later passed 70 of 72 on the 36 tasks. Both misses were a mistake in our checker, since fixed.

What we learned about each model:

- **Inkling-2-Mini** is our pick among the open models. Its first action comes after about 2.2 s, close to Terra's 2.0 s, but it needs more steps per task. Each step takes about 2.2 s, and more than half of that is reading the screenshot.
- **Qwen3.8-Flash-Next** is capable, but slower and much larger.
- **Qwen4-35B-A3B** with low thinking passed 47 of 52, but took 17.6 s.
- **Qwen3.8-27B** was accurate on screen, but the slowest.
- **Gemma 4** is the fastest usable open model, with a first action after 1.2 s. It often clicked the same spot again and again, and once claimed work it had not done. Sharper screenshots made it worse (29 of 52).
- **Holo4** often got stuck repeating a step, and failed every simulated dictation task.
- **UI-Mate** mostly ignored Freehand's tool format.
- Smaller screenshots did not help Inkling: 33 of 36 passed, at a median of 13.1 s.
- DeepSeek-V4.1-Flash and Inkling-2-Small were too large for our server, so we did not run them. Holo4-27B (non-commercial licence) and Holotron4-30B are also untested.

Inkling, Qwen4, Qwen3.8-27B, Gemma 4, Holo4 and UI-Mate are released under Apache 2.0. Qwen3.8-Flash-Next uses the Qwen Community License.

### Deciding what is meant for Freehand

We tested three models in Ollama on the M1 Pro. A false request is the worst mistake, because Freehand acts on something that was not a request.

| Model | First 46 phrases | False requests | 34 new phrases | False requests | Median time |
|---|---|---|---|---|---|
| **Llama 3.2 3B** | 40/46 | 0 | 27/34 | 2 | about 0.18 s |
| Qwen3 8B | 40/46 | 3 | 24/34 | 7 | about 0.43 s |
| Qwen3 4B | 30/46 | 11 | not run | not run | about 0.43 s |

It still makes mistakes: "pass me the water please" counted as a request. "Stop" does not depend on the model.

### Speech to text

We only tested Parakeet Ultra, and did not compare it with Whisper or others. It takes roughly 0.1 s per phrase. In our long dictation tests with generated speech it dropped no words, but misheard some, mostly names.

### Run the tests yourself

`Bench` runs the 36 simulated tasks. It never touches your real screen.

```sh
swift run Bench --name my-model --url http://127.0.0.1:8960/v1 --reps 3 --out results.jsonl
```

Without `--url` it uses Codex. Add `--session` for one long conversation of 22 requests that lean on each other, and `--limit` to set `FREEHAND_CONTEXT` for the run.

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
