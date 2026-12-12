import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
import uuid

SOURCE = Path(__file__).resolve().parents[1] / 'Sources/Resources/CodexBridge/codex_bridge.py'
spec = importlib.util.spec_from_file_location('codex_bridge', SOURCE)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class CodexBridgeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='3012-codex-')
        self.root = Path(self.temp.name)
        self.old_key = os.environ.get('OPENAI_API_KEY')
        os.environ['OPENAI_API_KEY'] = 'test-do-not-inherit'
        self.rpc = bridge.CodexRPC(self.root, executable=[sys.executable, str(Path(__file__).with_name('fake_codex_app_server.py'))])

    def tearDown(self):
        self.rpc.close()
        if self.old_key is None:
            os.environ.pop('OPENAI_API_KEY', None)
        else:
            os.environ['OPENAI_API_KEY'] = self.old_key
        self.temp.cleanup()

    def sign_in(self):
        self.rpc.dispatch(dict(action='login'))
        self.rpc.request('test/completeLogin')
        deadline = time.monotonic() + 2
        while self.rpc.challenge is not None and time.monotonic() < deadline:
            time.sleep(0.01)

    def wait_job(self, op):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            job = self.rpc.dispatch(dict(action='poll', operationId=op))
            if job['state'] not in ('queued', 'running'):
                return job
            time.sleep(0.02)
        self.fail('Job did not finish')

    def test_device_login_account_metadata_models_and_logout(self):
        self.assertIsNone(self.rpc.dispatch(dict(action='status'))['account'])
        first = self.rpc.dispatch(dict(action='login'))
        self.assertEqual(first, self.rpc.dispatch(dict(action='login')))
        self.assertEqual(first['challenge']['verificationUrl'], 'https://auth.openai.com/codex/device')
        self.rpc.dispatch(dict(action='cancelLogin'))
        self.assertIsNone(self.rpc.challenge)
        self.sign_in()
        status = self.rpc.dispatch(dict(action='status'))
        self.assertEqual(status['account'], dict(type='chatgpt', email='test@example.invalid', planType='plus'))
        self.assertNotIn('fake-secret', json.dumps(status))
        self.assertEqual([x['id'] for x in self.rpc.models()], ['model-fixture'])
        observed = self.rpc.request('test/observed')
        self.assertFalse(observed['inheritedAPIKey'])
        self.assertEqual(observed['home'], str(self.root / 'account'))
        self.rpc.dispatch(dict(action='logout'))
        self.assertIsNone(self.rpc.account())
        with self.assertRaises(ValueError):
            self.rpc.models()

    def test_stream_unicode_idempotency_readonly_and_deny_tool_approval(self):
        self.sign_in()
        op = str(uuid.uuid4())
        request = dict(action='chat', operationId=op, model='model-fixture', text='hello')
        self.rpc.dispatch(request)
        self.rpc.dispatch(request)
        job = self.wait_job(op)
        self.assertEqual(job['state'], 'completed')
        self.assertEqual(job['text'], 'Hello Tiếng Việt 🙂')
        self.assertEqual(json.loads((self.root / 'jobs' / (op + '.json')).read_text())['text'], job['text'])
        observed = self.rpc.request('test/observed')['messages']
        starts = [x for x in observed if x.get('method') == 'turn/start']
        self.assertEqual(len(starts), 1)
        self.assertEqual(starts[0]['params']['sandboxPolicy'], dict(type='readOnly', networkAccess=False))
        self.assertTrue(any(x.get('id') == 'approval-test' and x.get('result', {}).get('decision') == 'decline' for x in observed))
        self.rpc.dispatch(request)
        self.assertEqual(len([x for x in self.rpc.request('test/observed')['messages'] if x.get('method') == 'turn/start']), 1)

    def test_cancel_quota_and_validation(self):
        self.sign_in()
        op = str(uuid.uuid4())
        self.rpc.dispatch(dict(action='chat', operationId=op, model='model-fixture', text='slow'))
        time.sleep(0.1)
        self.rpc.dispatch(dict(action='interrupt', operationId=op))
        self.assertEqual(self.wait_job(op)['state'], 'cancelled')
        quota = str(uuid.uuid4())
        self.rpc.dispatch(dict(action='chat', operationId=quota, model='model-fixture', text='quota'))
        self.assertIn('Quota exhausted', self.wait_job(quota)['detail'])
        with self.assertRaises(ValueError):
            self.rpc.dispatch(dict(action='poll', operationId='../auth.json'))
        with self.assertRaises(ValueError):
            self.rpc.dispatch(dict(action='account/login/start', type='chatgptAuthTokens'))

    def test_restart_marks_pending_interrupted_and_never_resubmits(self):
        op = str(uuid.uuid4())
        bridge.atomic(self.root / 'jobs' / (op + '.json'), dict(id=op, state='running', text='partial', detail='', model='model-fixture'))
        self.rpc.close()
        self.rpc = bridge.CodexRPC(self.root, executable=[sys.executable, str(Path(__file__).with_name('fake_codex_app_server.py'))])
        result = self.rpc.dispatch(dict(action='poll', operationId=op))
        self.assertEqual(result['state'], 'interrupted')
        self.assertEqual(self.rpc.dispatch(dict(action='chat', operationId=op)), result)
        self.assertFalse(any(x.get('method') == 'turn/start' for x in self.rpc.request('test/observed')['messages']))


if __name__ == '__main__':
    unittest.main()
