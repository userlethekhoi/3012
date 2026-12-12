"""Execute fixtures using the exact Swift-generated commands, never a Python reimplementation."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

fixtures = json.loads(Path(sys.argv[1]).read_text())
passed, skipped = [], []
for fixture in fixtures:
    name = fixture['name']
    forced = fixture['runtimes'] == ['__force_missing_runtime']
    if not forced and any(not shutil.which(runtime) for runtime in fixture['runtimes']):
        skipped.append(name)
        print('SKIP (runtime unavailable):', name)
        continue
    with tempfile.TemporaryDirectory(prefix='3012-language-') as directory:
        root = Path(directory)
        files = dict(fixture['files'])
        files[fixture['entry']] = fixture['code']
        for relative, content in files.items():
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content)
        env = dict(os.environ)
        command = fixture['command']
        if forced:
            # Guard must fail before trying the unsupported interpreter.
            command = command.replace("command -v 'fish'", "command -v '__missing_3012_runtime'")
        result = subprocess.run(['/bin/bash', '-c', command], cwd=root, input=fixture['stdin'], text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, env=env)
        if result.returncode != fixture['exit'] or fixture['expected'] not in result.stdout:
            raise AssertionError('%s: exit %s != %s; output %s' % (name, result.returncode, fixture['exit'], result.stdout[-4000:]))
        passed.append(name)
        print('PASS:', name)
print(json.dumps(dict(passed=passed, skipped=skipped), indent=2))
if '--require-all' in sys.argv and skipped:
    raise SystemExit('Required runtime fixtures were skipped')
