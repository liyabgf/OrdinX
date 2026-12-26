import json, tempfile, threading, subprocess, shutil, shlex
from fixture_checks import checked_request
from host_sources import host_sources
from pathlib import Path
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer

class Host(BaseHTTPRequestHandler):
    sent=[]
    service_calls=[]
    @checked_request
    def do_GET(self):
        assert self.path in ("/bound?q=model","/bound?q=workbench"),self.path
        assert self.headers.get("Authorization")=="Bearer SERVICE-ONLY"
        Host.service_calls.append(self.path)
        self.send_response(200);self.send_header("Content-Length","13");self.end_headers();self.wfile.write(b"real-response")
    @checked_request
    def do_POST(self):
        if self.path in ["/echo","/redirect","/denied"]:
            assert self.headers["X-API-Key"]=="X-HIDDEN" and not self.headers.get("Authorization")
            Host.service_calls.append(self.path)
            self.send_response({"/echo":200,"/redirect":307,"/denied":403}[self.path])
            if self.path=="/redirect":self.send_header("Location","/forbidden")
            payload=b"X-HIDDEN" if self.path=="/echo" else b""
            self.send_header("Content-Length",str(len(payload)));self.end_headers();self.wfile.write(payload)
            return
        if self.path=="/forbidden":
            Host.service_calls.append(self.path)
            self.send_error(403)
            return
        if self.path=="/reject":
            assert self.headers.get('Authorization') is None
            self.send_error(403)
            return
        assert self.path=='/v1/chat/completions' and self.headers["Authorization"]=="Bearer ONLY-TEST"
        b=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert 'SERVICE-ONLY' not in str(b) and 'X-HIDDEN' not in str(b)
        assert 'PRIVATE-HIDDEN' not in str(b) and 'ONLY-TEST' not in str(b)
        assert any(t['function']['name']=='personal' for t in b['tools'])
        messages=b['messages']
        start=next(m['content'] for m in reversed(messages) if m['role']=='user')
        goal=start.splitlines()[0]
        web=[t for t in b['tools'] if t['function']['name']=='web']
        if goal in ('build','update','reuse'):
            assert web and 'click' not in web[0]['function']['parameters']['properties']['op']['enum']
        else:
            assert not web,goal
        returned=[json.loads(m['content']) for m in messages if m['role']=='tool']
        i=len(returned)
        print("personal fixture:",goal,i,flush=True)
        if goal=="build" and i==3:assert returned[-1]["result"]["success"],returned[-1]
        if i==0:
            Host.sent.append(goal)
            if goal=="watch" and Host.sent.count("watch")==4:
                self.send_error(503)
                return
        if i and 'error' in returned[-1]:raise ValueError(returned[-1])
        results=[x['result'] for x in returned]
        cmd=None
        tool='personal'
        if goal in ['build','update','reuse']:
            if i==0:cmd={'op':'list'}
            else:
                items=results[0]['items']
                if goal=='build':
                    if i==1:cmd={'op':'read','id':next(x['id'] for x in items if x['kind']=='决定')}
                    elif i==2:
                        assert results[-1]['text']=='限定内部'
                        tool='shell'
                        code='function handle(action,input,state){if(action==="reject")return http({url:"http://127.0.0.1:'+str(self.server.server_port)+'/reject",method:"POST"}).status; state.n=(state.n||0)+input;return state.n}'
                        html='<button data-ordinx-action="increment" data-ordinx-input="1">增加</button>'
                        cmd={'command':'printf %s '+shlex.quote(code)+' > panel.js; printf %s '+shlex.quote(html)+' > panel.html'}
                    elif i==3:cmd={'op':'publish','title':'面板','kind':'page','filename':'panel.html','companion':'panel.js','position':'left'}
                    elif i==4:cmd={'op':'schedule','minutes':30,'count':1,'calls':4,'body':'检查今日更新'}
                    elif i==5:
                        assert results[-1]['started']==False
                        tool='propose_service'
                        cmd={'title':'查询接口','method':'GET','auth':'Bearer','url':'https://example.invalid/list'}
                    else:
                        assert results[-1]['state']=='pending_owner_review'
                        answer='built'
                else:
                    page=next(x['id'] for x in items if x['kind']=='交互页')
                    if i==1:cmd={'op':'read','id':page}
                    elif i==2 and goal=='update':
                        cmd={'op':'publish','id':page,'kind':'page','title':'面板','body':results[1]['text']+'<p>新版</p>','program':results[1]['program']}
                    elif i==2:
                        assert b["model"]=='second' and "新版" in results[1]['text']
                        assert not any(x['kind']=='决定' for x in items)
                        cmd={'op':'publish','title':'整理','kind':'text','body':'第二个模型留下的内容','position':'right'}
                    elif i==3 and goal=='reuse':
                        cmd={'op':'invoke','id':page,'action':'increment','input':1}
                    elif i==4 and goal=='reuse':
                        assert results[-1]['result']==3
                        cmd={'op':'service','id':next(x['id'] for x in items if x['kind']=='service'),'input':{'q':'model'}}
                    else:
                        if goal=='reuse':assert results[-1]['text']=='real-response'
                        answer='reused' if goal=='reuse' else 'updated'
        elif goal=='watch':
            assert b['model']=='second'
            if i==0:
                ev=json.loads(start.splitlines()[1])
                cmd={'op':'file','id':ev['changed_source'],'path':ev['path']}
            elif i==1:
                assert results[0]['text'] in ('beta-updated','gamma-new','delta','retry-unchanged')
                cmd={'op':'notify','body':'有新交付'}
            else:answer={'beta-updated':'watch complete','gamma-new':'gamma complete','delta':'delta complete','retry-unchanged':'retried'}[results[0]['text']]
        elif goal=='timer':
            assert i==0
            cmd={'op':'list'}
        else:raise ValueError(goal)
        if cmd:choice={'finish_reason':'tool_calls','message':{'tool_calls':[{'id':str(i),'function':{'name':tool,'arguments':json.dumps(cmd)}}]}}
        else:choice={'finish_reason':'stop','message':{'content':answer}}
        payload=json.dumps({'choices':[choice]}).encode()
        self.send_response(200);self.send_header("Content-Type","application/json");self.send_header("Content-Length",str(len(payload)));self.end_headers()
        self.wfile.write(payload)
with tempfile.TemporaryDirectory(dir=Path(".local/tmp").resolve()) as t:
    tmp=Path(t);app=tmp/"Check.app"
    shutil.copytree("OrdinX.app",app)
    binary=app/"Contents/MacOS/OrdinX"
    subprocess.run(["swiftc","-swift-version","5","-DPROBE","-module-cache-path",".local/modules","-parse-as-library",*host_sources(legacy_views=True),"tests/PersonalProbe.swift","-o",binary],check=True)
    subprocess.run(["codesign","--force","--sign","-",app],check=True)
    src=tmp/"source";src.mkdir()
    (src/'result.txt').write_text('alpha')
    (tmp/'sibling').write_text('PRIVATE-HIDDEN')
    (src/'escape').symlink_to(tmp/'sibling')
    env={"PATH":"/usr/bin:/bin","CFFIXED_USER_HOME":t,"TMPDIR":t+"/","ORDINX_TEST_STORAGE":str(tmp/"library")}
    with ThreadingHTTPServer(('127.0.0.1',0),Host) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        for mode in ['first','restart']:
            print("personal phase:",mode,flush=True)
            subprocess.run([binary,tmp,str(server.server_port),mode,Path('.local/space.png').resolve()],check=True,timeout=25,env=env)
            assert not getattr(server,'fixture_failed',False), 'loopback fixture failed'
        server.shutdown()
    for f in (tmp/"library").rglob("*"):
        if f.is_file():assert all(key not in f.read_bytes() for key in [b"ONLY-TEST",b"SERVICE-ONLY",b"X-HIDDEN"]),f
    assert Host.service_calls==["/bound?q=model","/bound?q=workbench","/echo","/redirect","/denied"],Host.service_calls
    assert Host.sent==["build","update","reuse","watch","watch","watch","watch","watch","timer"],Host.sent
