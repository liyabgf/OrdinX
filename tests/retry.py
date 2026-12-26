"""Synthetic model failures; no real model, credentials or installation."""
import subprocess, tempfile, threading, socketserver, contextlib
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handshake(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.settimeout(5)
        if self.request.recv(1)==b'\x16':
            self.request.recv(16384)
            if self.server.alert:
                self.request.sendall(bytes([21,3,3,0,2,2,self.server.alert]))

class Fixture(BaseHTTPRequestHandler):
    requests = {}
    def log_message(self, *args): pass
    def do_POST(self):
        name=self.path[1:]
        body=self.rfile.read(int(self.headers['Content-Length']))
        seen=self.requests.setdefault(name,[])
        seen.append(body)
        status=int(name) if name.isdigit() else {'long':503,'quota':429,'background':504}.get(name,200)
        data=b'{}'
        mime='application/json'
        if name=='quota': data=b'{"error":{"type":"server_error","code":"insufficient_quota"}}'
        if name=='empty': data=b''
        if name=='embedded': data=b'{"error":{"type":"overloaded_error"}}'
        if status==200 and name not in ('empty','embedded'):
            mime='text/event-stream'
            data=b': ping\n\ndata: {"choices":[{"delta":{"role":"assistant"}}]}\n\n'
            if name in ('late','late-rate'): data+=b'data: {"choices":[{"delta":{"content":"partial"}}]}\n\n'
            if name=='tool': data+=b'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"part"}]}}]}\n\n'
            if name.endswith('-rate'): data+=b'data: {"error":{"code":"rate_limit_exceeded","message":"PRIVATE"}}\n\n'
            if name=='quota-stream': data+=b'data: {"error":{"type":"insufficient_quota"}}\n\n'
            if name=='invalid': data+=b'data: PRIVATE\n\n'
            if name=='recover' and len(seen)==2: data+=b'data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n'
        self.send_response(status)
        self.send_header('Content-Type',mime)
        self.send_header('Content-Length',str(len(data)+(100 if name in ('early-lost','late','tool') else 0)))
        if name!='recover': self.send_header('Retry-After','61' if name=='long' else '15')
        self.end_headers()
        self.wfile.write(data)

with tempfile.TemporaryDirectory() as root, HTTPServer(('127.0.0.1',0),Fixture) as server:
    binary=root+'/retry'
    subprocess.run(['swiftc','-swift-version','5','-parse-as-library','desktop/Core.swift','desktop/ProjectIO.swift','tests/RetryProbe.swift','-o',binary],check=True)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    with contextlib.ExitStack() as stack:
        origins=[]
        for alert in (None,40,70):  # EOF, handshake_failure, protocol_version
            peer=stack.enter_context(socketserver.TCPServer(('127.0.0.1',0),Handshake))
            peer.alert=alert
            threading.Thread(target=peer.serve_forever,daemon=True).start()
            stack.callback(peer.shutdown)
            origins.append('https://127.0.0.1:'+str(peer.server_address[1]))
        subprocess.run([binary,'http://127.0.0.1:'+str(server.server_port),*origins],check=True,timeout=40)
    expected = set("""408 429 500 502 503 504 521 522 523 524 525 529 empty embedded
                      early early-rate early-lost late tool late-rate quota quota-stream
                      invalid 401 526 long background recover""".split())
    assert Fixture.requests.keys()==expected, expected.symmetric_difference(Fixture.requests)
    for name,requests in Fixture.requests.items():
        assert len(requests)==(2 if name=='recover' else 1) and len(set(requests))==1,name
