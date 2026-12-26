"""Build without either Classic view source. Synthetic storage and loopback only."""
import json,os,plistlib,shutil,subprocess,tempfile,threading,time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from host_sources import host_sources
from pathlib import Path

class Model(BaseHTTPRequestHandler):
    def do_POST(self):
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.path=='/v1/chat/completions' and 'Authorization' not in self.headers
        assert 'agent-home-fixture' in str(body['messages']) and 'PRIVATE' not in str(body)
        self.server.received.append(body['messages'][-1]['content'])
        time.sleep(2.6)
        data=json.dumps({'choices':[{'finish_reason':'stop','message':{'role':'assistant','content':'alive'}}]}).encode()
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        try:self.wfile.write(data)
        except BrokenPipeError:pass

def main():
    with tempfile.TemporaryDirectory() as tmp:
        root=Path(tmp)
        app=root/'Isolation.app'
        bin=app/'Contents/MacOS'
        bin.mkdir(parents=True)
        info=dict(CFBundleExecutable='Isolation',CFBundleIdentifier='local.ordinx.isolationprobe',CFBundlePackageType='APPL',NSAppTransportSecurity={'NSAllowsLocalNetworking':True})
        (bin.parent/'Info.plist').write_bytes(plistlib.dumps(info))
        sources=host_sources()
        subprocess.run(['swiftc','-swift-version','5','-parse-as-library','-DPROBE',*sources,'tests/IsolationProbe.swift','-o',bin/'Isolation'],check=True)
        subprocess.run(['swiftc','-swift-version','5','-DPROBE','desktop/monitor/main.swift','-o',bin/'ox-monitor'],check=True)
        subprocess.run(['swiftc','tests/fault-core.swift','-o',bin/'fault-core'],check=True)
        subprocess.run(['cargo' ,'build','--locked','--offline','--bin','ordinx','--target-dir',root/'target'],check=True)
        shutil.copy2(root/'target/debug/ordinx',bin/'ox-core')
        subprocess.run(['codesign','--force','--sign','-',app],check=True)
        store=root/'storage'
        store.mkdir()
        index=store/'library.json'
        index.write_text('PRIVATE invalid project index')
        env=dict(HOME=tmp,CFFIXED_USER_HOME=tmp,TMPDIR=tmp+'/',PATH='/usr/bin:/bin',ORDINX_TEST_STORAGE=str(store))
        with ThreadingHTTPServer(('127.0.0.1',0),Model) as http:
            http.received=[]
            threading.Thread(target=http.serve_forever,daemon=True).start()
            try:
                for arg in (str(http.server_port),'reopen'):
                    subprocess.run([bin/'Isolation',arg],env=env,check=True,timeout=25)
                    assert index.read_text()=='PRIVATE invalid project index'
                assert http.received in (['agent'],['agent','stop']),http.received
            finally:http.shutdown()
if __name__=='__main__':main()
