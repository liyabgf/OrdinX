"""Exercise real SwiftUI rendering and Rust draft selection through a loopback model."""
import json,base64,tempfile,threading,subprocess,shutil
from fixture_checks import checked_request
from host_sources import host_sources
from pathlib import Path
from http.server import ThreadingHTTPServer,BaseHTTPRequestHandler
ticks=chr(96)
sample="""## 中文排版

这就是所谓的**“技术垄断”**现象。
我认为**这是一个非常严重的问题。**所以……
**注意：**这里有问题。 **English**

- 第一个要点
- 第二个要点

| 结果 | 说明 |
| --- | --- |
| 已保留 | **第二版** |

> 这是一处引用

[回看出处](https://example.invalid) 和 """+ticks+"**原样**"+ticks+"\n\n"+ticks*3+"text\n**代码**\n"+ticks*3
class Peer(BaseHTTPRequestHandler):
    @checked_request
    def do_POST(self):
        b=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        tools=[t['function']['name'] for t in b['tools']]
        assert "display" in tools and "personal" not in tools
        m=b["messages"]
        goal=next(x["content"] for x in reversed(m) if x["role"]=="user" and isinstance(x["content"],str))
        results=[json.loads(x["content"]) for x in m if x["role"]=="tool"]
        n=len(results)
        if n:assert "result" in results[-1],str(results[-1])[:200]
        action=None
        tool="shell"
        if goal=="试一版":
            if not n:action={"command":"echo A > proof"}
        elif goal=="检查显示，再接着改":
            tool="display"
            if n==0:action={"op":"environment"}
            if n==1:
                host=results[0]["result"]
                assert host['draft_started_from']==1 and not host['workbench_access']
                assert host['approved_version']==0 and not host['can_modify_host']
                action={"op":"preview","image":True}
            if n==2:
                report=results[1]['result']
                assert report['bold_runs']==5 and report['links']==1,report
                assert {'heading','table','code','quote'} <= {block['type'] for block in report['blocks']}
                assert any('**代码**' in x['visible'] for x in report['blocks'])
                assert '**' not in report['blocks'][1]['visible']
                image=m[-1]['content'][-1]['image_url']['url']
                png=base64.b64decode(image.split(',')[1]);assert png.startswith(b'\x89PNG')
                Path('.local/verified-markdown.png').write_bytes(png)
                action={"op":"request_access","reason":"布局需经本人允许"}
            if n==3:
                assert results[-1]['result']['granted']==False
                assert "review shortcut" in results[-1]["result"]["status"]
                assert not any(isinstance(x.get('content'),list) for x in m)
                tool="shell";action={"command":"test \"$(cat proof)\" = A && echo B >> proof"}
            if n==4:assert results[-1]['result']['success']
        elif goal=="说明一下":
            if not n:action={"command":"cat proof"}
            else:assert results[-1]["result"]["text"]=="A\nB\n"
        elif goal=="跨重启续做":
            assert any(x.get('content')=='说明一下' for x in m)
            if not n:action={"command":"echo C >> proof"}
        elif goal=="另起一版":
            if not n:action={"command":"test ! -f proof && echo other > proof"}
            else:assert results[-1]["result"]["success"]
        else:raise ValueError(goal)
        if action:
            choice={"finish_reason":"tool_calls","message":{"tool_calls":[{"id":str(n),"function":{"name":tool,"arguments":json.dumps(action)}}]}}
        else:choice={"finish_reason":"stop","message":{"content":sample}}
        response=json.dumps({"choices":[choice]}).encode()
        self.send_response(200);self.send_header("Content-Type","application/json");self.send_header("Content-Length",str(len(response)));self.end_headers()
        self.wfile.write(response)
with tempfile.TemporaryDirectory(dir=Path('.local/tmp').resolve()) as t:
    tmp=Path(t);app=tmp/'Probe.app';shutil.copytree('OrdinX.app',app)
    binary=app/'Contents/MacOS/OrdinX'
    subprocess.run(['swiftc','-swift-version','5','-DPROBE','-module-cache-path','.local/modules','-parse-as-library',*host_sources(legacy_views=True),'tests/ReplyProbe.swift','tests/PanelProbe.swift','-o',binary],check=True)
    subprocess.run(['codesign','--force','--sign','-',app],check=True)
    env={'PATH':'/usr/bin:/bin','TMPDIR':t+'/','CFFIXED_USER_HOME':t,'ORDINX_TEST_STORAGE':str(tmp/'storage')}
    src=tmp/'source';src.mkdir()
    dest=tmp/'project'
    subprocess.run([binary.parent/'ox-core','init',src,dest],env=env,check=True)
    with ThreadingHTTPServer(('127.0.0.1',0),Peer) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        for step in ['first','second']:
            print("reply phase:",step,flush=True)
            subprocess.run([binary,dest,str(server.server_port),step],env=env,check=True,timeout=35)
            assert not getattr(server,'fixture_failed',False), 'loopback fixture failed'
        server.shutdown()
    versions=dest/'versions'
    assert not list((versions/'0/files').iterdir())
    for n,want in [(1,"A\n"),(2,"A\nB\n"),(4,"A\nB\nC\n"),(5,"other\n")]:
        assert (versions/str(n)/'files/proof').read_text()==want
        assert json.loads((versions/str(n)/'receipt.json').read_text())['answer']==sample
