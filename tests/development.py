from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
import json,tempfile,threading,subprocess,sys
w=Path(sys.argv[1])
command="""set -eu
cat > Example.swift <<'SWIFT'
import SwiftUI
let app=NSApplication.shared
_ = app.setActivationPolicy(.prohibited)
let button=NSButton(title:"Test",target:nil,action:nil)
button.setButtonType(.switch)
button.performClick(nil)
precondition(button.state == .on)
let view=NSHostingView(rootView:Text("preview"))
view.frame=NSRect(x:0,y:0,width:320,height:120)
view.layoutSubtreeIfNeeded()
print("UI_OK",view.fittingSize)
SWIFT
swiftc Example.swift -o Demo
./Demo
mkdir src
cat > Cargo.toml <<'TOML'
[package]
name="sample"
version="0.1.0"
edition="2024"
[dependencies]
serde_json="1"
TOML
echo 'fn main(){println!("{}",serde_json::json!("RUST_OK"));}' >src/main.rs
cargo run --offline
python3 - <<'PYTHON'
import socket
s=socket.socket()
s.bind(('127.0.0.1',0))
s.listen()
c=socket.socket()
c.connect(s.getsockname())
conn,addr=s.accept()
c.sendall(b'OK')
assert conn.recv(2)==b'OK'
print("LOOP_OK")
PYTHON
echo verified > outcome.txt
"""
class Fixture(BaseHTTPRequestHandler):
 def do_POST(self):
    b=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
    names=[t['function']['name'] for t in b['tools']]
    last=b['messages'][-1]
    text="passed"
    if last["role"]=="tool":
        print("tool result",last["content"][:1100],flush=True)
        if not all(marker in last["content"] for marker in ["UI_OK","RUST_OK","LOOP_OK","Verified-"]):text="failed"
    elif last["content"]=="on" and "verify_local" in names:
        text=None
    elif "verify_local" in names or last["content"]=="on":text="wrong permission"
    msg={'content':text} if text else {'tool_calls':[{'id':'t1','type':'function','function':{'name':'verify_local','arguments':json.dumps(dict(command=command,artifact='outcome.txt'))}}]}
    data=json.dumps({'choices':[{'finish_reason':'stop' if text else 'tool_calls','message':msg}]}).encode()
    self.send_response(200)
    self.send_header('Content-Type','application/json')
    self.send_header('Content-Length',str(len(data)))
    self.end_headers()
    self.wfile.write(data)
with tempfile.TemporaryDirectory(dir=w) as d,ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server:
 threading.Thread(target=server.serve_forever,daemon=True).start()
 env=dict(PATH='/usr/bin:/bin',TMPDIR=d+'/',CFFIXED_USER_HOME=d,ORDINX_TEST_STORAGE=d+'/Storage')
 subprocess.run([w/'Check.app/Contents/MacOS/OrdinX',str(server.server_port)],env=env,check=True,timeout=110)
