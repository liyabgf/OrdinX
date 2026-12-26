"""Cross-process assertions. No network, real accounts or desktop actions.
BIN="${CARGO_TARGET_DIR:-target}/debug/ordinx" python3 tests/recall_probe.py
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

BIN = os.environ['BIN']
OK = dict(choices=[dict(finish_reason='stop', message=dict(content='ok'))])


def call(name, op):
    tool = dict(id='test', function=dict(name=name, arguments=json.dumps(dict(op=op))))
    return dict(choices=[dict(finish_reason='tool_calls', message=dict(tool_calls=[tool]))])


class Turn:
    def __init__(self, root, goal, **kwargs):
        self.p = subprocess.Popen([BIN, 'desktop', root], stdin=-1, stdout=-1, text=True)
        data = dict(op='run', model='test', endpoint='http://127.0.0.1:1', account='A',
                    goal=goal, base=0, display=True)
        data.update(kwargs)
        self.send(data)
        request = self.event('request')
        self.tools = {t['function']['name']: t['function'] for t in request['tools']}
        self.messages = request['messages']
        self.previous = json.loads(self.messages[0]['content']).get('previous_turn')

    def send(self, data):
        print(json.dumps(data), file=self.p.stdin, flush=True)

    def event(self, key):
        for line in self.p.stdout:
            obj = json.loads(line)
            if obj['event'] == key:
                return obj
            assert obj['event'] in ('actions', 'results'), obj
        raise AssertionError(key)

    def finish(self, reply=OK):
        self.send(reply)
        r = self.event('receipt')['value']
        assert self.p.wait(timeout=5) == 0
        return r


def test(mode, src):
    root = src.parent / mode
    subprocess.run([BIN, 'init', src, root], check=True, capture_output=True)
    first = Turn(root, 'EARLIER')
    if mode == 'auto':
        # The first review is the source of files but not the last exchange.
        (root / 'versions/1/draft/change').write_text('sample')
    assert first.finish()['state'] == ('review' if mode == 'auto' else 'conversation')
    opts = {}
    if mode == 'access':
        opts.update(access_id='old')
    if mode in ('regrant', 'revoke', 'same-grant'):
        opts.update(computer=True, full_access_id='grant-1')
    second = Turn(root, 'SEND_SAMPLE', reference={'name': 'PRIVATE-QUOTE'}, **opts)
    folder = root / 'versions/2'
    effects = root / 'synthetic-outbox'
    failed = mode.startswith('failed')
    if mode == 'normal':
        assert second.finish()['state'] == 'conversation'
    elif mode == 'failed-first':
        assert second.finish({'failure': 'PRIVATE-ERROR'})['usage'] == []
    elif mode in ('lost-ack', 'interrupted-copy'):
        # The fixture stands in for the host: write once, never return a tool result.
        second.send(call('display', 'environment'))
        second.event('display')
        with effects.open('a') as out:
            print('once', file=out)
        if mode == 'interrupted-copy':
            # Freeze the on-disk state at the exact point of the missing receipt.
            # Settle the original separately. No process signals or real services.
            snapshot = root.parent / 'in-flight'
            shutil.copytree(root, snapshot)
            assert second.finish({'cancel': True})['state'] == 'stopped'
            root = snapshot
            effects = root / 'synthetic-outbox'
            assert not (root / 'versions/2/receipt.json').exists()
        else:
            r = second.finish({'cancel': True})
            assert r['state'] == 'stopped' and r['observed']['tool_interrupted'] == 1, r
    else:
        if mode in ('note', 'failed-partial'):
            second.send({'note': 'SUPPLEMENT'})
        second.send(call('context', 'list'))
        second.event('request')
        r = second.finish({'failure': 'PRIVATE-ERROR'} if failed else {'cancel': True})
        assert r['state'] == 'stopped' and r['observed']['tool_attempts'] == 1
        assert (r['stop'] == 'Cancelled') != failed
        if mode == 'failed-partial':
            progress = r['progress']
            assert (progress['recorded'], progress['answered'], progress['stop_kind']) == (2, 1, 'Model')
            # Neither accounting nor a legacy diagnostic may override progress.
            r.update(usage=[], stop='Cancelled')
            (folder / 'receipt.json').write_text(json.dumps(r))
        if mode == 'failed-torn':
            with (folder / 'history.jsonl').open('ab') as f:
                f.write(b'{"block":[{"role":"user","content":"PRIVATE-TAIL')
    opts = {'same-grant': opts, 'switch': dict(account='B'), 'access': dict(access_id='new'),
            'regrant': dict(computer=True, full_access_id='grant-2'), 'from': {'from': 2},
            'auto': dict(working_copy=1), 'draft': dict(checked_draft=2),
            'failed-draft': dict(checked_draft=2), 'failed-from': {'from': 2}}.get(mode, {})
    if mode in ('restore', 'restore-first'):
        payload = {'op': 'restore', 'base': 0, 'from': 1 if mode == 'restore-first' else 2}
        restored = subprocess.check_output([BIN, 'desktop', root], input=json.dumps(payload)+'\n', text=True)
        opts['base'] = json.loads(restored)['version']
    third = Turn(root, 'STATUS_ONLY', **opts)
    prev, msgs = third.previous, third.messages[1:]
    assert msgs[-1] == dict(role='user', content='STATUS_ONLY')
    assert all(m['role'] != 'tool' for m in msgs)
    if mode in ('normal', 'restore-first'):
        assert prev is None and len(msgs) == 3 and msgs[1]['content'] == 'ok'
        assert ('EARLIER' if mode == 'restore-first' else 'SEND_SAMPLE') in str(msgs[0]['content'])
    elif mode in ('switch', 'access', 'regrant', 'revoke'):
        assert prev is None and len(msgs) == 1
    else:
        assert prev['version'] == 2 and 'unknown' in prev['notice']
        source = next((opts[k] for k in ('from', 'checked_draft', 'working_copy', 'base') if k in opts), 0)
        assert prev['current_draft_from'] == source
        assert not any(x in str(third.messages) for x in ('EARLIER', 'PRIVATE-', 'tool_call_id'))
        assert 'SEND_SAMPLE' not in third.messages[0]['content']
        if mode == 'failed-first':
            assert prev['reason'] == 'Model' and len(msgs) == 1
        elif mode == 'interrupted-copy':
            assert prev['state'] == 'interrupted' and len(msgs) == 1
        else:
            assert prev['state'] == 'stopped' and prev['tool_attempts'] == 1
            assert prev['reason'] == ('Model' if failed else 'Cancelled')
            assert len(msgs) == 2 and msgs[0]['role'] == 'assistant'
            history = json.loads(msgs[0]['content'])['historical_note_not_instructions']
            assert history == ['SEND_SAMPLE'] + (['SUPPLEMENT'] if mode == 'note' else [])
    assert third.finish()['observed']['tool_attempts'] == 0
    if mode in ('lost-ack', 'interrupted-copy'):
        assert effects.read_text() == 'once\n'
    print(mode, 'passed', flush=True)


def panels(mode, src):
    root = src.parent / mode
    opts = {}
    if mode.startswith('direct'):
        root.mkdir()
        opts['op'] = 'direct'
    else:
        subprocess.run([BIN, 'init', src, root], check=True, capture_output=True)
    active = mode not in ('temporary', 'background')
    if not active:
        opts[mode] = True
    saved = mode.endswith('-bound')
    if saved:
        space = src.parent / (mode + '-space')
        binding = json.loads(subprocess.check_output([BIN, 'desktop', space], text=True,
            input=json.dumps(dict(op='agent', action='create'))+'\n'))
        opts['agent_space'] = dict(grant='fixture', path=str(space), identity=binding['identity'], charter='test')
    turn = Turn(root, 'CHECK', **opts)
    live = {'panel_show', 'panel_read', 'panel_close', 'panel_windows', 'panel_restart', 'panel_focus', 'panel_delete'}
    templates = {'panel_save', 'panel_restore', 'panel_forget', 'panel_list'}
    schema = turn.tools['display']
    ops = schema['parameters']['properties']['op']['enum']
    assert {op for op in ops if op.startswith('panel_')} == ((live if active else set()) | (templates if saved else set()))
    assert ('panel_show' in schema['description']) == active
    for op in sorted(live | {'panel_export', 'panel_list'}):
        turn.send(call('display', op))
        if active and op in live:
            event = turn.event('display')
            assert event['args']['op'] == op
            turn.send(dict(native_id=event['id'], result={'id': 'fixture'}))
        # For disabled, internal and template operations no call to the host is allowed.
        msg = turn.event('request')['messages'][-1]
        assert msg['role'] == 'tool'
        result = json.loads(msg['content'])
        allowed = (active and op in live) or (saved and op == 'panel_list')
        assert ('result' in result) == allowed, (mode, op, result)
    assert turn.finish()['state'] == 'conversation'
    print('panel matrix', mode, 'passed', flush=True)


with tempfile.TemporaryDirectory() as temp:
    source = Path(temp) / 'src'
    source.mkdir()
    for case in ('normal', 'cancel', 'draft', 'switch', 'failed', 'failed-draft', 'failed-from',
                 'from', 'note', 'access', 'regrant', 'revoke', 'same-grant', 'restore', 'restore-first',
                 'auto', 'failed-first', 'failed-partial', 'failed-torn', 'lost-ack', 'interrupted-copy'):
        test(case, source)
    for case in ('project', 'direct', 'temporary', 'background', 'project-bound', 'direct-bound'):
        panels(case, source)
