# Benchmark baseline

Measured end-to-end against the real optimized binary (`./build.sh build src/tzt -o:speed -out:build/tzt`) through a real PTY via [scripts/e2e.py](../scripts/e2e.py). Every key timing covers the full round-trip: `os.write(pty)` -> key decode -> edit/motion -> layout & span render -> diff-based `screen.present` -> synchronized frame end (`\x1b[?2026l`).

## Environment

- **Date:** 2026-12-29
- **CPU:** Apple M2
- **OS:** macOS 27.2.1
- **Compiler:** `odin version dev-2026-10` (`-o:speed`)
- **Terminal geometry (key benchmarks):** 50 rows x 160 columns
- **Linked libraries (`otool -L build/tzt`):** `/usr/lib/libSystem.B.dylib` only

## Results

Five runs of `scripts/e2e.py`, with the lowest and highest value of the five; every run passed everything. "Before" is the median of the version before repeated work per key was removed, from two runs taken in turn with the last two of the five. All on battery in low power mode; see the note on the two states of the laptop.

| Benchmark | Workload | Before | Median | p99 / Worst | Budget |
| --- | --- | ---: | ---: | ---: | ---: |
| Startup to file on screen | 20,000-line `.odin` file (`line_0` visible) | 2.7–2.9 ms | 2.4–6.5 ms | 2.6–11.6 ms worst | < 10.0 ms median |
| Startup to a session on screen | the files and views of last time | 3.0–3.1 ms | 2.6–9.1 ms | 2.7–11.8 ms worst | < 10.0 ms median |
| Moving down (`j`) | 1,000 keys, 20,000-line file | 0.37 ms | 0.16 ms | 0.18–0.48 ms p99 | < 2.0 ms p99 |
| Half-page scroll (`Ctrl-d`) | 300 keys, 20,000-line file | 0.44–0.45 ms | 0.24–0.25 ms | 0.31–0.49 ms p99 | < 2.0 ms p99 |
| Typing (insert mode) | 1,040 keys, 20,000-line file | 0.42–0.44 ms | 0.19–0.20 ms | 0.22–0.24 ms p99 | < 2.0 ms p99 |
| Moving down in Markdown | 300 keys, formatted | 0.37–0.39 ms | 0.14–0.22 ms | 0.17–0.42 ms p99 | < 2.0 ms p99 |
| Typing in Markdown | 320 keys, formatted | 0.76–0.82 ms | 0.15–0.16 ms | 0.18–0.19 ms p99 | < 2.0 ms p99 |
| Jump ends of 10 MB line (`$` / `0`) | 1,000 keys, single 10 MB line | 0.42 ms | 0.35–0.40 ms | 0.41–1.05 ms p99 | < 2.0 ms p99 |
| Typing in 10 MB line | 240 keys, single 10 MB line | 0.20 ms | 0.15–0.16 ms | 0.16–0.18 ms p99 | < 2.0 ms p99 |
| Idle | quiet wait | nothing runs | nothing runs | nothing written | 0 wakeup |

### Conversations with an agent

The agent is a script in `scripts/e2e.py` that has 200 models, 200 commands and 200 earlier conversations. The long conversation is 20 answers of 20 passages, each with a list, a table and code.

| Benchmark | Workload | Before | Median | p99 | Budget |
| --- | --- | ---: | ---: | ---: | ---: |
| Typing below a long conversation | 640 keys | 0.55–0.56 ms | 0.10–0.13 ms | 0.12–0.39 ms | < 2.0 ms p99 |
| Moving up in a long conversation | 300 keys | 0.37–0.38 ms | 0.13–0.21 ms | 0.17–0.48 ms | < 2.0 ms p99 |
| Choosing among 200 commands (`/`) | 240 keys | 0.18–0.19 ms | 0.17–0.28 ms | 0.22–1.18 ms | < 2.0 ms p99 |
| Opening and leaving 200 settings | 500 keys | 0.30 ms | 0.25 ms | 0.28–1.14 ms | < 2.0 ms p99 |
| Opening and leaving 200 conversations | 500 keys | 0.38–0.41 ms | 0.31–0.32 ms | 0.48–0.51 ms | < 2.0 ms p99 |
| Moving down in the list | 150 keys | 0.37 ms | 0.16–0.25 ms | 0.17–0.36 ms | < 2.0 ms p99 |
| Typing in a file while an agent answers | 300 keys, 250 updates a second | 0.29–0.31 ms | 0.17–0.24 ms | 0.28–0.63 ms | < 2.0 ms p99 |

## With `lsp-auto on` (`ols` + `format-on-save on`)

Not measured again: these are from 2026-12-26. Measured with `lsp .odin ols`, `set lsp-auto on`, `set format-on-save on` active against the same 20,000-line `.odin` file (`python3 scripts/e2e.py build/tzt`, exit 0, 0 failed):

| Benchmark (`lsp-auto on`) | Median | p99 / Worst | Budget | Status |
| --- | ---: | ---: | ---: | --- |
| Startup to file on screen | 2.7–9.5 ms (in-process ~0.8–2.4 ms) | 3.1–15.9 ms worst | < 10.0 ms median | pass |
| Moving down (`j`, 1,000x) | 0.32 ms | 0.92 ms p99 | < 2.0 ms p99 | pass |
| Half-page scroll (`Ctrl-d`, 300x) | 0.37 ms | 0.41 ms p99 | < 2.0 ms p99 | pass |
| Typing (1,040 keys) | 0.29 ms | 0.73 ms p99 | < 2.0 ms p99 | pass |
| Jump ends of 10 MB line | 0.31 ms | 1.15 ms p99 | < 2.0 ms p99 | pass |
| Typing in 10 MB line | 0.30 ms | 1.21 ms p99 | < 2.0 ms p99 | pass |
| Idle CPU | 0.0 s CPU | 0 bytes written | 0 wakeup | pass |

## Notes

- **Two states of the laptop:** on 2026-12-29 starting any process took either ~1.5–2 ms or ~6–8 ms, for minutes at a time, whatever version was measured. In the slow state a session takes 9.1–9.8 ms to start and the p99 of keys is higher. What switches it is not known. Three more runs of the same code, not in the tables, came after the five, with other programs in use: one passed, one failed on startup to a session (median 10.1 ms) and one on the ends of a 10 MB line (p99 2.14 ms). These two are at the edge of their budget in the slow state. So compare two versions only in turn, and look at `spawning took` first.
- **No repeated work per key:** a row on the screen looks for its line once and passes it on, the rows that `_reveal` came by are drawn as they are, and an edit replaces only the decor that it changed ([packages/markup/pieces.odin](../packages/markup/pieces.odin), `change_decor` in [packages/editor/decor.odin](../packages/editor/decor.odin)). Before, one key below a long conversation made ~680 searches in the rope and copied the decor of the whole conversation.
- **Keys after a pause (slow state, before that change):** the times above are for keys without pauses. The first ten or so after a pause take 1.5–4.5 ms, in every part of the editor, and they are what the p99 of a short benchmark shows. The first six of 640 keys are above the p99. On 2026-12-29 `j` after a pause of 80 ms took 2.4 ms (median) in the version before the agent work too, against 0.6 ms without. That the processor rests in between is the likely cause, but not proven.
- **Startup breakdown (slow state):** an empty C program takes ~5 ms by the same measure, and `main` of tzt begins at ~6.6 ms. Waiting up to `INITIAL_WAIT_MS` in [packages/host/host.odin](../packages/host/host.odin) for all of a session, not only its first job, saves drawing an empty frame.
- **Temporary memory of jobs:** every job has its own thread, and Odin gives each a 4 MB block that has to be cleared, ~0.8 ms at startup. `TEMP_BLOCK` in [packages/jobs/jobs.odin](../packages/jobs/jobs.odin) makes it 64 KB. In 80 rounds in turn with `main`, a session starts 0.38 ± 0.32 ms sooner.
- **Cost of decor:** measured in turn with `main`, typing in code went from 0.37 to 0.41 ms, and in Markdown from 0.14 to 0.76 ms, as `main` does not format it. Without the repeated work they take 0.20 and 0.16 ms.
- **10 MB line jump optimization:** Short-circuiting `_reveal` in [packages/editor/draw.odin](../packages/editor/draw.odin) when `|row - top|` exceeds the segment-bounded visual window reduced `ends of a 10 MB line` from `0.43 ms` median / `1.26 ms` p99 to `0.30 ms` median / `0.76 ms` p99.
- **Re-run:** `./check.sh` (runs all laws, ASan unit tests, `-o:speed` build, and `scripts/e2e.py` last and alone so timings are not perturbed).
