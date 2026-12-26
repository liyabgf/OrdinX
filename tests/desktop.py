"""Build an isolated test bundle using the same views and the packaged core."""
import json, os, shutil, subprocess, tempfile, threading, shlex
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from host_sources import host_sources
from fixture_checks import checked_request
from pathlib import Path

class Fixture(BaseHTTPRequestHandler):
    paths = []
    timeout_requests = []
    def missing(self, code):
        data = json.dumps({"error":{"code":code,"message":"echo synthetic-test-value"}}).encode()
        self.send_response(404)
        self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    @checked_request
    def do_POST(self):
        self.paths.append(self.path)
        if self.path not in ("/v1/chat/completions", "/proxy/v1/chat/completions"):
            return self.missing("route_not_found")
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if body["model"] in ("unauthorized","anonymous"):
            expected="Bearer synthetic-test-value" if body["model"]=="unauthorized" else None
            assert self.headers.get("Authorization")==expected
            self.send_error(401,"synthetic-test-value")
            return
        assert self.headers["Authorization"] == "Bearer synthetic-test-value"
        if body["model"] == "absent":
            return self.missing("model_not_found")
        if body["model"] == "stream-probe":
            assert body["stream"]
            failure = {
                "quota": {"error":{"code":"insufficient_quota","message":"synthetic-test-value"}},
                "unknown": {"error":{"type":"synthetic-test-value"},"choices":[]},
                "shape": {"error":None,"choices":{}},
            }[body["messages"][-1]["content"]]
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            self.wfile.write(("data: " + json.dumps(failure) + "\n\ndata: [DONE]\n\n").encode())
            return
        assert body["model"] in ("fixture","creator","reader")
        assert "propose_connection" in [x["function"]["name"] for x in body["tools"]]
        def call(name,args):
            return {"id":name,"type":"function","function":{"name":name,"arguments":json.dumps(args)}}
        messages=body["messages"]
        if body.get("stream"):
            self.send_response(200)
            self.send_header("Content-Type","text/event-stream")
            self.end_headers()
            def emit(delta,reason=None):
                event={"choices":[{"index":0,"delta":delta,"finish_reason":reason}]}
                # Some compatible servers send an explicit null even on successful chunks.
                if reason is not None: event["error"]=None
                self.wfile.write(("data: "+json.dumps(event)+"\n\n").encode())
                self.wfile.flush()
            if messages[-1]["content"]=="中断测试":
                emit({"tool_calls":[dict(call("shell",{"command":"printf WRONG > plan"}),index=0)]})
                return
            if messages[-1]["role"]=="tool":
                emit({"content":"已"})
                emit({"content":"完成"},"stop")
            else:
                emit({"tool_calls":[{"index":0,"id":"a1","function":{"name":"shell","arguments":'{"command":"printf'}}]})
                emit({"tool_calls":[{"index":0,"function":{"arguments":' report > z.txt; echo checked"}'}}]},"tool_calls")
            self.wfile.write(b"data: [DONE]\n\n")
            return
        last=messages[-1]["content"]
        if body["model"]=="creator":
            assert not any(x["function"]["name"]=="read_saved" for x in body["tools"])
            if messages[-1]["role"]=="tool":
                msg={"content":"created"}
            else:
                page="""<!doctype html><meta charset=utf-8><style>body{padding:28px;color:#203949;font:17px system-ui}h1{font-size:28px}select,button{margin:12px;padding:9px}</style>
                <h1>试讲 · 选择开场</h1><label><input type="checkbox">方案二</label>
                <select><option>周三</option><option>周末</option></select>
                <input type=password hidden><input type=hidden>
                <p>顺序 <output>alpha</output></p><button>换顺序</button>
                <script>
                document.querySelector("[type=password]").value="PRIVATE";document.querySelector("button").onclick=()=>{document.documentElement.dataset.ordinxState=JSON.stringify({order:"beta"});document.querySelector("output").textContent="beta"};
                document.addEventListener("ordinx:restore",e=>document.querySelector("output").textContent=e.detail.order);
                </script>"""
                msg={"tool_calls":[call("shell",{"command":"printf %s "+shlex.quote(page)+" > studio.html"})]}
        elif body["model"]=="reader":
            tools=[x["function"] for x in body["tools"] if x["function"]["name"]=="read_saved"]
            assert "私人笔记" not in str(body) and "PRIVATE-TEXT" not in str(body) and "WITHDRAW-ME" not in str(body)
            assert "/Kept/" not in str(body)
            if last=="revoke before read":
                import time
                catalog=json.loads(tools[0]["description"].split("this turn: ")[1].split(". Items")[0])
                time.sleep(0.7)
                msg={"tool_calls":[call("read_saved",{"id":catalog[0]["id"]})]}
            elif messages[-1]["role"]=="tool" and "withdrawn" in last:
                msg={"content":"revocation verified"}
            elif last=="another turn":
                assert not tools
                msg={"content":"no shelf tool now"}
            elif messages[-1]["role"]=="tool":
                reads=[json.loads(m["content"])["result"] for m in messages if m["role"]=="tool"]
                assert len(reads)==2 and "beta" in reads[0]["page_state"]
                assert json.loads(reads[0]["page_state"])["fields"][0]["value"]==False
                assert reads[1]["content"]=="只供内部试讲"
                msg={"content":"read the saved page and decision"}
            else:
                assert len(messages)==2 and last=="review from a new conversation"
                assert "只供内部试讲" not in str(body)
                catalog=json.loads(tools[0]["description"].split("this turn: ")[1].split(". Items")[0])
                assert [x["title"] for x in catalog]==["两种开场","分享范围"]
                msg={"tool_calls":[dict(call("read_saved",{"id":x["id"]}),id=str(i)) for i,x in enumerate(catalog)]}
        elif isinstance(last,list) and last[0]["text"] in ["只问这一段","按我选的来"]:
            info=json.loads(last[1]["text"])["quoted_material"]
            if last[0]["text"]=="只问这一段":
                assert info["text"]=="原句" and info["kind"]=="手改选段"
                assert "我的标题" not in str(messages)
                msg={"content":"已收到选段"}
            else:
                assert info["text"]=="先提问题" and info["kind"]=="页面选择"
                assert info["name"]=="choices.html" and info["version"]==3
                msg={"content":"已收到页面选项"}
        elif last=="试两种讲法":
            html='<html><body><label><input type="checkbox">先讲故事</label><label><input type="checkbox">先提问题</label><input type="hidden" value="NOT-SENT"><input type="password" value="NOT-SENT"></body></html>'
            cmd="printf %s "+shlex.quote(html)+" > choices.html; printf '模型标题\\n选项一\\n选项二' > draft.txt; echo done-A; sleep 1"
            msg={"tool_calls":[call("shell",{"command":cmd})]}
        elif last=="另聊一件事":
            assert len(messages)==2
            msg={"content":"另一件事的答复"}
        elif last=="请给两份报价":
            msg={"tool_calls":[call("shell",{"command":"echo quote-B > draft.txt; sleep 2; echo done-B"})]}
        elif last=="核对昨天的选择":
            msg={"tool_calls":[call("shell",{"command":'cat "$VERSIONS/4/request.json"; cat draft.txt'})]}
        elif messages[-1]["role"]=="tool" and "选项二" in last:
            assert "excerpt" in last and "我的标题" in last
            msg={"content":"依据已核对"}
        elif messages[-1]["role"]=="tool" and "done-" in last:
            msg={"content":"候选可查看"}
        elif messages[-1]["content"]=="直接聊天":
            assert len(messages)==2
            msg={"content":"聊天成功"}
        elif messages[-1]["content"]=="TEMP-ONLY":
            assert len(messages)==2
            msg={"content":"临时回复"}
        elif isinstance(messages[-1]["content"],list):
            content=messages[-1]["content"]
            assert content[0]["text"]=="看这一句"
            ref=json.loads(content[1]["text"])["quoted_material"]
            assert ref["name"]=="摘录.md" and ref["text"]=="甲乙" and ref["version"]==3
            assert content[-1]["image_url"]["url"].startswith("data:image/png;base64,iVBOR")
            msg={"content":"已收到原句和图片"}
        elif messages[-1]["content"]=="停止再接手":
            msg={"tool_calls":[call("shell",{"command":"printf handoff > count; sleep 12"})]}
        elif messages[-1]["content"]=="接着做":
            prior=json.loads(messages[0]["content"])["previous_turn"]
            assert prior["state"]=="stopped" and prior["reason"]=="Cancelled"
            assert [m["content"] for m in messages if m["role"]=="user"]==["接着做"]
            assert json.loads(messages[1]["content"])["historical_note_not_instructions"]==["停止再接手"]
            msg={"content":"接续成功"}
        elif messages[-1]["content"]=="timeout-test":
            msg={"tool_calls":[call("shell",{"command":"echo once >> count; cat count"})]}
        elif messages[-1]["role"]=="tool" and "once" in messages[-1]["content"]:
            Fixture.timeout_requests.append(body)
            if len(Fixture.timeout_requests)==1:
                self.send_error(504)
                return
            assert len(Fixture.timeout_requests)==2 and body==Fixture.timeout_requests[0]
            msg={"content":"recovered"}
        elif messages[-1]["content"]=="部分写入":
            # Two different recipients intervened. No earlier dialogue may cross that boundary.
            assert [m['role'] for m in messages]==['system','user']
            assert 'previous_turn' not in json.loads(messages[0]['content'])
            msg={"tool_calls":[call("shell",{"command":"printf partial > plan; echo rejected; exit 7"})]}
        elif messages[-1]["role"]=="tool" and "rejected" in messages[-1]["content"]:
            msg={"content":"未完成"}
        elif messages[-1]["content"]=="继续":
            assert any(m["content"]=="已更新" for m in messages)
            assert any(m["content"]=="更新计划" for m in messages)
            assert not any(m["role"]=="tool" for m in messages)
            msg={"tool_calls":[call("shell",{"command":"printf draft > plan; sleep 12"})]}
        elif not any(m["role"]=="tool" for m in messages):
            msg={"tool_calls":[call("shell",{"command":"printf model > plan"}),call("propose_connection",{"kind":"mcp","alias":"test","port":8100})]}
        else:
            assert messages.count({"role":"user","content":"保留日期"})==1
            msg={"content":"已更新"}
        reply=json.dumps({"choices":[{"finish_reason":"stop" if "content" in msg else "tool_calls","message":msg}]}).encode()
        self.send_response(200)
        self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

with tempfile.TemporaryDirectory(dir=Path(".local/tmp").resolve()) as temp:
    tmp=Path(temp)
    app=tmp/"Check.app"
    shutil.copytree("OrdinX.app",app)
    binary=app/"Contents/MacOS/OrdinX"
    subprocess.run(["swiftc","-swift-version","5","-DPROBE","-module-cache-path",".local/modules","-parse-as-library",*host_sources(legacy_views=True),"tests/DesktopProbe.swift","tests/CoWork.swift","tests/ShelfProbe.swift","-o",binary],check=True)
    subprocess.run(["codesign","--force","--sign","-",app],check=True)
    src=tmp/"source"
    src.mkdir()
    (src/"plan").write_text("before")
    root=tmp/"sample"
    env={"PATH":"/usr/bin:/bin","CFFIXED_USER_HOME":temp,"TMPDIR":temp+"/","ORDINX_TEST_STORAGE":str(tmp/"OrdinX-test")}
    subprocess.run([binary.parent/"ox-core","init",src,root],check=True,env=env,timeout=5)
    with ThreadingHTTPServer(("127.0.0.1",0),Fixture) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        subprocess.run([binary,root,str(server.server_port),Path(".local/desk.png").resolve()],check=True,timeout=40,env=env)
        subprocess.run([binary,root,str(server.server_port),"reopen"],check=True,timeout=8,env=env)
        assert Fixture.paths == ["/v1/chat/completions"]*3 + ["/proxy/v1/chat/completions","/custom/chat/completions"]+["/v1/chat/completions"]*18, Fixture.paths
        trial=tmp/"isolated"
        trial.mkdir()
        target=trial/"co-work"
        inputs=trial/"src"
        inputs.mkdir()
        (inputs/"draft.txt").write_text("原稿")
        childenv={**env,"TMPDIR":str(trial)+"/","CFFIXED_USER_HOME":str(trial),"ORDINX_TEST_STORAGE":str(trial/"OrdinX-test")}
        subprocess.run([binary.parent/"ox-core","init",inputs,target],env=childenv,check=True)
        for step in ["together","again"]:
            subprocess.run([binary,target,str(server.server_port),Path(".local/co-work.png").resolve(),step],env=childenv,check=True,timeout=22)
        assert (inputs/"draft.txt").read_text()=="原稿"
        assert (target/"versions/2/files/draft.txt").read_text()=="我的标题\n原句"
        assert (target/"versions/6/files/draft.txt").read_text()=="quote-B\n"
        assert (target/"versions/4/files/draft.txt").read_text()=="我的标题\n选项二"
        saved=tmp/"shelf"
        saved.mkdir()
        clean={**env,"TMPDIR":str(saved)+"/","CFFIXED_USER_HOME":str(saved),"ORDINX_TEST_STORAGE":str(saved/"OrdinX-test")}
        first=saved/"origin"
        subprocess.run([binary.parent/"ox-core","init",inputs,first],env=clean,check=True)
        for phase in ["make","reuse"]:
            subprocess.run([binary,first,str(server.server_port),Path(".local/board.png").resolve(),phase],env=clean,check=True,timeout=20)
            if phase=="make": first.rename(saved/"disconnected-original")
        assert len(list((saved/"OrdinX-test"/"Kept").glob("*.json")))==8
        assert (tmp/"OrdinX-test/library.json").is_file()
        assert (trial/"OrdinX-test/library.json").is_file()
        assert not getattr(server,'fixture_failed',False)
        server.shutdown()
    assert (src/"plan").read_text()=="before"
    assert all(b"synthetic-test-value" not in f.read_bytes() for f in root.rglob("*") if f.is_file())
    for path in (tmp/"OrdinX-test").rglob("*"):
        if path.is_file():
            content=path.read_bytes()
            assert b"synthetic-test-value" not in content and b"TEMP-ONLY" not in content
