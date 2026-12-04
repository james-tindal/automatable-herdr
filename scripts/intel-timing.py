#!/usr/bin/env python3
import json
import os
import pathlib
import socket
import subprocess
import tempfile
import threading
import time

APP = str(pathlib.Path('artifacts/herdr-app').resolve())
REPEATS = int(os.environ.get('REPEATS', '300'))
CASES = ('immediate', 'after-ready')

with open('intel-timing.jsonl', 'w', buffering=1) as output:
    for iteration in range(1, REPEATS + 1):
        for case in (CASES if iteration % 2 else CASES[::-1]):
            with tempfile.TemporaryDirectory(prefix='herdr-intel-') as directory:
                root = pathlib.Path(directory)
                socket_path = str(root / 'agent.sock')
                log_path = root / 'app.log'
                env = dict(os.environ, GPUI_AGENT_SOCKET=socket_path, HERDR_APP_HOME=str(root / 'home'))
                started = time.monotonic_ns()
                wall_start = time.time_ns()
                record = {'iteration': iteration, 'case': case, 'start_wall_ns': wall_start}
                with open(log_path, 'w+') as log:
                    process = subprocess.Popen([APP], env=env, stdout=log, stderr=subprocess.STDOUT)
                    completed = threading.Event()
                    def capture_stall():
                        if completed.wait(5):
                            return
                        record['stall_sample_started_ms'] = (time.monotonic_ns() - started) / 1e6
                        try:
                            sample = subprocess.run(['sample', str(process.pid), '2', '10'], capture_output=True, text=True, timeout=15)
                            record['sample_returncode'] = sample.returncode
                            record['sample_stdout'] = sample.stdout
                            record['sample_stderr'] = sample.stderr
                        except Exception as error:
                            record['sample_error'] = repr(error)
                    sampler = threading.Thread(target=capture_stall)
                    sampler.start()
                    try:
                        deadline = time.monotonic() + 90
                        while not os.path.exists(socket_path):
                            if process.poll() is not None:
                                raise RuntimeError(f'app exited before socket: {process.returncode}')
                            if time.monotonic() >= deadline:
                                raise TimeoutError('socket not created within 90 seconds')
                            time.sleep(0.01)
                        record['socket_ms'] = (time.monotonic_ns() - started) / 1e6
                        if case == 'after-ready':
                            while True:
                                if 'HERDR_TIMING gpui_ready ' in log_path.read_text(errors='replace'):
                                    break
                                if process.poll() is not None:
                                    raise RuntimeError(f'app exited before readiness: {process.returncode}')
                                if time.monotonic() >= deadline:
                                    raise TimeoutError('GPUI not ready within 90 seconds')
                                time.sleep(0.01)
                            record['ready_observed_ms'] = (time.monotonic_ns() - started) / 1e6
                        with socket.socket(socket.AF_UNIX) as connection:
                            connection.settimeout(90)
                            connection.connect(socket_path)
                            record['connected_ms'] = (time.monotonic_ns() - started) / 1e6
                            stream = connection.makefile('rwb')
                            sent = time.monotonic_ns()
                            record['request_wall_ns'] = time.time_ns()
                            stream.write(b'{"cmd":"windows"}\n')
                            stream.flush()
                            line = stream.readline()
                            record['response_ms'] = (time.monotonic_ns() - sent) / 1e6
                            if not line:
                                raise RuntimeError('EOF waiting for windows response')
                            record['response'] = json.loads(line)
                            if 'ok' not in record['response']:
                                raise RuntimeError(f'windows request failed: {record["response"]}')
                            record['total_ms'] = (time.monotonic_ns() - started) / 1e6
                    except Exception as error:
                        record['error'] = repr(error)
                    finally:
                        completed.set()
                        sampler.join()
                        if process.poll() is None:
                            process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
                        record['returncode'] = process.returncode
                        log.seek(0)
                        record['app_log'] = log.read()
                output.write(json.dumps(record) + '\n')
        if iteration % 10 == 0:
            print(f'completed {iteration}/{REPEATS} per scenario', flush=True)
