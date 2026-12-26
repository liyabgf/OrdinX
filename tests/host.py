"""Build an isolated host probe from the draft. Only a local model receives synthetic prompts."""
from permissions import permissions
import argparse
import json
import plistlib
import os
from host_sources import host_sources
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Model(BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.lookups.append(self.path)
        assert not int(self.headers.get('Content-Length',0))
        assert self.headers.get('Authorization') == (None if self.path=='/v1/models' else 'Bearer test-catalog-key')
        if self.path=='/redirect/models':
            self.send_response(302)
            self.send_header('Location','/other/models')
            self.end_headers()
            return
        if self.path=='/denied/models':
            self.send_error(401,'test-catalog-key')
            return
        rows=[{'id':'z-test'}, {'id':'local-fixture'}, {'id':' z-test '}, {}, None,
              {'id':'bad\nid'}, {'id':' '}, {'id':False}]
        if self.path=='/empty/models': rows=[]
        if self.path=='/proxy/v1/models': rows.append({'id':'test-catalog-key'})
        data=json.dumps({'data':rows}).encode()
        self.send_response(200)
        self.send_header('Content-Type','application/json')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.path == '/v1/chat/completions' and 'Authorization' not in self.headers
        assert request['model'] == 'local-fixture' and 'PRIVATE-' not in json.dumps(request)
        users = [m['content'] for m in request['messages'] if m['role'] == 'user']
        self.server.requests.append(request)
        if users==['after-tool'] and len(self.server.requests)==1:
            call=dict(id='observe',type='function',function=dict(name='context',arguments='{"op":"list"}'))
            data=json.dumps(dict(choices=[dict(finish_reason='tool_calls',message=dict(tool_calls=[call]))])).encode()
            self.send_response(200)
            self.send_header('Content-Type','application/json')
            self.send_header('Content-Length',str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if users in (["change"],["limit"],["grant"],["cancel"],["after-tool"]):
            self.server.times.append(time.monotonic())
            self.send_error(504)
            return
        assert all("Writable project draft" not in str(tool) for tool in request["tools"])
        users=[s for s in users if "standing_owner_request" not in s]
        if users and users[0]=="agent":
            assert any('agent-home-fixture' in m['content'] and 'historical_note_not_instructions' in m['content']
                       for m in request['messages'] if m['role']=='assistant')
        if users == ["agent"] and len(self.server.requests)==1:
            self.send_error(504)
            return
        if users and users[-1]=='explicit-send':
            assert request['messages'][0]['role']=='system'
            msgs=request['messages'][1:]
            assert len(msgs)==14 and 'historical_note_not_instructions' in msgs[0]['content']
            assert 'line-0' in msgs[0]['content']
            assert [m['content'] for m in msgs[1:-1]]==['line-'+str(i) for i in range(4,16)]
            text='rescued'
        elif users == ['agent']:
            # Give the desktop inbox time to receive the supplement while the model is answering.
            time.sleep(0.35)
            text = 'first answer'
        else:
            assert users == ['agent', 'one-note'], users
            text = 'received'
        data = json.dumps({'choices': [{'finish_reason': 'stop', 'message': {'content': text}}]}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def probe(root, binary):
    core = binary.parent/'ox-core'
    env = {'PATH': '/usr/bin:/bin', 'CFFIXED_USER_HOME': str(root), 'TMPDIR': str(root)+'/',
           'ORDINX_TEST_STORAGE': str(root/'isolated')}
    source = root/'source'
    source.mkdir()
    (source/'base.txt').write_text('fixture')
    project = root/'project'
    subprocess.run([core, 'init', source, project], check=True, timeout=10, env=env)
    with ThreadingHTTPServer(('127.0.0.1', 0), Model) as server:
        server.requests = []
        server.lookups = []
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run([binary, project, str(server.server_port)], check=True, env=env, timeout=35)
        finally:
            server.shutdown()
        assert server.lookups==['/v1/models','/proxy/v1/models','/redirect/models','/denied/models','/empty/models']
        assert len(server.requests)==3 and server.requests[0]==server.requests[1]
    assert not (project/'versions/1').exists()
    assert not list((root/'isolated').glob('*/chat'))
    assert (source/'base.txt').read_text()=='fixture'
    subprocess.run([binary,project,'1','reopen'],check=True,env=env,timeout=10)


SHORT=('draft','cancel','after-tool','change','grant')
LONG=('limit',)

def recovery(root,binary,groups):
    core=binary.parent/'ox-core'
    for group in groups:
        test=root/group
        test.mkdir()
        env={'PATH':'/usr/bin:/bin','CFFIXED_USER_HOME':str(test),'TMPDIR':str(test)+'/',
             'ORDINX_TEST_STORAGE':str(test/'isolated')}
        src=test/'empty'
        src.mkdir()
        project=test/'project'
        subprocess.run([core,'init',src,project],env=env,check=True,timeout=10)
        if group=='draft':
            for mode in ('draft','restore','cleared'):
                subprocess.run([binary,project,'1',mode],env=env,check=True,timeout=10)
            print('draft recovery passed',flush=True)
            continue
        with ThreadingHTTPServer(('127.0.0.1',0),Model) as server:
            server.requests=[]
            server.times=[]
            threading.Thread(target=server.serve_forever,daemon=True).start()
            try:
                subprocess.run([binary,project,str(server.server_port),group],env=env,check=True,timeout=150)
            finally:
                server.shutdown()
            if group=='after-tool':
                assert len(server.requests)==2 and server.requests[-1]['messages'][-1]['role']=='tool'
                subprocess.run([binary,project,'1','check-stop'],env=env,check=True,timeout=10)
                print('stop after tool / reboot / damaged neighbor / explicit dismissal passed',flush=True)
                continue
            assert len(server.requests)==(5 if group=='limit' else 1)
            assert all(body==server.requests[0] for body in server.requests)
            if group=='limit':
                for i,wait in enumerate([10,20,30,60]):
                    assert wait-.1 <= server.times[i+1]-server.times[i] < wait+5
            print(group,'passed',len(server.requests),flush=True)


def rescue(root,binary):
    test=root/'rescue'
    store=test/'isolated'
    store.mkdir(parents=True)
    project=test/'project'
    version=project/'versions/27'
    version.mkdir(parents=True)
    env={'PATH':'/usr/bin:/bin','CFFIXED_USER_HOME':str(test),'TMPDIR':str(test)+'/',
         'ORDINX_TEST_STORAGE':str(store)}
    def run(mode,port=1):
        subprocess.run([binary,project,str(port),'rescue-'+mode],env=env,check=True,timeout=12)
    launch=root/'launch'
    launch.mkdir()
    subprocess.run([binary,launch,'1','launch'],check=True,timeout=12,
                   env=dict(env,CFFIXED_USER_HOME=str(launch),TMPDIR=str(launch)+'/',
                            ORDINX_TEST_STORAGE=str(launch/'isolated')))
    index=store/'library.json'
    index.write_text('not JSON')
    run('damaged')
    place=dict(path=str(project),title='PRIVATE-TITLE',file='',base=20,version=20,pane='talk',input='PRIVATE-DRAFT')
    index.write_text(json.dumps(dict(places=[place],address='',model='',streaming=False)))
    (version/'request.json').write_text(json.dumps({'request':{'goal':'PRIVATE-GOAL'}}))
    run('start')
    marker,=(store/'Direct/Recovery').glob('*.json')
    item=json.loads(marker.read_text())
    receipt=store/'Direct'/item['folder']/'receipt.json'
    receipt.write_text(json.dumps(dict(run_id=str(uuid.uuid4()),state='conversation',answer='wrong run')))
    run('mismatch')
    receipt.write_text(json.dumps(dict(run_id=item['id'],state='conversation',answer='recovered reply')))
    (version/'receipt.json').write_text(json.dumps(dict(version=27,state='review',answer='PRIVATE-ANSWER')))
    with ThreadingHTTPServer(('127.0.0.1',0),Model) as server:
        server.requests=[]
        threading.Thread(target=server.serve_forever,daemon=True).start()
        try:
            run('finish',server.server_port)
        finally:
            server.shutdown()
        assert len(server.requests)==1
    assert not marker.exists() and receipt.exists()
    print('rescue / crash / scoped recall / one explicit send passed',flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode=parser.add_mutually_exclusive_group()
    mode.add_argument('--short',action='store_true',help='default suite except --retry-only')
    mode.add_argument('--preview', action='store_true', help='open the isolated native window after the tests')
    mode.add_argument('--retry-only',action='store_true',help='check the full 120-second retry schedule separately')
    mode.add_argument('--rescue-only',action='store_true')
    parser.add_argument('--live-ax',action='store_true',help='require existing AX grant; briefly focus a synthetic child window')
    mode.add_argument('--permissions-only',action='store_true')
    options = parser.parse_args()
    if not __debug__: parser.error('assertions required')
    if options.live_ax and (options.retry_only or options.rescue_only):
        parser.error('--live-ax requires permissions checks')
    stop = None
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        app = root/'OwnerProbe.app'
        binary = app/'Contents/MacOS/OwnerProbe'
        binary.parent.mkdir(parents=True)
        with (app/'Contents/Info.plist').open('wb') as f:
            plistlib.dump(dict(CFBundleExecutable='OwnerProbe', CFBundleIdentifier='local.ordinx.ownerprobe',
                               CFBundlePackageType='APPL', NSAppTransportSecurity={'NSAllowsLocalNetworking': True}), f)
        swift = ['swiftc', '-whole-module-optimization', '-Onone', '-swift-version', '5', '-parse-as-library', '-module-cache-path', str(root/'modules')]
        sources = host_sources(legacy_views=True)
        subprocess.run(['swiftc','-swift-version','5','desktop/monitor/main.swift','-o',binary.parent/'ox-monitor'],check=True)
        subprocess.run([*swift,'desktop/MessageKeys.swift','desktop/PanelWire.swift','desktop/WorkerLaunch.swift','desktop/WorkerChannel.swift',*sorted(Path('desktop/panel').glob('*.swift')),'-o',binary.parent/'ox-panel'],check=True)
        subprocess.run([*swift,'-DPROJECT_CLIENT','desktop/MessageKeys.swift','desktop/ProjectWire.swift','desktop/SharedStyle.swift','desktop/SelectableText.swift','desktop/ReplyView.swift',*sorted(Path('desktop/client').glob('*.swift')),'-o',binary.parent/'ox-project'],check=True)
        subprocess.run([*swift, '-typecheck', *host_sources()], check=True)
        print('PASS shipping host typecheck; runtime probe includes legacy views',flush=True)
        subprocess.run([*swift, '-DPROBE', *(['-DHOST_AX','tests/ComputerUIProbe.swift'] if options.live_ax else []), *sources, 'tests/HostProbe.swift', 'tests/PermissionsProbe.swift', '-o', binary], check=True)
        env = os.environ.copy()
        subprocess.run(['cargo', 'build', '--locked', '--offline', '--target-dir', root/'build', '--bin', 'ordinx'],
                       env=env, check=True)
        shutil.copy2(root/'build/debug/ordinx', binary.parent/'ox-core')
        subprocess.run(['codesign', '--force', '--sign', '-', app], check=True)
        if options.retry_only:
            recovery(root,binary,groups=LONG)
            return
        if not options.rescue_only:
            stop = permissions(root,binary,options.live_ax)
        if not options.permissions_only:
            rescue(root,binary)
            if not options.rescue_only:
                probe(root,binary)
                recovery(root,binary,SHORT if options.short else SHORT+LONG)
        if options.preview:
            # Deliberately compile with the test storage and credential adapters,
            # but run the real delegate, status menu and window entry points.
            subprocess.run([*swift, '-DPROBE', '-DOWNER_PREVIEW', *sources, '-o', binary], check=True)
            resources = app/'Contents/Resources'
            resources.mkdir(exist_ok=True)
            shutil.copy2('desktop/Assets/Badge.png', resources)
            shutil.copy2('desktop/worker/program.sb', resources)
            subprocess.run(['swiftc', '-swift-version', '5', '-module-cache-path', str(root/'modules'),
                            'desktop/worker/main.swift', '-o', binary.parent/'ox-program'], check=True)
            subprocess.run(['codesign', '--force', '--sign', '-', app], check=True)
            trial = root/'preview'
            trial.mkdir()
            env = {'PATH': '/usr/bin:/bin', 'CFFIXED_USER_HOME': str(trial), 'TMPDIR': str(trial)+'/',
                   'ORDINX_TEST_STORAGE': str(trial/'data')}
            print('临时预览，仅用测试数据。退出应用后临时目录会删除。', flush=True)
            subprocess.run([binary, '--safe-mode'], env=env, check=True)
    if stop=='EPERM':
        print('INCOMPLETE: delayed write occurred (EPERM); other selected checks passed')
        raise SystemExit(77)
    if stop: print('PASS revoke: running marker observed, no delayed write')


if __name__ == '__main__':
    main()
