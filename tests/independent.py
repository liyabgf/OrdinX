from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
import threading,json,subprocess,sys,tempfile,os
seen=[]
js=os.getenv('TEST_AGENT_JS')=='1'
verified=[]
end=threading.Event()
def call(tool,**args):
    return dict(content='',tool_calls=[dict(id='c',type='function',function=dict(name=tool,arguments=json.dumps(args)))])
class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        req=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        m=req['messages'];text=m[-1]['content'];tools=[t['function']['name'] for t in req['tools']]
        if text=='parent':
            assert 'personal' in tools and 'assistant' in str(req['tools'])
            msg=call('personal',op='assistant',action='propose',body='work',calls=3)
        elif 'personal' in tools:
            assert 'proposed' in text;msg=dict(content='bye')
        else:
            assert tools==['workspace'] and 'parent' not in str(req)
            if text=='work':msg=call('workspace',op='write',name='x',text='saved')
            elif text=='again' and js:
                msg=call('workspace',op='read',name='x')
                for i,(op,args) in enumerate([
                    ('write',dict(text='function handle(a,x,s){return [x+1,typeof http,typeof _request]}')),
                    ('run',dict(input=41)),
                    ('write',dict(text='function handle(a,x,s){return x*2}')),
                    ('run',dict(input=41)),('remove',{}),('run',dict(input=41))]):
                    item=call('workspace',op=op,name='calc.js',**args)['tool_calls'][0]
                    item['id']='js'+str(i);msg['tool_calls'].append(item)
            elif text=='again':msg=call('workspace',op='read',name='x')
            elif text=='blocked':end.wait(10);return
            elif 'saved' in json.loads(text).get('result',{}):
                seen.append(m)
                if len(seen)==1:end.wait(20);return
                assert seen[0]==m;msg=dict(content='finished')
            else:
                if js:
                    results=[json.loads(t['content']) for t in m[-7:]]
                    results=[r.get('result',r) for r in results]
                    print('workspace:',results,flush=True)
                    assert results==[{'text':'saved'},{'saved':'calc.js'},
                        {'result':[42,'undefined','undefined']},{'saved':'calc.js'},
                        {'result':82},{'removed':'calc.js'},{'error':'no such file'}]
                    verified.append(True)
                else:assert json.loads(text)=={'result':{'text':'saved'}}
                msg=dict(content='reused')
        data=json.dumps(dict(choices=[dict(message=msg,finish_reason='tool_calls' if 'tool_calls' in msg else 'stop')])).encode()
        self.send_response(200);self.send_header('Content-Length',str(len(data)));self.end_headers();self.wfile.write(data)
with ThreadingHTTPServer(('127.0.0.1',0),Handler) as server,tempfile.TemporaryDirectory() as root:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    try:
        for phase in ['first','resume','restart','storage']:
            subprocess.run([sys.argv[1],str(server.server_port),phase],env=dict(os.environ,ORDINX_TEST_STORAGE=root),check=True,timeout=15)
        assert len(seen)==2
        if js:assert verified==[True]
    finally:end.set();server.shutdown()
