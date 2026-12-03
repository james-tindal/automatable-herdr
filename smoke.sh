#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="${APP:-$ROOT/artifacts/herdr-app}"
LOG="${LOG:-$ROOT/smoke.log}"
[[ -x "$APP" ]] || { echo "App is missing or not executable: $APP" >&2; exit 1; }
python3 - "$APP" "$LOG" <<'PY'
import json, os, pathlib, socket, subprocess, sys, tempfile, time

app, log = sys.argv[1:]
with tempfile.TemporaryDirectory(prefix="herdr-smoke-") as work, open(log, "w") as output:
    path = str(pathlib.Path(work) / "agent.sock")
    env = dict(os.environ, GPUI_AGENT_SOCKET=path)
    process = subprocess.Popen([app], env=env, stdout=output, stderr=subprocess.STDOUT)
    try:
        deadline = time.monotonic() + 60
        while not os.path.exists(path):
            if process.poll() is not None:
                raise RuntimeError(f"Herdr exited during startup with status {process.returncode}; see {log}")
            if time.monotonic() >= deadline:
                raise TimeoutError(f"Herdr agent socket did not appear; see {log}")
            time.sleep(0.1)
        with socket.socket(socket.AF_UNIX) as connection:
            connection.settimeout(10)
            connection.connect(path)
            stream = connection.makefile("rwb")
            def request(value):
                for _ in range(10):
                    stream.write((json.dumps(value) + "\n").encode())
                    stream.flush()
                    response = json.loads(stream.readline())
                    if "ok" in response:
                        return response["ok"]
                    if response.get("error", {}).get("kind") != "warming":
                        raise RuntimeError(f"Agent request failed: {response}")
                    time.sleep(0.1)
                raise TimeoutError(f"Agent did not finish warming: {value}")
            while True:
                windows = request({"cmd": "windows"})
                if windows:
                    break
                if process.poll() is not None:
                    raise RuntimeError(f"Herdr exited during startup with status {process.returncode}; see {log}")
                if time.monotonic() >= deadline:
                    raise TimeoutError(f"Herdr did not open a window; see {log}")
                time.sleep(0.1)
            tree = request({"cmd": "tree", "window": windows[0]["window"]})
            if not isinstance(tree["nodes"], list) or not isinstance(tree["texts"], list):
                raise RuntimeError(f"Invalid agent tree: {tree}")
            print(json.dumps(tree))
    finally:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
PY
