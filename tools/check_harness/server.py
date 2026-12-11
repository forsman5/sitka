#!/usr/bin/env python3
"""Sitka check harness: run the headless Godot harness scripts in parallel and watch them in a browser.

    python tools/check_harness/server.py              # dashboard at http://127.0.0.1:3100
    python tools/check_harness/server.py --run        # no browser: run all checks, print a summary, exit 1 on failure

Godot is found from --godot, then SITKA_GODOT, then by looking for the console build in the repo's
parent folders, then `godot` on PATH. Standard library only.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import webbrowser
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
MANIFEST_PATH = HERE / "checks.json"
RESULTS_DIR = HERE / ".results"
LAST_RUN_PATH = RESULTS_DIR / "last_run.json"
GODOT_NAMES = ("Godot_v4.6.2-stable_win64_console.exe", "Godot_v4.6.2-stable_linux.x86_64", "godot")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
ERROR_LINE = re.compile(r"^\s*(SCRIPT ERROR|ERROR|USER ERROR|Parse Error):\s*(.*)")
CRASH_LINE = re.compile(r"(Program crashed with signal|CrashHandlerException|Dumping the backtrace)")
PASS_LINE = re.compile(r"\bPASS\b")
MAX_OUTPUT_LINES = 4000
ERROR_LOOP_LIMIT = 200
DONE_STATES = ("passed", "errors", "failed", "timeout", "crashed", "cancelled")


def find_godot(explicit: str | None) -> str | None:
    for candidate in (explicit, os.environ.get("SITKA_GODOT")):
        if candidate and Path(candidate).is_file():
            return str(Path(candidate).resolve())
    for folder in [REPO, *REPO.parents]:
        for name in GODOT_NAMES[:2]:
            if (folder / name).is_file():
                return str(folder / name)
    for name in ("godot", "godot4"):
        found = shutil.which(name)
        if found:
            return found
    return None


def git_info() -> dict:
    def git(*args):
        try:
            return subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True, timeout=10).stdout.strip()
        except Exception:
            return ""
    return {
        "branch": git("rev-parse", "--abbrev-ref", "HEAD"),
        "commit": git("rev-parse", "--short", "HEAD"),
        "dirty": bool(git("status", "--porcelain", "--untracked-files=no", "--", "scripts")),
    }


def doc_comment(text: str) -> str:
    """The script's leading ## comment, without its 'Run with:' instructions."""
    lines = []
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("extends") or stripped.startswith("class_name") or not stripped:
            if lines:
                break
            continue
        if not stripped.startswith("#"):
            break
        body = stripped.lstrip("#").strip()
        if re.match(r"(?i)^(run( it)? with|run:|\.\.[\\/]|godot)", body) or "--script" in body:
            break
        lines.append(body)
    text = " ".join(lines).strip()
    text = re.sub(r"\s*(Run( it)? with|Run)\s*:?\s*$", "", text, flags=re.I)  # trailing "Run with:" lead-in
    return re.sub(r"\s*:\s*$", ".", text)


class Harness:
    def __init__(self, godot: str | None, jobs: int):
        self.godot = godot
        self.jobs = jobs
        self.lock = threading.RLock()
        self.manifest: dict = {}
        self.categories: list = []
        self.checks: dict[str, dict] = {}
        self.results: dict[str, dict] = {}
        self.outputs: dict[str, list[str]] = {}
        self.run: dict | None = None
        self.cancel_event = threading.Event()
        self.procs: dict[str, subprocess.Popen] = {}
        self.history: dict[str, float] = {}
        self.log_dir = Path(tempfile.mkdtemp(prefix="sitka-checks-"))
        self.rescan()
        self._load_last_run()

    # ---------- discovery ----------
    def rescan(self) -> None:
        manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
        checks: dict[str, dict] = {}
        known = {c["id"] for c in manifest["categories"]}
        for folder in manifest["scan_dirs"]:
            for path in sorted((REPO / folder).glob("*.gd")):
                name = path.stem
                if any(name.startswith(p) for p in manifest.get("exclude_prefixes", [])):
                    continue
                text = path.read_text(encoding="utf-8", errors="replace")
                if not re.search(r"^extends\s+SceneTree\b", text, re.M):
                    continue  # fixtures, runner nodes and helpers are not entry points
                spec = manifest["checks"].get(name, {})
                kind = "measurement" if name.startswith("measure_") else "check"
                category = spec.get("category") or ("measurements" if kind == "measurement" else "uncategorized")
                if category not in known:
                    category = "uncategorized"
                rel = path.relative_to(REPO).as_posix()
                checks[rel] = {
                    "id": rel,
                    "name": name,
                    "path": rel,
                    "res": "res://" + rel,
                    "category": category,
                    "kind": kind,
                    "default": bool(spec.get("default", kind == "check" and category != "measurements")),
                    "timeout": int(spec.get("timeout", manifest.get("default_timeout", 600))),
                    "args": list(spec.get("args", [])),
                    "description": spec.get("description") or doc_comment(text),
                }
        with self.lock:
            self.manifest = manifest
            self.categories = manifest["categories"]
            self.checks = checks
            for check_id in checks:
                self.results.setdefault(check_id, {"status": "idle"})

    # ---------- persistence ----------
    def _load_last_run(self) -> None:
        try:
            data = json.loads(LAST_RUN_PATH.read_text(encoding="utf-8"))
        except Exception:
            return
        self.history = data.get("durations", {})
        for check_id, result in data.get("results", {}).items():
            if check_id in self.checks and result.get("status") in DONE_STATES:
                result["stale"] = True  # from an earlier server session
                self.results[check_id] = result
                self.outputs[check_id] = data.get("outputs", {}).get(check_id, [])
        if data.get("run"):
            self.run = {**data["run"], "active": False}

    def _save_last_run(self) -> None:
        RESULTS_DIR.mkdir(exist_ok=True)
        with self.lock:
            done = {k: v for k, v in self.results.items() if v.get("status") in DONE_STATES}
            data = {
                "run": self.run,
                "results": done,
                "durations": self.history,
                "outputs": {k: self.outputs.get(k, [])[-600:] for k in done},
            }
        LAST_RUN_PATH.write_text(json.dumps(data, indent=1), encoding="utf-8")

    # ---------- running ----------
    def start(self, ids: list[str], jobs: int | None = None) -> tuple[bool, str]:
        if not self.godot:
            return False, "Godot not found. Pass --godot PATH or set SITKA_GODOT."
        with self.lock:
            if self.run and self.run.get("active"):
                return False, "A run is already in progress."
            self.rescan()
            ids = [i for i in ids if i in self.checks]
            if not ids:
                return False, "No matching checks."
            if jobs:
                self.jobs = max(1, min(32, int(jobs)))
            self.cancel_event.clear()
            for check_id in ids:
                self.results[check_id] = {"status": "queued"}
                self.outputs[check_id] = []
            self.run = {
                "active": True,
                "ids": ids,
                "jobs": self.jobs,
                "started": time.time(),
                "ended": None,
                "phase": "starting",
                "git": git_info(),
            }
        threading.Thread(target=self._run_all, args=(ids,), daemon=True).start()
        return True, f"Started {len(ids)} checks."

    def cancel(self) -> None:
        self.cancel_event.set()
        with self.lock:
            procs = list(self.procs.values())
        for proc in procs:
            try:
                proc.kill()
            except Exception:
                pass

    def _ensure_import(self) -> None:
        if (REPO / ".godot" / "imported").is_dir() and (REPO / ".godot" / "global_script_class_cache.cfg").is_file():
            return
        with self.lock:
            self.run["phase"] = "importing (first run in this checkout)"
        subprocess.run([self.godot, "--headless", "--path", str(REPO), "--import"], cwd=REPO,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=900)

    def _run_all(self, ids: list[str]) -> None:
        try:
            self._ensure_import()
            with self.lock:
                self.run["phase"] = "running"
            # Longest-first keeps the slow sims from finishing alone at the end of the run.
            order = sorted(ids, key=lambda i: -self.history.get(i, 0.0))
            with ThreadPoolExecutor(max_workers=self.jobs) as pool:
                list(pool.map(self._run_one, order))
        finally:
            with self.lock:
                self.run["active"] = False
                self.run["ended"] = time.time()
                self.run["phase"] = "cancelled" if self.cancel_event.is_set() else "done"
            self._save_last_run()

    def _run_one(self, check_id: str) -> None:
        check = self.checks[check_id]
        if self.cancel_event.is_set():
            with self.lock:
                self.results[check_id] = {"status": "cancelled", "summary": "Run stopped before this check started."}
            return
        log_file = self.log_dir / (check["name"] + ".log")
        cmd = [self.godot, "--headless", "--path", str(REPO), "--log-file", str(log_file),
               "--script", check["res"], *check["args"]]
        started = time.time()
        with self.lock:
            self.results[check_id] = {"status": "running", "started": started}
        output = self.outputs[check_id] = []
        try:
            proc = subprocess.Popen(cmd, cwd=REPO, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, text=True, encoding="utf-8", errors="replace", bufsize=1)
        except OSError as exc:
            with self.lock:
                self.results[check_id] = {"status": "crashed", "summary": f"Could not start Godot: {exc}", "duration": 0}
            return
        with self.lock:
            self.procs[check_id] = proc

        repeats: dict[str, int] = {}
        looping = {"line": None}

        def pump():
            for raw in proc.stdout:
                line = ANSI.sub("", raw.rstrip("\r\n"))
                if ERROR_LINE.match(line):
                    repeats[line] = repeats.get(line, 0) + 1
                    if repeats[line] >= ERROR_LOOP_LIMIT and looping["line"] is None:
                        looping["line"] = line.strip()  # e.g. an error in _process every frame: it will never quit
                with self.lock:
                    output.append(line)
                    if len(output) > MAX_OUTPUT_LINES:
                        del output[200:len(output) - (MAX_OUTPUT_LINES - 200)]
                        output.insert(200, "... (output trimmed) ...")
        reader = threading.Thread(target=pump, daemon=True)
        reader.start()
        timed_out = False
        while proc.poll() is None:
            if self.cancel_event.is_set():
                proc.kill()
                break
            if looping["line"] is not None:
                proc.kill()
                break
            if time.time() - started > check["timeout"]:
                timed_out = True
                proc.kill()
                break
            time.sleep(0.2)
        proc.wait()
        reader.join(timeout=5)
        duration = time.time() - started
        with self.lock:
            self.procs.pop(check_id, None)
            result = self._classify(check, list(output), proc.returncode, timed_out, duration)
            if looping["line"] is not None:
                result.update(status="failed", summary=f"Killed: the same error repeated {ERROR_LOOP_LIMIT} times, "
                              f"so it would never finish: {looping['line']}"[:300])
            self.results[check_id] = result
            if result["status"] in ("passed", "errors", "failed"):
                self.history[check_id] = round(duration, 1)

    def _classify(self, check, lines, code, timed_out, duration) -> dict:
        ignore = self.manifest.get("ignore_error_patterns", [])
        errors = []
        for index, line in enumerate(lines):
            match = ERROR_LINE.match(line)
            if match and not any(p in line for p in ignore):
                errors.append({"line": index, "text": match.group(2).strip() or line.strip()})
        crashed = any(CRASH_LINE.search(line) for line in lines)
        pass_lines = [l.strip() for l in lines if PASS_LINE.search(l)]
        last = next((l.strip() for l in reversed(lines) if l.strip()), "")
        result = {"duration": round(duration, 1), "exit_code": code, "error_count": len(errors),
                  "error_lines": [e["line"] for e in errors[:50]], "ended": time.time()}
        if self.cancel_event.is_set() and not timed_out and code != 0:
            result.update(status="cancelled", summary="Stopped.")
        elif timed_out:
            result.update(status="timeout", summary=f"No result after {check['timeout']} s; killed. Last line: {last[:200]}")
        elif crashed:
            result.update(status="crashed", summary=(errors[0]["text"] if errors else "Godot crashed.")[:300])
        elif code != 0:
            result.update(status="failed", summary=(errors[0]["text"] if errors else f"Exit code {code}. Last line: {last}")[:300])
        elif errors:
            result.update(status="errors", summary=f"Exited 0 but logged {len(errors)} error(s): {errors[0]['text']}"[:300])
        else:
            result.update(status="passed", summary=(pass_lines[-1] if pass_lines else last)[:300])
        return result

    # ---------- views ----------
    def state(self) -> dict:
        with self.lock:
            checks = []
            for check in self.checks.values():
                result = dict(self.results.get(check["id"], {"status": "idle"}))
                if result.get("status") == "running":
                    result["elapsed"] = round(time.time() - result["started"], 1)
                    out = self.outputs.get(check["id"], [])
                    result["last_line"] = next((l for l in reversed(out) if l.strip()), "")[:200]
                result["typical"] = self.history.get(check["id"])
                checks.append({**check, "result": result})
            return {
                "godot": self.godot,
                "repo": str(REPO),
                "jobs": self.jobs,
                "git": git_info() if not (self.run and self.run.get("active")) else self.run.get("git"),
                "run": self.run,
                "now": time.time(),
                "categories": self.categories,
                "checks": checks,
            }

    def output(self, check_id: str) -> dict:
        with self.lock:
            return {"id": check_id, "lines": list(self.outputs.get(check_id, [])),
                    "result": self.results.get(check_id, {}),
                    "command": f'"{self.godot}" --headless --path . --script ' + self.checks.get(check_id, {}).get("res", "")}


def make_handler(harness: Harness):
    class Handler(BaseHTTPRequestHandler):
        timeout = 60

        def log_message(self, *args):
            pass

        def _send(self, status: int, body: bytes, content_type: str):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _json(self, data, status=200):
            self._send(status, json.dumps(data).encode("utf-8"), "application/json")

        def do_GET(self):
            url = urlparse(self.path)
            if url.path in ("/", "/index.html"):
                self._send(200, (HERE / "index.html").read_bytes(), "text/html; charset=utf-8")
            elif url.path == "/api/state":
                self._json(harness.state())
            elif url.path == "/api/output":
                check_id = parse_qs(url.query).get("id", [""])[0]
                self._json(harness.output(check_id))
            else:
                self._send(404, b"not found", "text/plain")

        def do_POST(self):
            # Plain-JSON POSTs only: a cross-site form can't send this content type without a preflight.
            if "application/json" not in (self.headers.get("Content-Type") or ""):
                return self._json({"ok": False, "message": "Expected application/json"}, 415)
            length = int(self.headers.get("Content-Length") or 0)
            try:
                body = json.loads(self.rfile.read(length) or b"{}")
            except json.JSONDecodeError:
                return self._json({"ok": False, "message": "Bad JSON"}, 400)
            path = urlparse(self.path).path
            if path == "/api/run":
                ok, message = harness.start(list(body.get("ids", [])), body.get("jobs"))
                self._json({"ok": ok, "message": message}, 200 if ok else 409)
            elif path == "/api/cancel":
                harness.cancel()
                self._json({"ok": True})
            elif path == "/api/rescan":
                harness.rescan()
                self._json({"ok": True})
            else:
                self._json({"ok": False, "message": "not found"}, 404)

    return Handler


def run_cli(harness: Harness, pattern: str | None, include_all: bool) -> int:
    ids = [c["id"] for c in harness.checks.values()
           if (include_all or c["default"]) and (not pattern or pattern in c["name"])]
    ok, message = harness.start(ids)
    print(message)
    if not ok:
        return 2
    printed = set()
    try:
        while True:
            time.sleep(0.5)
            state = harness.state()
            for check in state["checks"]:
                result = check["result"]
                if check["id"] in ids and check["id"] not in printed and result.get("status") in DONE_STATES:
                    printed.add(check["id"])
                    print(f"  {result['status'].upper():9} {result.get('duration', 0):7.1f}s  {check['name']}: {result.get('summary', '')}", flush=True)
            if not state["run"]["active"]:
                break
    except KeyboardInterrupt:
        harness.cancel()
        return 130
    results = [harness.results[i]["status"] for i in ids]
    counts = {s: results.count(s) for s in sorted(set(results))}
    print("Summary:", ", ".join(f"{n} {s}" for s, n in counts.items()))
    return 0 if all(s == "passed" for s in results) else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=3100)
    parser.add_argument("--godot", help="Path to the Godot console executable")
    parser.add_argument("--jobs", type=int, default=max(1, min(8, (os.cpu_count() or 2) // 2)),
                        help="Checks to run at once (default: half the cores, at most 8)")
    parser.add_argument("--run", action="store_true", help="Run checks without the dashboard and exit")
    parser.add_argument("--filter", help="With --run: only scripts whose name contains this text")
    parser.add_argument("--all", action="store_true", help="With --run: include measurements and other opt-in scripts")
    parser.add_argument("--no-browser", action="store_true", help="Don't open the dashboard in a browser")
    args = parser.parse_args()

    harness = Harness(find_godot(args.godot), args.jobs)
    if not harness.godot:
        print("warning: Godot not found; pass --godot PATH or set SITKA_GODOT", file=sys.stderr)
    if args.run:
        return run_cli(harness, args.filter, args.all)

    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(harness))
    url = f"http://127.0.0.1:{args.port}/"
    print(f"Sitka check harness: {url}  (Godot: {harness.godot}, {len(harness.checks)} scripts, jobs {harness.jobs})")
    if not args.no_browser:
        threading.Timer(0.5, lambda: webbrowser.open(url)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        harness.cancel()
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
