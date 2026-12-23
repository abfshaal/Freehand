# Freehand

![Freehand: talk to your Mac. It clicks, types and sends when you say so.](docs/media/freehand-hero.png)

Live voice control for the Mac. Start a conversation and talk: Freehand works out what is meant for it, starts while you are still speaking, and shows every click, keystroke and menu on screen with its own pointer. It answers in text and never speaks.

This is an early, experimental project. It controls your real Mac, so watch it while it works. Press **Esc** to stop it at any time.

![Freehand copies a GitHub link, switches to ChatGPT, closes the sidebar, pastes the link with a question, and asks before sending](docs/media/freehand-demo.gif)

*Sped up 2.5×, with the pauses between requests cut. The spoken requests were generated speech, shown as captions. [Video at real speed](docs/media/freehand-demo.mp4).*

## How it works

1. **Speech to text** runs on your Mac (Parakeet, through [FluidAudio](https://github.com/FluidInference/FluidAudio)).
2. **A small local model** (Llama 3.2 3B in Ollama) decides whether what you said is a request, a question, or not meant for Freehand.
3. **A larger model** looks at the screen and acts with tools: click, type, shortcuts, menus, opening apps and links, reading controls.

Some everyday requests can only mean one thing, and Freehand does those at once without the larger model ([Quick.swift](Sources/FreehandCore/Quick.swift)): going to a terminal session by name and typing a prompt there, browser keys such as "new tab" and "go back", scrolling, opening an app, a web address or a Google search, and clicking a button you name exactly. Anything less clear goes to the larger model as before, and the safety rules apply either way.

The larger model is either GPT-6.1 Terra through the Codex CLI, or an open model on a machine you control.

### Saying more while it works

A new instruction said while Freehand works, such as "open the browser", waits until the current task is done. The notch lists what is waiting. Corrections ("no, the other one"), answers and the rest of a sentence go to the running task at once. If a task fails or ends in a question, the waiting tasks pause: answer, or say "go on". "Stop" or Esc drops them all, and so do two minutes without a word from you. Which is which is decided by how a phrase begins ([TaskQueue.swift](Sources/FreehandCore/TaskQueue.swift)), so an unusual wording can go to the wrong place.

### Only your voice

Off by default. In **Settings…** under Voice, read a short text aloud and Freehand learns what you sound like. After that, speech from other people is dropped before it is turned into text. It is a filter for a room with other people in it, not a lock: a recording of you passes, similar voices sometimes do, and words spoken over yours can get in. When others talk before, after or over you, Freehand looks for your part and leaves theirs out; it misses you when they are as loud as you or louder. Very short phrases are the hardest to tell apart, so Freehand is more lenient with them for a few seconds after you spoke. Anyone can say "stop" while a task runs; for that, short phrases are turned into text on your Mac and thrown away if they are anything else. The voice model is a 15 MB download.

### When the screen changes

[TaskCoordinator](Sources/FreehandCore/TaskCoordinator.swift) chooses a direct command, an exact Accessibility match, or a visual plan. All three use the same safety rules. A correction interrupts the current batch; the local model client also discards plans returned while a correction was waiting.

While Freehand works, it keeps the latest frame of the main display and a sampled copy of the view used for planning in memory. Before a model click or drag, it compares the target area (both ends for a drag) with the latest frame. It also checks the front app, window and keyboard focus. A changed target stops the batch and gives the model a new screenshot. An unrelated animation elsewhere need not stop a click. Direct Accessibility clicks check the named control again instead of needing a screenshot.

These checks run locally. They don't stream video to the model or watch the desktop between tasks. They can miss subtle changes, changes after the last check, or controls that don't report focus reliably. Keep watching while Freehand acts.

### Writing a prompt for another model

Say "start writing the following prompt" (or "write", "type", "draft the following prompt") and then what you want asked. Freehand words it as a prompt, types it on one line into the input that has focus, and never sends it. What you say next is added to the same prompt. Say what you want changed ("no, not summarise, list the risks") and the prompt is written again with the change. "That's it" ends it, "send it" sends it, and any other command ("open the calendar") is carried out, not typed. The small model on your Mac decides which of these a phrase is, so it can be wrong at times, most often about speech that was not meant for Freehand.

## Privacy

- Audio is transcribed on your Mac and is not sent anywhere.
- If you turn on **Only listen to my voice**, Freehand keeps a description of your voice in numbers in one file, `~/Library/Application Support/Freehand/voice.json`, readable only by you. The recording it came from is not kept. Delete it in **Settings…** under Voice.
- **By default, requests and screenshots of your screen go to OpenAI** through your own Codex sign-in. Freehand does not read or store that sign-in.
- With your own model server chosen in setup (or `FREEHAND_LOCAL_URL` set), requests and screenshots go only to that server.
- Freehand keeps no record of your requests or screens on disk. It does remember the names and addresses of what you open, on this Mac: see [Memory and maps](#memory-and-maps).

## Memory and maps

**What you had open.** Freehand keeps a list of the pages, documents, terminal sessions and windows you had in front: title, address, when, and the words you asked for them with. So "reopen the planning page" or "back to the page I had before this one" works from any app: Freehand goes to the open tab or window, or opens it again. The list is one file, `~/Library/Application Support/Freehand/memory.json`, readable only by you. Password managers, sign-in values in addresses and what is written on a page are never kept. Private windows are left out too, but Freehand knows them by the English words in their title, such as "Incognito", so with a browser in another language turn this off first. Turn it off or empty it in **Settings…**.

**What your apps are like.** **Learn my apps…** in the menu lets GPT-6.3 Astra, through your Codex sign-in, look at how you use this Mac and write short maps: what your projects and sites are called and where things are in your apps. You tick what it may look at:

- your apps, with the names of buttons and shortcuts in those that are open
- the names of buttons and fields in the pages open right now
- the list of what you had open
- what you typed to Claude Code and to Codex, without the answers
- the titles of your ChatGPT and Claude chats on the web, from your browser's history

**What you tick goes to OpenAI.** Email addresses and long keys are blanked out first, but other private things you typed can be in it. The model has no shell and no access to files, only these lists. The window shows the plan, each thing it looks at and why, and the time; the menu bar shows the step it is at. You can stop it, or undo what it wrote.

Maps are text files in `~/Library/Application Support/Freehand/maps` that you can read and change. `app: *` at the top makes one count everywhere. The previous version of a changed map is kept in `maps/old`.

With your own model server, the list and the maps go only there. With ChatGPT as the model, neither is used until you turn on **Remember what I open** or start **Learn my apps…**.

## Safety

Rules in [Safety.swift](Sources/FreehandCore/Safety.swift) run on your Mac, whatever the model says:

- It will not type into password fields or touch password managers.
- Actions that look like sending, deleting, buying or installing, terminal commands and AppleScript go ahead only if your own words ask for them ("send it", "let Sam know", "run the tests"). Plain wording is recognised on your Mac. For anything else the model must quote the words you said, and Freehand checks that you said them. Otherwise it leaves things ready and asks; answer "yes" or "send it". The larger model judges what a quote means, so this can go wrong.
- To confirm every such step instead, turn on **Ask before sending, deleting, buying or running** in the setup window or Settings, or launch with `FREEHAND_ASK=1`.
- In that mode you can approve with the button, ⌃⌥Y, or your voice. By voice, only "yes" and "cancel" count ("no" also declines).

These rules look at labels, roles and app names, so they can miss something. Do not rely on them as your only protection.

## Requirements

- An Apple silicon Mac with macOS 14 or later
- About 3 GB of free disk space for the models Freehand downloads during setup
- For the larger model, one of these:
  - a ChatGPT account whose plan includes Codex (setup downloads the [Codex CLI](https://github.com/openai/codex) for you)
  - a local model server: see [Running fully locally with open models](#running-fully-locally-with-open-models)

## Install

Download `Freehand-<version>.dmg` from [Releases](https://github.com/abfshaal/Freehand/releases), drag Freehand to Applications and open it. A setup window lists what is missing, with a button for each:

- the Microphone, Accessibility and Screen Recording permissions (Freehand reopens itself after Screen Recording)
- the larger model: **Set up** downloads OpenAI's Codex into Freehand's own folder and opens your browser to sign in with ChatGPT; or enter your model server's address and test it
- the downloads: speech to text (about 0.6 GB) and the request detection model (about 2 GB). If this Mac has no Ollama, Freehand downloads its own copy first

Nothing needs Terminal or Homebrew, and nothing is installed outside `~/Library/Application Support/Freehand`. A Codex or Ollama you already installed is used instead.

The first line of the menu bar menu names the model at work, and says so when your model server does not answer. **Settings…** (⌘,) shows it too, and has start at login, when the microphone turns itself off, what Freehand remembers, update checks, the shortcuts, and privacy. **Setup and health check…** opens the setup window again.

To build from source instead, with Swift 6:

```sh
./scripts/build.sh
open dist/Freehand.app
```

`scripts/release.sh` builds the DMG. Set `SIGN_IDENTITY` (and `NOTARY_PROFILE`) to sign and notarize it; without them it is signed ad hoc and other Macs warn before opening it. Pushing a `v*` tag runs the same script on GitHub Actions and attaches the DMG to a release.

| Shortcut | What it does |
|---|---|
| ⌃⌥Space | Start or end a conversation |
| ⌃⌥T | Type a request |
| ⌃⌥Y | Approve what Freehand is asking about, if you turned asking on |
| Esc | Stop, and drop the tasks that are waiting |

## Running fully locally with open models

In this setup no speech, text or screenshot goes to a cloud service, and the Codex CLI is not needed. You need three models:

| Job | Model | Runs on | Size | Licence |
|---|---|---|---|---|
| Speech to text | Parakeet Ultra, through FluidAudio | Your Mac | 0.6 GB on disk | CC BY 4.0 |
| Deciding what is meant for Freehand | Llama 3.2 3B, through Ollama | Your Mac | 2.0 GB on disk, about 2.3 GB of memory | Llama 3.2 Community License |
| Seeing the screen and acting | Inkling-2-Mini, through vLLM or llama.cpp | A GPU machine | about 19 GB on disk; about 34 GB of memory with vLLM, about 20 GB with llama.cpp | Apache 2.0 |

All three have open weights, but the Llama licence adds its own conditions and is not a standard open source licence. A small Silero model (MIT) also detects when you are speaking.

### Hardware

| | What we tested on | Notes |
|---|---|---|
| Mac | M1 Pro, 32 GB, macOS 15.1 | The app targets macOS 14 or later on Apple silicon |
| Model server | A Linux server with an NVIDIA GPU, 128 GB of memory and CUDA 13.0 | Allow at least 20 GB of free memory for Inkling with llama.cpp, and about 50 GB while vLLM loads |

We have not tested other GPUs, or running all three models on one Mac. Inkling might fit on a Mac with 32 GB, but it would leave little room for anything else and reading screenshots would probably be slower.

You need the internet to download the models and build the software. After that, only the connection between the Mac and the model server is needed. We have not tested with the internet switched off.

### 1. Set up the Mac

Follow [Install](#install), but skip the Codex CLI.

### 2. Set up the model server

There are two ways to serve Inkling. vLLM reads a screenshot about twice as fast, which makes each step about twice as fast (see [Speed](#speed)). llama.cpp needs about half the memory and starts in 20 seconds instead of 3 to 5 minutes. Both listen on port 8960, so Freehand does not need to know which one runs.

**vLLM.** Inkling 2 Mini needs a nightly build until vLLM 0.36 is released. We used `0.36.0rc1.dev308` and the model's own checkpoint, which includes the drafter:

```sh
uv venv --python 3.12 venv
uv pip install --python venv/bin/python 'vllm==0.36.0rc1.dev308+gd52acf286' huggingface_hub --prerelease=allow --torch-backend=auto --extra-index-url https://wheels.vllm.ai/nightly
venv/bin/hf download thinkingmachines/Inkling-2-Mini --revision 5703cc202c340ac1bfcaa761345d5fd4cfc1d21c
venv/bin/vllm serve thinkingmachines/Inkling-2-Mini --revision 5703cc202c340ac1bfcaa761345d5fd4cfc1d21c \
  --served-model-name inkling-2-mini --host 127.0.0.1 --port 8960 \
  --gpu-memory-utilization 0.26 --max-model-len 32768 --max-num-seqs 2 --max-num-batched-tokens 8192 --enable-prefix-caching \
  --reasoning-parser inkling --enable-auto-tool-choice --tool-call-parser inkling --limit-mm-per-prompt '{"image": 8, "video": 0}' \
  --speculative-config '{"method":"dspark","num_speculative_tokens":7,"draft_sample_method":"probabilistic"}'
```

Nightly builds are removed after a few days, so you may need a newer one. `--gpu-memory-utilization` is a share of all the memory in the machine: 0.26 of 128 GB. The image limit must be at least 6, the number of screenshots Freehand keeps in a conversation. The drafter only accepts 7 tokens.

If the server also runs other programs, empty its file cache before you load a model. When the cache is full, loading a model can push the other programs into swap.

**llama.cpp.** We used v1.2.0, built with CUDA:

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
  -md models/dspark-Inkling-2-Mini-Q8_0.gguf --spec-type draft-dspark --spec-draft-n-max 3 \
  -c 32768 --image-max-tokens 4096 -ngl 999 -fa on --jinja --parallel 1
```

Do not leave out `--image-max-tokens 4096`. Without it the server shrinks large screenshots, and clicks land beside their targets. Keep `inkling` in the alias: Freehand picks the model's settings by name. If the drafter does not load, leave out the `-md` line. Freehand works without it, but replies are slower.

### 3. Connect Freehand

If the server is another machine, keep it on localhost there and use a tunnel, so that screenshots are encrypted on the way:

```sh
ssh -N -L 8960:127.0.0.1:8960 you@your-server
```

Then open **Setup and health check…**, choose **My own model server**, enter `http://127.0.0.1:8960/v1` and press **Test**. Freehand restarts with it and keeps the choice. For a single run, `open --env FREEHAND_LOCAL_URL=http://127.0.0.1:8960/v1 /Applications/Freehand.app` overrides the setting.

### Other models and settings

Freehand works with OpenAI-compatible servers that support images and tool calls.

| Setting | Meaning |
|---|---|
| `FREEHAND_LOCAL_URL` | Use this server instead of Codex, overriding the setup window |
| `FREEHAND_LOCAL_COORDS` | `pixels`, or anything else for 0-1000 |
| `FREEHAND_WIDTH` | Widest screenshot to send, in pixels. Normally 2560 for a local server and 1440 for Codex. Smaller is faster, but small targets are missed |
| `FREEHAND_LOCAL_BODY` | JSON merged into each request |
| `FREEHAND_MODEL`, `FREEHAND_EFFORT` | Model and reasoning effort for Codex |
| `FREEHAND_CODEX` | Path to the Codex CLI |
| `FREEHAND_CONTEXT` | Size in tokens above which the next request starts a new conversation from short notes about the earlier ones (default 20000) |

## Model tests

We ran these tests on 16 and 17 December 2026. The open models ran on the model server described above, one at a time, sharing it with other services.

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

### Speed

On 18 December 2026 we looked for ways to make Inkling faster. The table above is from before that work.

**Requests that skip the model.** Going to a terminal session and typing a prompt took the model four or more steps, about 11 s in the simulated task, and once 117 s when it sat waiting for the coding agent to finish. Done directly through the session manager's own commands (TUIOS), switching and typing took 0.06 to 0.12 s in our timing. We have not yet tried this path through the whole app on a real screen.

**vLLM instead of llama.cpp.** Time for the model to read one new screenshot, with the GPU otherwise idle:

| Screenshot | Tokens | llama.cpp | vLLM |
|---|---|---|---|
| 1440 wide | 847 | 1.06 s | 0.46 to 0.53 s |
| 2560 wide (what the app sends) | 2,323 | 2.75 s | 1.14 to 1.20 s |

Writing a reply takes about the same on both, roughly 18 ms per token.

The 36 simulated tasks, with the request arriving 2.5 s after the user starts to speak. Another service was using the GPU for most of every run, so these times are about twice what an idle GPU gives:

| Server | Passed | Median per task | Median per model call | GPU shared for |
|---|---|---|---|---|
| llama.cpp | 34/36 | 14.5 s | 3.96 s | 67% of the run |
| vLLM, earlier client | 35/36, 35/36 | 8.6 s, 9.1 s | 1.63 s, 2.32 s | 60%, 81% |
| vLLM, final client | 36/36, 35/36 | 10.4 s, 12.1 s | 2.59 s, 2.67 s | 84%, 100% |

A second llama.cpp run was cut short after 15 tasks (14 passed, 4.29 s per call).

**The other service matters as much as the server.** While another service on the same GPU is transcribing speech, every Inkling call takes about twice as long, on either server. It was busy for 60% to 100% of each run that night.

What did not help:

- Sending the screenshot before the request, so that the server reads it while the user is still speaking. The first action was no faster. Inkling then thought longer, and pressed Return when asked only to type. It is off (`pictureFirst`).
- Letting the model finish in the same reply as its last step. It almost never took the offer, so we removed it.
- Larger batches in llama.cpp (`-ub 2048`, `--mtmd-batch-max-tokens 4096`): no change. More draft tokens (7): slower. Three draft tokens instead of four: about 10% faster writing.

Not solved: one simulated task (type a prompt into a coding agent without sending it) fails about half the time on either server, because the model presses Return. On a real Mac Freehand holds back a Return in a terminal unless you asked for it.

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

`swift run Bench --talk scenarios.json --url …` plays spoken scenarios through the real gate and conversation logic, word by word and with pauses, and writes what happened and when; the format is at the top of that code in [Bench](Sources/Bench/main.swift).

By default every request goes to the model. Add `--routes` to allow the simulator's native and Accessibility paths too. The `route` field in each result distinguishes `direct` from `model`. Three repetitions give 108 trials, not 108 different tasks. `swift run Bench --check-awareness` changes a control after the agent sees it, checks the stale click had no effect, then checks a fresh click reached the control. It doesn't need a model.

Without `--url` it uses Codex. Add `--session` for one long conversation of 22 requests that lean on each other, and `--limit` to set `FREEHAND_CONTEXT` for the run.

## Development

```sh
swift test              # unit tests
swift run Playground    # a harmless window to practise on
# Optional: on an unlocked Mac with Screen Recording permission, change a test panel's color.
FREEHAND_ONLY_APP=xctest swift test --filter LiveCaptureTests
```

- `FreehandCore`: actions, safety rules, the agent loop and the model clients. No screen access.
- `FreehandMac`: screen capture, input, Accessibility and speech.
- `Freehand`: the menu bar app and overlay.

## Ideas for later

- A menu switch between Codex and a local model
- A fast model for simple requests and a stronger one for the rest

## Licence

[MIT](LICENSE). Models and dependencies have their own licences. Freehand is not affiliated with OpenAI.
