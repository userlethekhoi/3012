"""Actual processes, not a mock of signals. Commands come from the Swift app code."""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

report = json.loads(Path(sys.argv[1]).read_text())
worker = Path('Sources/Resources/Runtime/run_supervisor.py').resolve()
passed, skipped = [], []


def exercise(command, *, files=None, stop=False, timeout=30, lease=20, abandon=False, precancel=False, ready=False):
    with tempfile.TemporaryDirectory(prefix="3012 stop's ") as tmp:
        root = Path(tmp)
        (root / 'project').mkdir()
        for name, text in (files or {}).items():
            (root / 'project' / name).write_text(text)
        shutil.copyfile(worker, root / 'supervisor.py')
        (root / 'stdin').write_text('42\n')
        (root / 'request.json').write_text(json.dumps(dict(command=command, timeout=timeout, lease=lease)))
        if precancel:
            (root / 'cancel').touch()
        # Generated quoting remains intact: replace the quoted directory by a quoted actual path.
        quoted = "'" + tmp.replace("'", "'\\''") + "'"
        original = "'" + report['directory'].replace("'", "'\\''") + "'"
        def ctl(name):
            return json.loads(subprocess.check_output(['/bin/sh', '-c', report[name].replace(original, quoted)], timeout=15))
        subprocess.run(['/bin/sh', '-c', report['launch'].replace(original, quoted)], check=True, timeout=15)
        started = time.monotonic()
        if ready:
            until = started + 45
            last_poll = 0.0
            while not (root / 'project' / 'ready').exists():
                now = time.monotonic()
                assert now < until, ('runtime never reached infinite loop', command)
                if now - last_poll >= 0.5:
                    observed = ctl('poll')
                    last_poll = time.monotonic()
                    assert observed['state'] != 'finished', ('unexpected early exit', command, observed)
                time.sleep(0.05)
        pids = []
        if (root / 'project' / 'pids').exists():
            pids = [int(n) for n in (root / 'project' / 'pids').read_text().split()]
        stop_at = time.monotonic()
        if stop:
            ctl('cancel')
        until = time.monotonic() + 8
        while True:
            if abandon:
                status = json.loads((root / 'status.json').read_text()) if (root / 'status.json').exists() else {'state': 'running'}
            else:
                status = ctl('poll')
            if status['state'] == 'finished':
                break
            assert time.monotonic() < until, ('stuck without cleanup acknowledgment', command)
            time.sleep(0.05)
        assert not (root / 'project').exists(), 'source must be removed before acknowledgment'
        for pid in pids:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                continue
            raise AssertionError(('child still exists after acknowledgment', pid))
        if stop:
            assert status['exitCode'] == 130 and status['reason'] == 'stopped'
            assert time.monotonic() - stop_at < 4, 'Stop too slow'
        return status


for case in report['cases']:
    if any(not shutil.which(x) for x in case['runtimes']):
        skipped.append(case['language'])
        continue
    exercise(case['command'], files={case['entry']: case['code']}, stop=True, ready=True, timeout=90)
    assert exercise("printf 'rerun42'", timeout=3)['output'] == 'rerun42'
    passed.append(case['language'])
    print('PASS real runtime Stop/rerun:', case['language'], flush=True)

for _ in range(12):
    exercise('while :; do :; done', stop=True)
    assert exercise("printf 42")['exitCode'] == 0
assert exercise('while :; do :; done', timeout=0.2)['exitCode'] == 124
assert exercise('while :; do :; done', lease=0.5, abandon=True)['exitCode'] == 125
assert exercise('touch SHOULD_NOT_START', precancel=True)['exitCode'] == 130
assert exercise('printf fail; exit 7')['exitCode'] == 7
fast_large = exercise("python3 -c 'import sys; sys.stdout.write(\"a\"*150000 + \"END_MARKER_150K\\n\")'")
assert fast_large['exitCode'] == 0 and fast_large['output'].endswith('END_MARKER_150K\n'), fast_large['output'][-80:]
assert exercise("python3 -c 'print(\"x\"*600000)' ")['output'].endswith('[Output truncated at 256 KiB]')
# Cross-platform (macOS + Linux): kill TERM-resistant child and detached background child in the same process group.
pgid_child = (
    "import os,signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); "
    "open('pids','w').write(str(os.getpid())); open('ready','w').close(); time.sleep(90)"
)
pgid_parent = (
    "import subprocess,signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); "
    "subprocess.Popen(['python3','-c'," + repr(pgid_child) + "]); time.sleep(90)"
)
exercise('python3 main.py', files={'main.py': pgid_parent}, stop=True, ready=True)
# Normal shell exit must also clean a detached background child left in the same process group.
pgid_bg_status = exercise(
    "python3 -c " + shlex.quote(pgid_child) + " >/dev/null 2>&1 & "
    "while [ ! -f ready ]; do sleep 0.02; done; sleep 0.2",
    ready=True,
)
assert pgid_bg_status['exitCode'] == 0
# Kill TERM-resistant descendants and a child that escapes the session (Linux subreaper).
if sys.platform.startswith('linux'):
    child = "import os,signal,time; os.setsid(); signal.signal(signal.SIGTERM,signal.SIG_IGN); open('pids','w').write(str(os.getpid())); open('ready','w').close(); time.sleep(90)"
    parent = "import subprocess,signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); subprocess.Popen(['python3','-c'," + repr(child) + "]); time.sleep(90)"
    exercise('python3 main.py', files={'main.py': parent}, stop=True, ready=True)
    # Normal shell exit must also clean a detached background child.
    status = exercise("python3 -c " + __import__('shlex').quote(child) + " >/dev/null 2>&1 & sleep .5", ready=True)
    assert status['exitCode'] == 0
print('Supervisor passed: real Stop/timeout/lease/TERM escalation/child cleanup/12 reruns/output bounds.', flush=True)
print(json.dumps(dict(passed=passed, skipped=skipped)))
if '--require-all' in sys.argv:
    assert not skipped, skipped
