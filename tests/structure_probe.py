"""Mac cross-process regression tests. Synthetic storage and loopback only."""
import json, os, plistlib, re, shutil, subprocess, tempfile, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from host_sources import host_sources
from pathlib import Path

os.chdir(Path(__file__).resolve().parents[1])
seen = []


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        m = req['messages']
        rows = [(r['role'], r.get('content')) for r in m if r['role'] != 'system']
        seen.append(rows)
        last = rows[-1][1]
        msg = {'content': '   ' if last == 'BLANK' else 'DONE'}
        if last == 'HISTORY':
            msg = dict(content='TOOL_PREFACE', tool_calls=[dict(id='c', type='function',
                function=dict(name='context', arguments='{"op":"list"}'))])
        packet = dict(choices=[dict(message=msg, finish_reason='tool_calls' if 'tool_calls' in msg else 'stop')])
        data = json.dumps(packet).encode()
        refused = rows[0][1] in ('FIRST','REPEAT')
        self.send_response(400 if refused else 200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


with tempfile.TemporaryDirectory() as tmp, ThreadingHTTPServer(('127.0.0.1', 0), Fixture) as server:
    base = Path(tmp)
    mac = base/'Diagnostic.app/Contents/MacOS'
    mac.mkdir(parents=True)
    exe = mac/'Diagnostic'
    (mac.parent/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable=exe.name,
        CFBundleIdentifier='local.ordinx.structure', CFBundlePackageType='APPL',
        NSAppTransportSecurity={'NSAllowsLocalNetworking': True})))
    subprocess.run(['cargo','build','--offline','--locked','--bin','ordinx'],check=True)
    shutil.copy2(Path(os.environ.get('CARGO_TARGET_DIR','target'))/'debug/ordinx',mac/'ox-core')
    sources = host_sources()
    subprocess.run(['swiftc','-whole-module-optimization','-Onone','-swift-version','5','-parse-as-library','-DPROBE',*sources,
                    'tests/StructureProbe.swift','-o',exe],check=True)
    # Project control: same fixture messages, through the project's desktop protocol.
    src, project = base/'empty', base/'project'
    src.mkdir()
    subprocess.run([mac/'ox-core','init',src,project],check=True,capture_output=True)
    for goal in ['HISTORY','NEXT']:
        start = dict(op='run',model='fixture',endpoint='http://127.0.0.1:1',account='A',goal=goal,base=0)
        records = [start]
        if goal == 'HISTORY':
            tool = dict(id='c',type='function',function=dict(name='context',arguments='{"op":"list"}'))
            records.append(dict(choices=[dict(message=dict(content='TOOL_PREFACE',tool_calls=[tool]),finish_reason='tool_calls')]))
        records.append(dict(choices=[dict(message=dict(content='DONE'),finish_reason='stop')]))
        # Keep stdin open until receipt: EOF is a cancellation, not a delimiter.
        with subprocess.Popen([mac/'ox-core','desktop',project],stdin=-1,stdout=-1,text=True) as proc:
            try:
                print(json.dumps(start),file=proc.stdin,flush=True)
                for line in proc.stdout:
                    event=json.loads(line)
                    if event['event']=='request':
                        if goal=='NEXT':
                            expected=[(m['role'],m['content']) for m in event['messages'] if m['role']!='system']
                            assert expected==[('user','HISTORY'),('assistant','DONE'),('user','NEXT')]
                            print('PROJECT next:',[(m['role'],m['content']) for m in event['messages'] if m['role']!='system'],flush=True)
                        print(json.dumps(records.pop(1)),file=proc.stdin,flush=True)
                    if event['event']=='receipt':
                        if event['value']['answer']!='DONE' or len(records)!=1: raise RuntimeError('Invalid project control')
                        break
                else: raise RuntimeError('Missing project receipt')
                if proc.wait(timeout=5): raise RuntimeError('Project failed')
            finally:
                if proc.poll() is None: proc.kill()
    threading.Thread(target=server.serve_forever,daemon=True).start()
    try:
        for mode in ['BLANK','HISTORY','FIRST','reopen','REPEAT','PROJECT','project-reopen',
                     'job-normal','job-deferred','job-safe','job-abandon','job-interrupted']:
            root = base/{'reopen':'FIRST','project-reopen':'PROJECT'}.get(mode,mode)
            root.mkdir(exist_ok=True)
            seen.clear()
            subprocess.run([exe,str(server.server_port),mode],check=True,timeout=15,
                env=dict(os.environ,ORDINX_TEST_STORAGE=str(root)))
            if mode == 'FIRST' and seen != [[('user','FIRST'),('user','SECOND')]]:
                raise RuntimeError('Timing did not exercise joint first request; inconclusive')
            if mode == 'HISTORY' and (len(seen)!=3 or seen[-1]!=expected):
                raise RuntimeError('Missing history fixture')
            if mode == 'BLANK' and seen != [[('user','BLANK')]]: raise RuntimeError('Missing blank fixture')
            if mode=='PROJECT': assert seen==[[('user','FIRST'),('user','FIRST'),('user','SECOND')]]
            if mode=='REPEAT': assert seen==[[('user','REPEAT')]*3]
            if mode.startswith('job-'):
                expected_calls = [[('user', 'SCHEDULED')]] if mode in ('job-normal','job-deferred') else []
                assert seen == expected_calls, (mode, seen)
            if mode.endswith('reopen') and seen: raise RuntimeError('Unexpected resend')
            print(mode, 'requests:',len(seen), 'last:',seen[-1:] or '-',flush=True)
    finally:
        server.shutdown()
