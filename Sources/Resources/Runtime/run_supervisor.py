"""3012 foreground runner. No shell PID guessing or killing by program name."""
import fcntl
import json
import os
from pathlib import Path
import selectors
import shutil
import signal
import subprocess
import sys
import time


def atomic_json(path, value):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value), encoding='utf-8')
    temporary.replace(path)


def descendants():
    """Linux subreaper also owns descendants that double-fork/setsid."""
    parents = {}
    if not Path('/proc').is_dir():
        return set()
    for path in Path('/proc').glob('[0-9]*/stat'):
        try:
            tail = path.read_text().rsplit(')', 1)[1].split()
            parents[int(path.parent.name)] = int(tail[1])
        except (OSError, ValueError, IndexError):
            pass
    owned = {os.getpid()}
    while True:
        added = {pid for pid, parent in parents.items() if parent in owned} - owned
        if not added:
            return owned - {os.getpid()}
        owned |= added


def cleanup_inputs(root):
    shutil.rmtree(root / 'project', ignore_errors=True)
    for name in ('stdin', 'request.json'):
        (root / name).unlink(missing_ok=True)


def read_status(root):
    status_path = root / 'status.json'
    if not status_path.exists():
        return None
    try:
        parsed = json.loads(status_path.read_text())
        return parsed if isinstance(parsed, dict) else None
    except (OSError, ValueError):
        return None


def run(root):
    with (root / 'supervisor.lock').open('a') as lock_file:
        fcntl.flock(lock_file, fcntl.LOCK_EX)
        lock_file.write(f'{os.getpid()}\n')
        lock_file.flush()
        try:
            stopped = []
            for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
                signal.signal(sig, lambda *_: stopped.append(True))
            process = None
            output = bytearray()
            truncated = False
            reason = 'exited'
            returncode = 1
            selector = selectors.DefaultSelector()
            try:
                # A child escaping its process group is adopted here on Linux, not by init.
                if sys.platform.startswith('linux'):
                    import ctypes
                    libc = ctypes.CDLL(None, use_errno=True)
                    libc.prctl.argtypes = [ctypes.c_int, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong]
                    libc.prctl.restype = ctypes.c_int
                    if libc.prctl(36, 1, 0, 0, 0) != 0:
                        raise RuntimeError('Linux child subreaper is required')
                request = json.loads((root / 'request.json').read_text())
                deadline = time.monotonic() + max(0.1, min(float(request['timeout']), 180))
                lease = max(0.5, min(float(request.get('lease', 20)), 60))
                if (root / 'cancel').exists():
                    reason = 'stopped'
                    returncode = 130
                else:
                    with (root / 'stdin').open('rb') as source:
                        process = subprocess.Popen(['/bin/sh', '-c', request['command']], cwd=root / 'project',
                            stdin=source, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
                    os.set_blocking(process.stdout.fileno(), False)
                    selector.register(process.stdout, selectors.EVENT_READ)
                    while True:
                        for key, _ in selector.select(0.04):
                            try:
                                data = os.read(key.fd, 65536)
                            except BlockingIOError:
                                continue
                            if data:
                                room = 262144 - len(output)
                                output.extend(data[:room])
                                truncated |= len(data) > room
                            else:
                                selector.unregister(key.fileobj)
                        if stopped or (root / 'cancel').exists():
                            reason = 'stopped'
                            break
                        if time.monotonic() >= deadline:
                            reason = 'timeout'
                            break
                        try:
                            expired = time.time() - (root / 'lease').stat().st_mtime > lease
                        except FileNotFoundError:
                            expired = True
                        if expired:
                            reason = 'disconnected'
                            break
                        if process.poll() is not None:
                            # Drain remaining buffered pipe bytes with a hard bound so background writers cannot spin forever.
                            if selector.get_map():
                                fd = process.stdout.fileno()
                                for _ in range(64):
                                    if stopped or (root / 'cancel').exists() or time.monotonic() >= deadline:
                                        break
                                    try:
                                        data = os.read(fd, 65536)
                                    except BlockingIOError:
                                        break
                                    if not data:
                                        break
                                    room = 262144 - len(output)
                                    output.extend(data[:room])
                                    truncated |= len(data) > room
                                    if truncated:
                                        break
                            break
                    returncode = process.poll()
            finally:
                if process is not None:
                    # Always clean children, including a background child of a successful shell.
                    pgid_gone = False
                    def pgid_alive():
                        nonlocal pgid_gone
                        if pgid_gone:
                            return False
                        try:
                            os.killpg(process.pid, 0)
                            return True
                        except (ProcessLookupError, PermissionError):
                            pgid_gone = True
                            return False
                    def terminate(sig):
                        nonlocal pgid_gone
                        if not pgid_gone:
                            try:
                                os.killpg(process.pid, sig)
                            except (ProcessLookupError, PermissionError):
                                pgid_gone = True
                        for pid in descendants():
                            try:
                                os.kill(pid, sig)
                            except (ProcessLookupError, PermissionError):
                                pass
                    terminate(signal.SIGTERM)
                    grace = time.monotonic() + 0.3
                    while time.monotonic() < grace:
                        if process.returncode is None:
                            process.poll()
                        if process.returncode is not None:
                            try:
                                while os.waitpid(-1, os.WNOHANG)[0] > 0:
                                    pass
                            except ChildProcessError:
                                pass
                            if not descendants() and not pgid_alive():
                                break
                        time.sleep(0.02)
                    if process.returncode is None or descendants() or pgid_alive():
                        terminate(signal.SIGKILL)
                    if process.returncode is None:
                        process.wait()
                    # Reap adopted orphans and wait for process group teardown before acknowledgment.
                    reap_deadline = time.monotonic() + 5.0
                    while time.monotonic() < reap_deadline:
                        has_children = True
                        try:
                            pid, _ = os.waitpid(-1, os.WNOHANG)
                            if pid > 0:
                                continue
                        except ChildProcessError:
                            has_children = False
                        if not has_children and not descendants() and not pgid_alive():
                            break
                        terminate(signal.SIGKILL)
                        time.sleep(0.02)
                selector.close()
                if process is not None and process.stdout is not None:
                    process.stdout.close()
                # Delete the source/input before publishing the completion acknowledgment.
                cleanup_inputs(root)
            code = {'stopped': 130, 'timeout': 124, 'disconnected': 125}.get(reason, returncode)
            atomic_json(root / 'status.json', dict(state='finished', reason=reason, exitCode=code,
                output=output.decode('utf-8', errors='replace') + ('\n[Output truncated at 256 KiB]' if truncated else '')))
        except Exception as error:
            atomic_json(root / 'status.json', dict(state='finished', reason='error', exitCode=1, output=str(error)))


def main():
    action, directory = sys.argv[1:3]
    root = Path(directory)
    if action == 'run':
        try:
            run(root)
        except Exception as error:
            atomic_json(root / 'status.json', dict(state='finished', reason='error', exitCode=1, output=str(error)))
    elif action in ('poll', 'cancel'):
        if action == 'cancel':
            (root / 'cancel').touch()
        (root / 'lease').touch()
        status = read_status(root)
        if status is not None and status.get('state') != 'running':
            print(json.dumps(status))
            return
        lock_path = root / 'supervisor.lock'
        started = False
        try:
            started = lock_path.exists() and lock_path.stat().st_size > 0
        except OSError:
            started = False
        if started or (status is not None and status.get('state') == 'running'):
            with lock_path.open('a') as lock_file:
                try:
                    fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    print(json.dumps(status) if status is not None else '{"state":"running"}')
                    return
                status = read_status(root)
                if status is not None and status.get('state') != 'running':
                    print(json.dumps(status))
                    return
                cleanup_inputs(root)
                cancelled = action == 'cancel' or (root / 'cancel').exists()
                recovered = dict(
                    state='finished',
                    reason='stopped' if cancelled else 'error',
                    exitCode=130 if cancelled else 1,
                    output='Supervisor exited unexpectedly (process terminated or OOM-killed).'
                )
                atomic_json(root / 'status.json', recovered)
                print(json.dumps(recovered))
                return
        print('{"state":"running"}')
    else:
        raise ValueError('Unknown operation')


if __name__ == '__main__':
    main()
