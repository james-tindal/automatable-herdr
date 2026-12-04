#!/usr/bin/env python3
"""Run repeated socket startup probes against an existing Herdr binary."""
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import time

APP = os.environ.get("APP", "/tmp/herdr-diagnostics/herdr-app")
REPEATS = int(os.environ.get("REPEATS", "3"))
CASES = ["immediate-windows", "hello-then-windows", "delayed-windows", "cli"]


def emit(event, **fields):
    print(json.dumps({"time": time.time(), "event": event, **fields}), flush=True)


def main():
    if not os.path.isfile(APP) or not os.access(APP, os.X_OK):
        raise RuntimeError(f"App is missing or not executable: {APP}")
    for case in CASES:
        for iteration in range(1, REPEATS + 1):
            with tempfile.TemporaryDirectory(prefix="herdr-probe-") as directory:
                sock_path = str(pathlib.Path(directory) / "agent.sock")
                env = dict(os.environ, GPUI_AGENT_SOCKET=sock_path)
                started = time.monotonic()
                process = subprocess.Popen([APP], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                emit("process-start", case=case, iteration=iteration, pid=process.pid)
                try:
                    deadline = started + 60
                    while not os.path.exists(sock_path):
                        if process.poll() is not None:
                            raise RuntimeError(f"Herdr exited before socket appeared: {process.returncode}")
                        if time.monotonic() >= deadline:
                            raise TimeoutError("Herdr agent socket did not appear")
                        time.sleep(0.01)
                    emit("socket-appeared", case=case, iteration=iteration, elapsed_ms=round((time.monotonic()-started)*1000, 3))
                    with socket.socket(socket.AF_UNIX) as connection:
                        connection.settimeout(15)
                        connect_start = time.monotonic()
                        connection.connect(sock_path)
                        emit("socket-connected", case=case, iteration=iteration, elapsed_ms=round((time.monotonic()-connect_start)*1000, 3))
                        stream = connection.makefile("rwb")

                        def request(command):
                            sent = time.monotonic()
                            stream.write((json.dumps(command)+"\n").encode())
                            stream.flush()
                            line = stream.readline()
                            received = time.monotonic()
                            if not line:
                                raise RuntimeError(f"EOF waiting for {command}")
                            response = json.loads(line)
                            emit("response", case=case, iteration=iteration, command=command, elapsed_ms=round((received-sent)*1000, 3), response=response)
                            if "ok" not in response:
                                raise RuntimeError(f"Agent request failed: {response}")
                            return response["ok"]

                        if case == "cli":
                            connection.shutdown(socket.SHUT_WR)
                            emit("cli-close", case=case, iteration=iteration)
                        else:
                            if case == "hello-then-windows":
                                request({"cmd": "hello"})
                            elif case == "delayed-windows":
                                time.sleep(2)
                            windows = request({"cmd": "windows"})
                            emit("windows-result", case=case, iteration=iteration, windows=windows)
                finally:
                    process.terminate()
                    try:
                        output, _ = process.communicate(timeout=10)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        output, _ = process.communicate()
                    if output:
                        emit("app-output", case=case, iteration=iteration, output=output[-12000:])
                    emit("process-exit", case=case, iteration=iteration, returncode=process.returncode)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        emit("probe-error", error=repr(error))
        raise
