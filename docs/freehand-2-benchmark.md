# Screen-change checks, corrections and prompt drafting: what was measured

20 December 2026 · Qwen4-35B-A3B on vLLM · the simulated desktop of Bench, except where the real screen is named.
"Before" is commit a6b2102. Runs of before and after were made in turn on the same server.

| Test | Before | After |
|---|---|---|
| Standard bench, 36 tasks, model only | 72/72 (2 runs) | 138/144 (4 runs) |
| Median seconds per task | 4.47, 4.08 | 4.51, 4.73, 4.36, 4.78 |
| Median seconds to the first action | 1.34, 1.30 | 1.27, 1.34, 1.35, 1.26 |
| Spoken prompts for another model (`--talk`, 16 scenarios) | 5 | 14 |
| Everyday tasks spoken with pauses and a correction (`--talk`, 10 scenarios) | 9 | 10 |
| Real screen, 3 form requests in Playground | 2 of 3 | 1 of 3 |

What this does and does not show:

- The bench pass rates are not clearly different. The same "before" code scored 70/72 earlier the same day, and none of the six failures after came from a refused or skipped step. One came from a change that was then taken out.
- Nothing got faster or slower beyond the spread between runs.
- The screen-change check did not fire once in the bench. `Bench --check-awareness` and the opt-in `LiveCaptureTests` show that it works when a target does change; how often it wrongly refuses a click on a real screen is not measured.
- On the real screen both versions run out of the model's 32,768-token context after about ten steps of one task.
- Prompt drafting is the clear gain: before, the words "start writing the following prompt" were often typed into the prompt, and four prompts were sent without being asked.

## Reproduce

```sh
swift build -c release && swift test
.build/release/Bench --check-awareness
.build/release/Bench --check-prompt --url http://127.0.0.1:8960/v1
.build/release/Bench --name after --url http://127.0.0.1:8960/v1 --out after.jsonl
.build/release/Bench --talk scenarios.json --url http://127.0.0.1:8960/v1 --out talk.jsonl
FREEHAND_ONLY_APP=xctest swift test --filter LiveCaptureTests   # unlocked Mac with Screen Recording permission
```
