#!/usr/bin/env python3
"""engine.py start|wait|status|stop|command <local-q4|local-q38> [--port N]

One isolated engine for a bake-off candidate, with the benchmark harness's own command (the flags the
plan fixes), stopped by the pid it recorded. It writes under the bake-off directory only, except Splash's
own lock and serve record under ~/Library/Application Support/Splash/runtime, which the launcher keeps
there whatever SPLASH_DATA_DIR is (the harness's instances write the same record). python3 -I.
"""
import argparse
import json
import os
import shlex
import signal
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, "/Volumes/ssd/ai/bench/scripts")
import benchlib as L  # noqa: E402

BAKEOFF = Path(os.environ.get("ZG_BENCH_BAKEOFF_DIR", "/Volumes/ssd/ai/zgate-work/auto-mode-plan/bakeoff"))
RUN = BAKEOFF / "run"
CANDIDATES = {"local-q4": ("q4-gguf-q8-bf16-inco", 19290), "local-q38": ("q38-gguf-q8-bf16", 19291)}
# The harness's arm for Qwen 4 still names the benchmark's own folder, which keeps a draft's config only:
# the checkpoints moved to the models folder on 2026-12-16. A candidate not named here keeps its arm's path.
DRAFTS = {"local-q4": "/Volumes/ssd/llm-models/Qwen4-35B-A3B/DFlash2"}
MAX_CONTEXT = 32768


def command(candidate, port):
    """The harness's command (benchlib.Instance.command) with the plan's --max-context and no mmproj."""
    arm = dict(L.load_arms()[0][CANDIDATES[candidate][0]])
    arm["draft"] = DRAFTS.get(candidate, arm["draft"])
    for key in ("target", "draft"):
        if not Path(arm[key]).exists():
            raise SystemExit(f"{candidate}: {key} does not exist")
    return [L.SPLASH, "serve", "--model", arm["served_name"], "--model-dir", arm["target"],
            "--draft-model", arm["draft"], "--offline", "--host", "127.0.0.1", "--port", str(port),
            "--no-webui", "--max-context", str(MAX_CONTEXT), "--kv-format", arm["kv_format"],
            "--max-concurrent-requests", "4"]


def command_line(candidate, port):
    print(" ".join(shlex.quote(part) for part in command(candidate, port)))


def environment(tmpdir):
    """The harness's isolation (benchlib.child_env), the data directory under the bake-off directory."""
    env = {key: os.environ[key] for key in ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "SHELL")
           if key in os.environ}
    env.update({"SPLASH_DATA_DIR": str(tmpdir / "splash-data"), "HF_HOME": str(L.HF_CACHE), "HF_HUB_OFFLINE": "1",
                "TMPDIR": str(tmpdir), "PYTHONDONTWRITEBYTECODE": "1", "HF_HUB_DISABLE_TELEMETRY": "1"})
    return env


def pid_file(candidate):
    return RUN / f"{candidate}.pid"


def start(candidate, port):
    if pid_file(candidate).exists():
        raise SystemExit(f"{candidate}: {pid_file(candidate)} exists: engine.py stop {candidate} first")
    if port < L.PORT_BASE or port in L.FORBIDDEN_PORTS or port - L.PORT_BASE < len(L.load_arms()[1]):
        raise SystemExit(f"{candidate}: port {port} is not above the harness's own ports ({L.PORT_BASE}+)")
    if L.port_open(port):
        raise SystemExit(f"{candidate}: port {port} is already in use")
    tmpdir = RUN / candidate / "tmp"
    for directory in (tmpdir, BAKEOFF):
        directory.mkdir(parents=True, exist_ok=True)
    cmd = command(candidate, port)
    with open(RUN / f"{candidate}.log", "ab") as log:
        proc = subprocess.Popen(cmd, cwd=str(BAKEOFF), env=environment(tmpdir), stdout=log,
                                stderr=subprocess.STDOUT, start_new_session=True)
    L.save_json(pid_file(candidate), {"candidate": candidate, "pid": proc.pid, "port": port,
                                      "started": L.now_iso(), "command": cmd})
    print(f"started {candidate}: pid {proc.pid}, port {port}, log {RUN / f'{candidate}.log'}")


def wait(candidate, port, timeout=1500):
    """Waits for /status to answer and for /v1/models to list the model (the harness's own readiness test)."""
    base, started = f"http://127.0.0.1:{port}", time.monotonic()
    while time.monotonic() - started < timeout:
        if not L.group_alive(json.loads(pid_file(candidate).read_text())["pid"]):
            raise SystemExit(f"{candidate}: the engine exited; see {RUN / f'{candidate}.log'}")
        try:
            status, _ = L.http(base, "GET", "/status", timeout=10)
            models, _ = L.http(base, "GET", "/v1/models", timeout=10)
        except (L.HttpError, OSError, ValueError):
            status, models = None, None
        if status is not None and models and models.get("data"):
            L.save_json(RUN / f"{candidate}-status.json", status)
            print(f"ready after {time.monotonic() - started:.1f} s: {models['data'][0].get('id', candidate)}; "
                  f"/status saved to {RUN / f'{candidate}-status.json'}")
            return 0
        time.sleep(2)
    raise SystemExit(f"{candidate}: not ready after {timeout} s")


def status(candidate, port):
    if not pid_file(candidate).exists():
        print(f"{candidate}: no pid file")
    elif L.group_alive(json.loads(pid_file(candidate).read_text())["pid"]):
        print(f"{candidate}: running, pid {json.loads(pid_file(candidate).read_text())['pid']}")
    else:
        print(f"{candidate}: not running (a stale pid file)")
    return 0


def stop(candidate, port):
    """Stops exactly what start() recorded: the process group whose pgid is the recorded pid."""
    if not pid_file(candidate).exists():
        print(f"{candidate}: no pid file; nothing to stop")
        return 0
    pid = json.loads(pid_file(candidate).read_text())["pid"]
    for sig, grace in ((signal.SIGTERM, 60), (signal.SIGKILL, 10)):
        if not L.group_alive(pid):
            break
        try:
            os.killpg(pid, sig)
        except ProcessLookupError:
            break
        except PermissionError:
            pass
        deadline = time.monotonic() + grace
        while time.monotonic() < deadline and L.group_running(pid):
            time.sleep(0.5)
    if L.group_running(pid):
        raise SystemExit(f"{candidate}: pid {pid} still runs after SIGKILL; the pid file is kept")
    pid_file(candidate).unlink()
    print(f"stopped {candidate}: pid {pid}")
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="Starts, waits for and stops one isolated bake-off engine.")
    parser.add_argument("action", choices=("start", "wait", "status", "stop", "command"))
    parser.add_argument("candidate", choices=sorted(CANDIDATES))
    parser.add_argument("--port", type=int)
    args = parser.parse_args(argv)
    port = args.port or CANDIDATES[args.candidate][1]
    return {"start": start, "wait": wait, "status": status, "stop": stop, "command": command_line}[args.action](
        args.candidate, port) or 0


if __name__ == "__main__":
    sys.exit(main())
