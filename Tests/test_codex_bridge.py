import importlib.util
import json
import os
import subprocess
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
        self.assertEqual(status['account'], dict(type='chatgpt', email='test@example.invalid', planType='plus', workspaceName='Personal'))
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
        request = dict(action='chat', operationId=op, model='model-fixture', text='hello', expectedWorkspaceId='ws-personal')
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
        self.rpc.dispatch(dict(action='chat', operationId=op, model='model-fixture', text='slow', expectedWorkspaceId='ws-personal'))
        time.sleep(0.1)
        self.rpc.dispatch(dict(action='interrupt', operationId=op))
        self.assertEqual(self.wait_job(op)['state'], 'cancelled')
        quota = str(uuid.uuid4())
        self.rpc.dispatch(dict(action='chat', operationId=quota, model='model-fixture', text='quota', expectedWorkspaceId='ws-personal'))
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

    def test_business_workspace_switch_binding_and_model_refresh(self):
        self.sign_in()
        catalog = self.rpc.dispatch(dict(action='workspaces'))
        self.assertEqual(catalog['selectedWorkspaceId'], 'ws-personal')
        self.assertNotIn('fake-session-private', json.dumps(catalog))
        self.assertNotIn('fake-secret', json.dumps(catalog))
        self.assertEqual(len(catalog['workspaces']), 3)
        switched = self.rpc.dispatch(dict(action='switchWorkspace', workspaceId='ws-business', expectedWorkspaceId='ws-personal'))
        self.assertEqual(switched['selectedWorkspaceId'], 'ws-business')
        self.assertEqual(self.rpc.account()['workspaceName'], 'Team A')
        self.assertEqual(self.rpc.account()['planType'], 'team')
        models = self.rpc.dispatch(dict(action='models', expectedWorkspaceId='ws-business'))
        self.assertEqual(models['models'][0]['id'], 'model-business')
        for wrong in ['ws-personal', None]:
            with self.assertRaises(ValueError):
                self.rpc.dispatch(dict(action='chat', operationId=str(uuid.uuid4()), model='model-fixture',
                                       text='private old history', expectedWorkspaceId=wrong))
            with self.assertRaises(ValueError):
                self.rpc.dispatch(dict(action='models', expectedWorkspaceId=wrong))
        self.assertFalse(any(x.get('method') == 'turn/start' for x in self.rpc.request('test/observed')['messages']))
        for target, expected in [('ws-sso', 'ws-business'), ('unknown', 'ws-business'), ('ws-personal', 'stale')]:
            with self.assertRaises((ValueError, RuntimeError)):
                self.rpc.dispatch(dict(action='switchWorkspace', workspaceId=target, expectedWorkspaceId=expected))
            self.assertEqual(self.rpc.workspaces()['selectedWorkspaceId'], 'ws-business')

    def test_switch_rejected_during_chat_and_unsupported_sessions_remain_explicit(self):
        self.sign_in()
        op = str(uuid.uuid4())
        self.rpc.dispatch(dict(action='chat', operationId=op, model='model-fixture', text='slow', expectedWorkspaceId='ws-personal'))
        with self.assertRaises(ValueError):
            self.rpc.dispatch(dict(action='switchWorkspace', workspaceId='ws-business', expectedWorkspaceId='ws-personal'))
        self.rpc.dispatch(dict(action='interrupt', operationId=op))
        self.wait_job(op)
        self.rpc.request('test/disableSessions')
        with self.assertRaises(RuntimeError):
            self.rpc.dispatch(dict(action='workspaces'))
        self.assertEqual(self.rpc.account()['planType'], 'plus')

    def test_bridge_upgrade_preserves_account_and_targets_only_own_idle_daemon(self):
        script = self.root / 'codex_bridge.py'
        script.write_text('import time; time.sleep(60)\n')
        credential = self.root / 'account' / 'fake-auth-fixture.json'
        credential.write_text('fixture-do-not-touch')
        owned = subprocess.Popen([sys.executable, str(script), 'serve', str(self.root)])
        alias = self.root / 'home-alias'
        alias.symlink_to(self.root, target_is_directory=True)
        aliased = subprocess.Popen([sys.executable, str(alias / 'codex_bridge.py'), 'serve', str(alias)])
        unrelated = subprocess.Popen([sys.executable, str(script), 'other', str(self.root)])
        try:
            time.sleep(0.05)
            pending = self.root / 'jobs' / (str(uuid.uuid4()) + '.json')
            bridge.atomic(pending, dict(state='running'))
            with self.assertRaises(ValueError):
                bridge.upgrade_daemon(self.root)
            self.assertIsNone(owned.poll())
            self.assertIsNone(aliased.poll())
            pending.unlink()
            bridge.upgrade_daemon(self.root)
            owned.wait(timeout=5)
            aliased.wait(timeout=5)
            self.assertIsNone(unrelated.poll())
            self.assertEqual(credential.read_text(), 'fixture-do-not-touch')
        finally:
            for process in [owned, aliased, unrelated]:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=5)


if __name__ == '__main__':
    unittest.main()
