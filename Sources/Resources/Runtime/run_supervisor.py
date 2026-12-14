"""3012 foreground runner. No shell PID guessing or killing by program name."""
import ctypes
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


def run(root):
    # A child escaping its process group is adopted here on Linux, not by init.
    if sys.platform.startswith('linux'):
        if ctypes.CDLL(None, use_errno=True).prctl(36, 1, 0, 0, 0) != 0:
            raise RuntimeError('Linux child subreaper is required')
    request = json.loads((root / 'request.json').read_text())
    deadline = time.monotonic() + max(0.1, min(float(request['timeout']), 180))
    lease = max(0.5, min(float(request.get('lease', 20)), 60))
    stopped = []
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, lambda *_: stopped.append(True))
    process = None
    output = bytearray()
    truncated = False
    reason = 'exited'
    selector = selectors.DefaultSelector()
    try:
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
                    # Drain all remaining buffered pipe bytes before closing stdout.
                    if selector.get_map():
                        fd = process.stdout.fileno()
                        while True:
                            try:
                                data = os.read(fd, 65536)
                            except BlockingIOError:
                                break
                            if not data:
                                break
                            room = 262144 - len(output)
                            output.extend(data[:room])
                            truncated |= len(data) > room
                    break
            returncode = process.poll()
    finally:
        if process is not None:
            # Always clean children, including a background child of a successful shell.
            def terminate(sig):
                try:
                    os.killpg(process.pid, sig)
                except ProcessLookupError:
                    pass
                for pid in descendants():
                    try:
                        os.kill(pid, sig)
                    except ProcessLookupError:
                        pass
            terminate(signal.SIGTERM)
            grace = time.monotonic() + 0.3
            while time.monotonic() < grace:
                process.poll()
                time.sleep(0.02)
            terminate(signal.SIGKILL)
            process.wait()
            # Reap adopted orphans. Keep the acknowledgment pending until none remain.
            reap_deadline = time.monotonic() + 5.0
            while time.monotonic() < reap_deadline:
                try:
                    pid, _ = os.waitpid(-1, os.WNOHANG)
                    if pid == 0:
                        terminate(signal.SIGKILL)
                        time.sleep(0.02)
                    else:
                        continue
                except ChildProcessError:
                    break
            selector.close()
            process.stdout.close()
        # Delete the source/input before publishing the completion acknowledgment.
        shutil.rmtree(root / 'project', ignore_errors=True)
        for name in ('stdin', 'request.json'):
            (root / name).unlink(missing_ok=True)
    code = {'stopped': 130, 'timeout': 124, 'disconnected': 125}.get(reason, returncode)
    atomic_json(root / 'status.json', dict(state='finished', reason=reason, exitCode=code,
        output=output.decode('utf-8', errors='replace') + ('\n[Output truncated at 256 KiB]' if truncated else '')))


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
        print((root / 'status.json').read_text() if (root / 'status.json').exists() else '{"state":"running"}')
    else:
        raise ValueError('Unknown operation')


if __name__ == '__main__':
    main()
