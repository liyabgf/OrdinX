import json,os,threading,subprocess
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer

class Fixture(BaseHTTPRequestHandler):
    def reply(self,obj):
        data=json.dumps(obj).encode()
        self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
    def do_GET(self):
        self.server.gets.append(self.path)
        if self.path=='/web':
            assert not self.headers.get('Authorization')
            self.reply({'public':True});return
        assert self.path=='/service?q=test' and self.headers.get('Authorization')=='Bearer FIXTURE'
        self.reply({'ok':True})
    def do_POST(self):
        self.server.posts.append(self.path)
        assert self.path in ('/v1/chat/completions','/cloud/model')
        data=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if not data['messages']:self.reply({'choices':[]});return
        msgs=data['messages'];goal=next(m['content'] for m in reversed(msgs) if m['role']=='user')
        results=[json.loads(m['content']) for m in msgs if m['role']=='tool'];n=len(results)
        act=None
        tool='display'
        if self.path=='/cloud/model':
            names={t['function']['name'] for t in data['tools']}
            if goal=='cloud-retry':
                if self.server.posts.count('/cloud/model')==1:self.send_error(504);return
                assert 'computer' in names
            elif goal=='mac-stale':
                props=next(t['function']['parameters']['properties'] for t in data['tools'] if t['function']['name']=='computer')
                assert {'read','inspect','assert_state','wait_until','activate','set_value'} <= set(props['op']['enum'])
                assert {'target','offset','snapshot','timeout_ms'} <= set(props)
                if n:assert 'error' in results[-1] and ('辅助功能' in results[-1]['error'] or 'inspect' in results[-1]['error']),results
                else:tool='computer';act=dict(op='read',target='stale')
            elif goal in ('mac-ax','mac-wait'):
                tool='computer'
                if not n:act=dict(op='inspect')
                else:
                    rows=results[0]['result']['children']
                    field,=[r['target'] for r in rows if r.get('set_value')]
                    save,=[r['target'] for r in rows if r.get('label')=='Save']
                    assert 'never-return' not in str(results) and 'seed' not in str(rows)
                    if goal=='mac-wait':
                        assert n==1
                        act=dict(op='wait_until',target=field,text='unreachable',timeout_ms=30000)
                    elif n==1:act=dict(op='read',target=field)
                    elif n==2:
                        assert results[1]['result']['value']=='seed'
                        act=dict(op='set_value',target=field,snapshot=results[1]['result']['snapshot'],text='done')
                    elif n==3:
                        assert results[-1]['result']['matched'] and 'value' not in results[-1]['result']
                        act=dict(op='activate',target=save)
                    else:
                        assert results[3]['result']['dispatch']=='accepted'
                        labels=[r['target'] for r in rows if r.get('role')=='AXStaticText']
                        if n==4 or not results[-1]['result']['matched']:
                            act=dict(op='wait_until',target=labels[n-4],text='1:done',timeout_ms=1300)
                        else:self.server.verified=True
            elif goal in ('mac-run','mac-kit','mac-stop'):
                assert ('verify_local' in names)==(goal!='mac-run')
                assert 'web' in names and 'computer' in names
                if n:
                    assert results[-1]['result']['exit']==0 and results[-1]['result']['output']=='test-ok',results
                else:
                    tool='computer'
                    cmd='printf test-ok > sample.txt && /bin/cat sample.txt' if goal!='mac-stop' else 'touch running; sleep 1; touch late'
                    act=dict(op='run',cwd=str(self.server.cwd),command=cmd)
            else:assert goal=='no-mac' and 'web' in names and not {'computer','verify_local'} & names
        elif not n:
            if goal=='joint':act=dict(op='joint_save',kind='text',title='fixture',body='ordinary')
            elif goal in ('reuse','revoked','expired'):act=dict(op='request_text',id=self.server.key)
            elif goal in ('service','single'):act=dict(op='request_service',reason='test',input={'q':'test'})
            else:act=dict(op='request_text',reason='test')
        elif goal=='joint':
            if n==1:act=dict(op='joint_list')
            if n==2:
                assert len(results[1]['result']['items'])==1
                act=dict(op='joint_read',id=results[0]['result']['id'])
            if n==3:assert results[-1]['result']['text']=='ordinary'
        elif goal in ('reject','revoked','expired'):assert 'error' in results[-1]
        elif goal=='single':
            assert results[0]['result']['status']==200 and 'permission' not in results[0]['result']
        elif goal=='service':
            if n==1:
                assert results[0]['result']['status']==200
                act=dict(op='request_service',id=results[0]['result']['permission'],input={'q':'changed'})
            else:assert 'error' in results[-1]
        elif n==1:
            assert results[0]['result']['text']=='synthetic-42'
            if goal in ('project','once'):self.server.key=results[0]['result']['permission']
            act=dict(op='request_service',id=results[0]['result']['permission'])
        else:assert 'error' in results[-1]
        if act:choice={'finish_reason':'tool_calls','message':{'tool_calls':[{'id':str(n),'function':{'name':tool,'arguments':json.dumps(act)}}]}}
        else:choice={'finish_reason':'stop','message':{'content':'ok'}}
        self.reply({'choices':[choice]})

def permissions(root,binary,live_ax=False):
    test=root/'permissions';test.mkdir();src=test/'src';src.mkdir()
    env={'PATH':'/usr/bin:/bin','CFFIXED_USER_HOME':str(test),'TMPDIR':str(test)+'/', 'ORDINX_TEST_STORAGE':str(test/'data')}
    for name in ['A','B']:subprocess.run([binary.parent/'ox-core','init',src,test/name],env=env,check=True)
    with ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server:
        server.posts=[];server.gets=[];server.cwd=test
        threading.Thread(target=server.serve_forever,daemon=True).start()
        home=test/'data';(home/'Direct').mkdir(parents=True,exist_ok=True)
        (home/'Direct/tools-web.json').write_text('false')
        pref=home/'chat-web.json'
        for mode,setting in [('permissions','false'),('upgrade-missing',None),('upgrade-on','true'),('upgrade-damaged','garbage'),('upgrade-off','false')]:
            if setting is None:pref.unlink()
            else:pref.write_text(setting)
            if mode!='permissions':(home/'Personal.json').write_bytes(old)
            subprocess.run([binary,test/'A',str(server.server_port),mode],check=True,timeout=40,env=env)
            if mode=='permissions':old=(home/'Personal.json').read_bytes()
        server.shutdown()
        assert server.gets==['/service?q=test']*2+['/web']
        if live_ax:assert server.verified and server.posts.count('/cloud/model') in (20,21)
        else:assert server.posts.count('/cloud/model')==12
        assert (test/'sample.txt').read_text()=='test-ok'
        outcome=(test/'stop-result').read_text()
        assert (test/'running').exists() and outcome in ('EPERM','no-delayed-write')
        assert (test/'late').exists()==(outcome=='EPERM')
        return outcome
