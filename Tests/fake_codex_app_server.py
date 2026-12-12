"""Protocol fixture; not shipped or used by the application."""
import json
import os
import sys
import threading
import time

lock = threading.Lock()
account = None
observed = []
stopped = set()
next_thread = 0
workspace = 'ws-personal'
sessions_supported = True


def send(value):
    with lock:
        print(json.dumps(value), flush=True)


def reply(request, result):
    send(dict(id=request['id'], result=result))


def emit_turn(thread, turn, text):
    send(dict(id='approval-test', method='item/commandExecution/requestApproval', params=dict(threadId=thread, turnId=turn, command='must-not-run')))
    for piece in ['Hello ', 'Tiếng Việt 🙂']:
        if turn in stopped:
            return
        time.sleep(0.05 if text != 'slow' else 0.8)
        send(dict(method='item/agentMessage/delta', params=dict(threadId=thread, turnId=turn, itemId='msg', delta=piece)))
    send(dict(method='item/completed', params=dict(threadId=thread, item=dict(id='msg', type='agentMessage', text='Hello Tiếng Việt 🙂'))))
    send(dict(method='turn/completed', params=dict(threadId=thread, turn=dict(id=turn, status='completed', error=None))))


for line in sys.stdin:
    request = json.loads(line)
    if 'method' not in request:
        observed.append(request)
        continue
    method = request['method']
    observed.append(dict(method=method, params=request.get('params', {})))
    if 'id' not in request:
        continue
    if method == 'initialize':
        reply(request, dict(userAgent='fixture'))
    elif method == 'account/read':
        reply(request, dict(account=account, requiresOpenaiAuth=True))
    elif method == 'account/login/start':
        reply(request, dict(type='chatgptDeviceCode', loginId='login-fixture', verificationUrl='https://auth.openai.com/codex/device', userCode='TEST-ONLY'))
    elif method == 'test/completeLogin':
        account = dict(type='chatgpt', email='test@example.invalid', planType='plus', workspaceName='Personal', accessToken='fake-secret-must-not-relay')
        reply(request, {})
        send(dict(method='account/login/completed', params=dict(loginId='login-fixture', success=True, error=None)))
    elif method == 'account/login/cancel':
        reply(request, {})
        send(dict(method='account/login/completed', params=dict(loginId=request['params']['loginId'], success=False, error='cancelled')))
    elif method == 'account/logout':
        account = None
        reply(request, {})
    elif method == 'accountSession/list':
        if not sessions_supported:
            send(dict(id=request['id'], error=dict(code=-32601, message='Sessions unsupported')))
        elif not account:
            reply(request, dict(activeSessionId=None, sessions=[]))
        else:
            reply(request, dict(activeSessionId='fake-session-private', sessions=[
                dict(sessionId='fake-session-private', isActive=True, selectedWorkspaceAccountId=workspace,
                     accessToken='fake-secret-must-not-relay', workspaces=[
                         dict(accountId='ws-personal', name='Personal', kind='personal'),
                         dict(accountId='ws-business', name='Team A', kind='workspace'),
                         dict(accountId='ws-sso', name='SSO team', kind='workspace')])]))
    elif method == 'accountSession/switch':
        if request['params']['accountId'] == 'ws-sso':
            send(dict(id=request['id'], error=dict(code=-1, message='The selected workspace requires a new sign-in')))
        else:
            workspace = request['params']['accountId']
            account['planType'] = 'team' if workspace == 'ws-business' else 'plus'
            account['workspaceName'] = 'Team A' if workspace == 'ws-business' else 'Personal'
            reply(request, dict(activeSessionId='fake-session-private', sessions=[]))
    elif method == 'test/disableSessions':
        sessions_supported = False
        reply(request, {})
    elif method == 'model/list':
        reply(request, dict(data=[dict(id='catalog-id', model='model-business' if workspace == 'ws-business' else 'model-fixture', displayName='Fixture model', isDefault=True, hidden=False),
                                  dict(id='hidden', model='hidden', hidden=True)], nextCursor=None))
    elif method == 'thread/start':
        next_thread += 1
        reply(request, dict(thread=dict(id='thread-' + str(next_thread))))
    elif method == 'turn/start':
        thread = request['params']['threadId']
        turn = 'turn-' + thread
        text = request['params']['input'][0]['text']
        if text == 'quota':
            send(dict(id=request['id'], error=dict(code=-1, message='Quota exhausted')))
        else:
            reply(request, dict(turn=dict(id=turn, status='inProgress')))
            threading.Thread(target=emit_turn, args=(thread, turn, text), daemon=True).start()
    elif method == 'turn/interrupt':
        stopped.add(request['params']['turnId'])
        reply(request, {})
        send(dict(method='turn/completed', params=dict(threadId=request['params']['threadId'], turn=dict(id=request['params']['turnId'], status='interrupted'))))
    elif method == 'thread/archive':
        reply(request, {})
    elif method == 'test/observed':
        reply(request, dict(messages=observed, inheritedAPIKey='OPENAI_API_KEY' in os.environ, home=os.environ.get('CODEX_HOME')))
    else:
        send(dict(id=request['id'], error=dict(code=-32601, message='Unknown method')))
