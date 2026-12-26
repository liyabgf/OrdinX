"""Local-only transport and workbench integration. No user browser or real provider."""
import json, tempfile, threading, subprocess, shutil, shlex, urllib.parse
from fixture_checks import checked_request
from host_sources import host_sources
from pathlib import Path
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer

class Site(BaseHTTPRequestHandler):
    accesses=[]
    def send_data(self,content,mime='text/html; charset=utf-8'):
        if isinstance(content,str):content=content.encode()
        self.send_response(200);self.send_header("Content-Type",mime)
        self.send_header("Content-Length",str(len(content)));self.end_headers()
        self.wfile.write(content)
    @checked_request
    def do_GET(self):
        assert not self.headers.get('Authorization')
        Site.accesses.append(self.path)
        if self.path.startswith('/search?'):
            assert urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)['q']==['材料 + 例子']
            return self.send_data('<a href="/article">first source</a>')
        if self.path=='/article':
            return self.send_data('<input placeholder="keyword"><button onclick="document.querySelector(\'output\').textContent=document.querySelector(\'input\').value">test</button><output></output>')
        if self.path=='/file':return self.send_data(bytes([0,255,1,2,3]),'application/octet-stream')
        if self.path=='/api':return self.send_data('41','text/plain')
        self.send_error(404)
    @checked_request
    def do_POST(self):
        assert self.path=='/v1/chat/completions' and self.headers['Authorization']=='Bearer TEST-ONLY'
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert any(t["function"]["name"]=="web" for t in body["tools"])
        results=[json.loads(x['content']) for x in body['messages'] if x['role']=='tool']
        origin='http://127.0.0.1:'+str(self.server.server_port)
        operations=[
            {"op":"search","query":"材料 + 例子"},
            {"op":"click","index":0},
            {"op":"fill","index":0,"text":"real selection"},
            {"op":"click","index":1},
            {"op":"request","url":origin+"/api"},
            {"op":"download","url":origin+"/file","filename":"report.bin"}
        ]
        n=len(results)
        if n:print(n,str(results[-1])[:360],flush=True)
        if n:assert "result" in results[-1],results[-1]
        if n==7:assert results[-1]["result"]["success"],results[-1]
        if n==1: assert 'first source' in results[-1]['result']['text']
        if n==2: assert results[-1]['result']['url'].endswith('/article')
        if n==4: assert 'real selection' in results[-1]['result']['text']
        if n==5: assert results[-1]['result']['text']=='41'
        if n==6: assert results[-1]['result']['bytes']==5
        if n<len(operations): tool,command='web',operations[n]
        else:
            page="""<button style="width:180px;height:80px" data-ordinx-action="fetch" data-ordinx-input="1">查询</button><output>untouched</output>
            <script>document.addEventListener('ordinx:result',e=>document.querySelector('output').textContent=e.detail.result||e.detail.error)</script>"""
            code='function handle(action,input,state){if(action==="tick")return "tick";if(action==="count"){state.count=(state.count||0)+input;return state.count;} return http({url:"'+origin+'/api"}).text;}'
            tool,command='shell',{'command':'printf %s '+shlex.quote(page)+' > lookup.html; printf %s '+shlex.quote(code)+' > lookup.js'}
        if n<=len(operations):
            choice={"finish_reason":"tool_calls","message":{"tool_calls":[{"id":str(n),"function":{"name":tool,"arguments":json.dumps(command)}}]}}
        else: choice={"finish_reason":"stop","message":{"content":"ready"}}
        self.send_data(json.dumps({'choices':[choice]}),'application/json')
with tempfile.TemporaryDirectory(dir=Path(".local/tmp").resolve()) as temp:
    tmp=Path(temp);app=tmp/"Probe.app"
    shutil.copytree("OrdinX.app",app)
    binary=app/"Contents/MacOS/OrdinX"
    subprocess.run(["swiftc","-swift-version","5","-DPROBE","-module-cache-path",".local/modules","-parse-as-library",*host_sources(legacy_views=True),"tests/OnlineProbe.swift","-o",binary],check=True)
    subprocess.run(["codesign","--force","--sign","-",app],check=True)
    src=tmp/"source";src.mkdir()
    root=tmp/"sample"
    env={"PATH":"/usr/bin:/bin","CFFIXED_USER_HOME":temp,"TMPDIR":temp+"/","ORDINX_TEST_STORAGE":str(tmp/"test")}
    subprocess.run([binary.parent/"ox-core","init",src,root],check=True,env=env,timeout=5)
    with ThreadingHTTPServer(("127.0.0.1",0),Site) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        for mode in ['first','restart']:
            print("online phase:",mode,flush=True)
            subprocess.run([binary,root,str(server.server_port),mode],check=True,timeout=36,env=env)
            assert not getattr(server,'fixture_failed',False), 'loopback fixture failed'
        server.shutdown()
    assert Site.accesses.count("/api")==2,Site.accesses
    assert all(b"TEST-ONLY" not in f.read_bytes() for f in root.rglob("*") if f.is_file())
