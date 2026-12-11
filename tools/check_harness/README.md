# Check harness

A local dashboard that runs the headless harness scripts in `scripts/sim/harness/` and `scripts/valley/harness/`, each in its own headless Godot, several at once, and shows the results live.

```powershell
python tools/check_harness/server.py            # opens http://127.0.0.1:3100
python tools/check_harness/server.py --run      # no browser: run all checks, print results, exit 1 if any fail
python tools/check_harness/server.py --run --filter valley
```

Godot is found from `--godot PATH`, then `SITKA_GODOT`, then the console build in any parent folder of the repo, then `godot` on `PATH`. A checkout with no `.godot/` import cache is imported once before the first run.

## What it runs

Every `extends SceneTree` script in the scan folders. `capture_*` and `perf_*` are skipped (they need a real renderer). `checks.json` assigns categories, timeouts and arguments; a new script that isn't listed still runs, under **Uncategorized**. Scripts marked `"default": false` (measurements, long runs) are left out of **Run all checks** but can be run on their own or by selecting them.

## Result states

| State | Meaning |
|---|---|
| Pass | Exit code 0 and no errors logged |
| Errors | Exit code 0, but the output has `ERROR:` / `SCRIPT ERROR:` lines (shutdown leak noise is ignored, see `ignore_error_patterns`) |
| Fail | Non-zero exit code, or killed because the same error repeated 200 times (an error every frame means it would never quit) |
| Timeout | Still running after its timeout (default 600 s); killed |
| Crash | Godot crashed |

Each check writes its own `--log-file`, so parallel runs don't share `user://logs`. The last run's results, durations (used for the time-left estimate) and output tails are kept in `tools/check_harness/.results/` (gitignored).

The server only listens on 127.0.0.1 and only accepts JSON POSTs.
