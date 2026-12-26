# Benchmark baseline

Measured end-to-end against the real optimized binary (`./build.sh build src/tzt -o:speed -out:build/tzt`) through a real PTY via [scripts/e2e.py](../scripts/e2e.py). Every key timing covers the full round-trip: `os.write(pty)` -> key decode -> edit/motion -> layout & span render -> diff-based `screen.present` -> synchronized frame end (`\x1b[?2026l`).

## Environment

- **Date:** 2026-12-26
- **CPU:** Apple M2
- **OS:** macOS 27.2.1
- **Compiler:** `odin version dev-2026-10` (`-o:speed`)
- **Terminal geometry (key benchmarks):** 50 rows x 160 columns
- **Linked libraries (`otool -L build/tzt`):** `/usr/lib/libSystem.B.dylib` only

## Results (`./check.sh`, exit 0)

| Benchmark | Workload | Median | p99 / Worst | Budget | Status |
| --- | --- | ---: | ---: | ---: | --- |
| Startup to file on screen | 20 runs, 20,000-line `.odin` file (`line_0` visible) | 6.3 ms (spawn: 4.7 ms) | 10.7 ms worst | < 10.0 ms median | pass |
| Moving down (`j`) | 1,000 keys, 20,000-line file | 0.31 ms | 0.43 ms p99 | < 2.0 ms p99 | pass |
| Half-page scroll (`Ctrl-d`) | 300 keys, 20,000-line file | 0.37 ms | 0.42 ms p99 | < 2.0 ms p99 | pass |
| Typing (insert mode) | 1,040 keys, 20,000-line file | 0.29 ms | 0.33 ms p99 | < 2.0 ms p99 | pass |
| Jump ends of 10 MB line (`$` / `0`) | 1,000 keys, single 10 MB line | 0.30 ms | 0.76 ms p99 | < 2.0 ms p99 | pass |
| Typing in 10 MB line | 240 keys, single 10 MB line | 0.31 ms | 1.22 ms p99 | < 2.0 ms p99 | pass |
| Idle CPU | 1.5 s quiet wait | 0.0 s CPU | 0 bytes written | 0 wakeup | pass |

## With `lsp-auto on` (`ols` + `format-on-save on`)

Measured with `lsp .odin ols`, `set lsp-auto on`, `set format-on-save on` active against the same 20,000-line `.odin` file (`python3 scripts/e2e.py build/tzt`, exit 0, 0 failed):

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

- **Startup breakdown:** macOS `posix_spawn` + `dyld` + `libSystem.B.dylib` accounts for ~1.6 ms (warm cache) to ~4.7–7.9 ms (freshly compiled binary). In-process startup + first PTY frame is ~1.0–1.6 ms (`INITIAL_WAIT_MS :: 2` in [packages/host/host.odin](../packages/host/host.odin) avoids a redundant empty initial frame on fast local disk).
- **10 MB line jump optimization:** Short-circuiting `_reveal` in [packages/editor/draw.odin](../packages/editor/draw.odin) when `|row - top|` exceeds the segment-bounded visual window reduced `ends of a 10 MB line` from `0.43 ms` median / `1.26 ms` p99 to `0.30 ms` median / `0.76 ms` p99.
- **Re-run:** `./check.sh` (runs all laws, ASan unit tests, `-o:speed` build, and `scripts/e2e.py` last and alone so timings are not perturbed).
