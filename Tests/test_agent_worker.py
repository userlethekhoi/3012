import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

WORKER = Path(__file__).resolve().parents[1] / 'Sources/Resources/AgentWorker/agent_worker.py'
spec = importlib.util.spec_from_file_location('agent_worker', WORKER)
worker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(worker)


class AgentWorkerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.job = Path(self.temp.name)
        (self.job / 'source').mkdir()
        (self.job / 'source/main.py').write_text('print("broken")\n')
        self.config = dict(endpoint='https://unused.invalid/v1/chat/completions', apiKey='test-secret-not-for-logs',
                           model='test', goal='Fix output', testCommand='python3 main.py', maxSteps=8)
        self.save_config()

    def tearDown(self):
        self.temp.cleanup()

    def save_config(self):
        (self.job / 'config.json').write_text(json.dumps(self.config))

    def test_tools_conflicts_paths_unicode_and_search(self):
        task = worker.Worker(self.job)
        self.assertIn('main.py', task.tool(dict(tool='list_files')))
        self.assertEqual(task.tool(dict(tool='search', query='broken'))[0]['line'], 1)
        for path in ['../outside', '/etc/passwd', 'x/../../outside', '.env', 'a\\b', 'node_modules/x.js']:
            with self.assertRaises(ValueError):
                task.tool(dict(tool='write_file', path=path, expected=None, content='bad'))
        outside = self.job / 'private'
        outside.write_text('secret')
        (task.root / 'link').symlink_to(outside)
        with self.assertRaises(ValueError):
            task.read('link')
        with self.assertRaises(ValueError):
            task.tool(dict(tool='write_file', path='main.py', expected='stale', content='x'))
        task.tool(dict(tool='write_file', path='main.py', expected='print("broken")\n', content='print("Tiếng Việt 🙂")\n'))
        self.assertEqual(task.tool(dict(tool='run_test'))['exitCode'], 0)
        self.assertIn('Tiếng Việt', task.tests[-1]['output'])
        task.tool(dict(tool='write_file', path='new.json', expected=None, content='{}'))
        task.tool(dict(tool='delete_file', path='new.json', expected='{}'))
        self.assertFalse((task.root / 'new.json').exists())

    def test_changed_binary_or_symlink_is_not_reported_as_a_deletion(self):
        task = worker.Worker(self.job)
        (task.root / 'main.py').write_bytes(b'changed\x00binary')
        with self.assertRaises(ValueError):
            task.files()
        (task.root / 'main.py').unlink()
        (task.root / 'main.py').symlink_to(self.job / 'config.json')
        with self.assertRaises(ValueError):
            task.files()
        (task.root / 'main.py').unlink()
        self.assertNotIn('main.py', task.files())  # an actual deletion is still transferable

    def test_real_exit_code_log_cap_and_cancellation(self):
        self.config['testCommand'] = "python3 -c 'print(\"x\" * 200000); raise SystemExit(7)'"
        self.save_config()
        task = worker.Worker(self.job)
        result = task.test()
        self.assertEqual(result['exitCode'], 7)
        self.assertLessEqual(len(result['output'].encode()), 65536)
        task.config['testCommand'] = 'sleep 60 & wait'
        timer = threading.Timer(0.4, lambda: (self.job / 'cancel').touch())
        timer.start()
        start = time.monotonic()
        try:
            with self.assertRaises(InterruptedError):
                task.test()
        finally:
            timer.join()
        self.assertLess(time.monotonic() - start, 3)

    def test_detached_agent_survives_launcher_exit_and_duplicate_submission(self):
        actions = [dict(tool='read_file', path='main.py'),
                   dict(tool='write_file', path='main.py', expected='print("broken")\n', content='print("fixed")\n'),
                   dict(tool='run_test'), dict(tool='finish', summary='Fixed the output')]
        calls = []
        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                calls.append(body)
                time.sleep(0.15)
                action = actions[len(calls) - 1]
                data = json.dumps(dict(choices=[dict(message=dict(content=json.dumps(action)))] )).encode()
                self.send_response(200)
                self.end_headers()
                self.wfile.write(data)
            def log_message(self, *args):
                pass
        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        self.config['endpoint'] = 'http://127.0.0.1:%d/v1/chat/completions' % server.server_port
        self.save_config()
        # Equivalent detached ownership primitive used by SSH nohup; launch shell exits immediately.
        command = 'nohup python3 "$1" "$2" </dev/null >/dev/null 2>&1 &'
        try:
            subprocess.run(['bash', '-c', command, 'launcher', str(WORKER), str(self.job)], check=True)
            subprocess.run(['bash', '-c', command, 'launcher', str(WORKER), str(self.job)], check=True)
            deadline = time.monotonic() + 10
            while not (self.job / 'finished').exists() and time.monotonic() < deadline:
                time.sleep(0.1)
            self.assertTrue((self.job / 'finished').exists())
            status = json.loads((self.job / 'status.json').read_text())
            self.assertEqual(status['state'], 'completed')
            result = json.loads((self.job / 'result.json').read_text())
            self.assertEqual(result['changes'], [dict(path='main.py', before='print("broken")\n', after='print("fixed")\n')])
            self.assertEqual(result['tests'][-1]['exitCode'], 0)
            self.assertIn('fixed', result['tests'][-1]['output'])
            self.assertEqual(len(calls), 4)
            self.assertFalse((self.job / 'config.json').exists())
            self.assertNotIn('test-secret', (self.job / 'status.json').read_text() + (self.job / 'result.json').read_text())
            subprocess.run(['python3', str(WORKER), str(self.job)], check=True)
            self.assertEqual(len(calls), 4)
        finally:
            server.shutdown()
            thread.join()
            server.server_close()

    def test_stopped_worker_is_interrupted_not_restarted(self):
        worker.atomic(self.job / 'status.json', dict(state='running', detail='running', tests=[], events=[], updated=time.time()))
        subprocess.run(['python3', str(WORKER), str(self.job), '--status'], check=True)
        self.assertEqual(json.loads((self.job / 'status.json').read_text())['state'], 'interrupted')
        self.assertFalse((self.job / 'config.json').exists())

    def test_auth_failure_cleans_credentials_and_does_not_claim_success(self):
        self.config['endpoint'] = 'http://127.0.0.1:1/closed'
        self.save_config()
        subprocess.run(['python3', str(WORKER), str(self.job)], check=True)
        value = json.loads((self.job / 'status.json').read_text())
        self.assertEqual(value['state'], 'failed')
        self.assertFalse((self.job / 'config.json').exists())
        self.assertNotIn('test-secret', json.dumps(value))
        self.assertFalse((self.job / 'result.json').exists())

    def test_parse_action_json_strips_fences_and_think_blocks(self):
        fenced = '```json\n{"tool": "read_file", "path": "main.py"}\n```'
        self.assertEqual(worker.parse_action_json(fenced), {'tool': 'read_file', 'path': 'main.py'})
        thought = '<think>Let me inspect main.py</think>\n```json\n{"tool":"list_files"}\n```'
        self.assertEqual(worker.parse_action_json(thought), {'tool': 'list_files'})
        prosey = 'Sure, calling tool:\n{"tool": "run_test"}\nDone.'
        self.assertEqual(worker.parse_action_json(prosey), {'tool': 'run_test'})
        self.assertTrue(worker.is_reasoning_model('o3-mini'))
        self.assertTrue(worker.is_reasoning_model('openai/gpt-5'))
        self.assertFalse(worker.is_reasoning_model('gpt-4o'))

    def test_reasoning_model_uses_max_completion_tokens(self):
        captured = []
        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                captured.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
                data = json.dumps(dict(choices=[dict(message=dict(content='```json\n{"tool":"finish","summary":"ok"}\n```'))])).encode()
                self.send_response(200)
                self.end_headers()
                self.wfile.write(data)
            def log_message(self, *args):
                pass
        server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=server.serve_forever)
        thread.start()
        try:
            self.config['endpoint'] = 'http://127.0.0.1:%d/v1/chat/completions' % server.server_port
            self.config['model'] = 'gpt-5-mini'
            self.save_config()
            task = worker.Worker(self.job)
            raw = task.model([dict(role='user', content='hi')])
            self.assertEqual(worker.parse_action_json(raw)['tool'], 'finish')
            self.assertIn('max_completion_tokens', captured[0])
            self.assertNotIn('max_tokens', captured[0])
        finally:
            server.shutdown()
            thread.join()
            server.server_close()


if __name__ == '__main__':
    unittest.main()
