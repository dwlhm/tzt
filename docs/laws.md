# The four laws

No exceptions list. `./check.sh` runs every checker, and `scripts/laws.py --prove`
breaks each law on purpose in a copy of the source to show that its checker notices.

| Law | What it means here | Checker |
| --- | --- | --- |
| Performance | A key is answered with a complete frame in under 2 ms (p99). A file is on screen within 10 ms of the process starting. Nothing runs while nothing happens. | `scripts/e2e.py` |
| Architecture | Packages import only what the table in `scripts/laws.py` allows. A feature never imports another feature. Only the host talks to the terminal. | `scripts/laws.py` |
| Flexibility | The kernel (`packages/editor`) does not know what a file, a directory or Vim is. Everything a shipped feature does is possible from outside through the same public API. | `packages/editor/tests` (an editor made only of foreign features) and `scripts/laws.py` |
| No repetition | Knowledge is written once. A run of 60 tokens with the same shape may appear only once. Lines that merely look alike, such as `if err != nil`, are fine. | `scripts/laws.py` |
