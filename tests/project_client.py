"""Independent project surface. No Classic sources, synthetic storage and loopback only."""
import json,os,plistlib,shutil,subprocess,tempfile,threading,time
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from host_sources import host_sources
from pathlib import Path

class Fixture(BaseHTTPRequestHandler):
    def do_POST(self):
        body=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        last=body['messages'][-1]
        self.server.goals.append(last['content'] if last['role']=='user' else 'tool')
        if last['content'] in ('after-revoke','template-bare'):
            assert 'PRIVATE' not in str(body) and 'computer' not in [t['function']['name'] for t in body['tools']]
            prior=['template-grow','template-ok','after-revoke'] if last['content']=='after-revoke' else ['after-revoke','continued','template-bare']
            assert [m['content'] for m in body['messages'][-3:]]==prior
            event={'choices':[{'index':0,'delta':{'content':'continued'},'finish_reason':'stop'}]}
            self.send_response(200);self.send_header('Content-Type','text/event-stream');self.end_headers()
            self.wfile.write(('data: '+json.dumps(event)+'\n\ndata: [DONE]\n\n').encode());return
        if last['content'] in ('template-grow','template-regrow','template-save','template-load','template-rescue') or last.get('tool_call_id','').startswith('tpl'):
            assert 'panel_save' in str(body['tools'])
            goal=next(m['content'] for m in reversed(body['messages']) if m['role']=='user')
            n=0 if last['role']=='user' else int(last['tool_call_id'][3:])+1
            v=json.loads(last['content']) if n else {}
            r=v.get('result',{})
            def spec(title):return dict(title=title,body=[dict(type='slider',id='light'),dict(type='chat')],values={'light':'43'})
            args=None
            if goal in ('template-grow','template-regrow'):
                assert 'drawing' in str(body['tools'])
                if goal=='template-regrow' and not n:
                    assert 'PRIVATE' not in str(body)
                    assert [m['content'] for m in body['messages'][-3:]]==['template-bare','continued',goal]
                if n==0:args=dict(op='panel_list')
                if n==1:
                    assert r['items']==[] and r['invalid']==1
                    args=dict(op='panel_windows')
                if n==2:
                    assert not r['items']
                    view=spec(goal)
                    view['drawing']='function handle(a,i,s){return [{x:20,y:20,w:+i.values.light}]}'
                    args=dict(op='panel_show',input=view)
                if n in (3,5):
                    assert r['queued'];time.sleep(1.1);args=dict(op='panel_read')
                if n in (4,6):
                    assert r['rendered'] and r['drawingStatus']=='disabled' and 'drawing' in r['spec'],r
                    if n==4:args=dict(op='panel_show',id=r['id'],input=dict(values={'light':'32'}))
                    else:
                        assert r['values']['light']=='32'
                        if goal=='template-regrow':args=dict(op='panel_delete',id=r['id'])
                if n==7:
                    assert r['deleted'];args=dict(op='panel_windows')
                if n==8:assert not r['items']
            elif goal=='template-save':
                if n==0:args=dict(op='panel_show',input=spec('原版'))
                if n in (1,5):args=dict(op='panel_read')
                if n in (2,6):args=dict(op='panel_save',title='工作台',body='文档阅读',id=r['id'],input=dict(version=1 if n==2 else 2,reviewed=True,values=n==6))
                if n in (3,7):
                    assert r['staged']
                    if n==3:args=dict(op='panel_read')
                if n==4:args=dict(op='panel_show',id=r['id'],input=dict(spec('改版'),drawing='function handle(){return []}'))
            else:
                if n==0:args=dict(op='panel_list',title='阅读')
                if n==1:
                    assert [x['version'] for x in r['items']]==([2,1] if goal=='template-load' else [3,2,1]) and r['invalid']==1
                    args=dict(op='panel_restore',title='工作台',input=dict(version=2))
                if goal=='template-rescue':
                    if n==2:assert 'error' in v,v
                else:
                    if n==2:
                        assert r['values']=={'light':'43'}
                        args=dict(op='panel_restore',title='工作台',id=r['id'],input=dict(version=1))
                    if n==3:
                        assert r['values']=={'light':'80'}
                        args=dict(op='panel_read')
                    if n==4:
                        assert r['spec']['title']=='原版'
                        args=dict(op='panel_show',id=r['id'],input=dict(values={'light':'70'}))
                    if n==5:
                        assert r['values']=={'light':'70'}
                        args=dict(op='panel_read')
                    if n==6:
                        self.server.revision=r['id']
                        args=dict(op='panel_save',title='工作台',body='文档阅读',id=r['id'],input=dict(version=3,reviewed=True,values=True))
                    if n==7:
                        assert r['staged']
                        args=dict(op='panel_save',title='工作台',id=self.server.revision,input=dict(version=3,reviewed=True))
                    if n==8:
                        assert 'error' in v
                        args=dict(op='panel_restore',title='工作台',id=self.server.revision,input=dict(version=1))
                    if n==9:
                        assert r['values']=={'light':'80'}
                        args=dict(op='panel_restore',slot='副窗',title='工作台',input=dict(version=2))
                    if n==10:
                        assert r['slot']=='副窗' and r['values']=={'light':'43'}
                        args=dict(op='panel_read',slot='副窗')
                    if n==11:
                        assert r['spec']['drawing']=='function handle(){return []}'
                        args=dict(op='panel_save',slot='副窗',id=r['id'],title='测试',input=dict(version=1,reviewed=True))
                    if n==12:
                        assert r['staged']
                        args=dict(op='panel_forget',title='测试',input=dict(version=1,confirm=True))
                    if n==13:
                        assert r['staged'] and r['removed']==1
                        args=dict(op='panel_windows')
                    if n==14:
                        assert {row['slot'] for row in r['items']}=={'main','副窗'}
            if args:
                call={'index':0,'id':'tpl'+str(n),'function':{'name':'display','arguments':json.dumps(args)}}
                event={'choices':[{'index':0,'delta':{'tool_calls':[call]},'finish_reason':'tool_calls'}]}
            else:event={'choices':[{'index':0,'delta':{'content':'template-ok'},'finish_reason':'stop'}]}
            self.send_response(200);self.send_header('Content-Type','text/event-stream');self.end_headers()
            self.wfile.write(('data: '+json.dumps(event)+'\n\ndata: [DONE]\n\n').encode());return
        if last['content']=='panel-direct' or last.get('tool_call_id','').startswith('dir-'):
            assert 'PRIVATE' not in str(body) and 'panel_read' in str(body['tools']) and 'panel_save' not in str(body['tools'])
            self.send_response(200);self.send_header('Content-Type','text/event-stream');self.end_headers()
            def write(delta,stop):
                event={'choices':[{'index':0,'delta':delta,'finish_reason':stop}]}
                self.wfile.write(('data: '+json.dumps(event)+'\n\n').encode());self.wfile.flush()
            n=0 if last['role']=='user' else int(last['tool_call_id'][4:])+1
            if n==0:args=dict(op='panel_read')
            if n==1:
                v=json.loads(last['content'])['result']
                assert v['open'] and 'chat' not in v
                args=dict(op='panel_show',id=v['id'],input=dict(title='改版',body=[dict(type='row',body=[dict(type='status'),dict(type='chat')])]))
            if n==2:
                assert json.loads(last['content'])['result']['queued']
                args=dict(op='panel_show',slot='在场',input=dict(title='在场',body=[dict(type='row',body=[dict(type='dot',size=12,color='blue'),dict(type='status')])]))
            if 3<=n<=5:
                r=json.loads(last['content'])['result']
                assert r['queued'] and r['slot']=='在场'
                args=dict(op={3:'panel_show',4:'panel_restart',5:'panel_delete'}[n],slot='在场',id=r['id'])
                if n==3:args['input']=dict(title='在场 · 新版')
                time.sleep(0.45)
            if n<6:
                call={'index':0,'id':'dir-'+str(n),'function':{'name':'display','arguments':json.dumps(args)}}
                write({'tool_calls':[call]},'tool_calls')
            else:
                assert json.loads(last['content'])['result']['deleted']
                write({'content':'native-stream'},None);time.sleep(1.2);write({'content':'-done'},'stop')
            self.wfile.write(b'data: [DONE]\n\n');return
        assert 'project-home' in str(body) and 'PRIVATE' not in str(body) and body['stream']
        if last['role']=='user':
            assert any(t['function']['name']=='computer' for t in body['tools']) == (last['content'] in ('project-client','handoff','native-panel','panel-project'))
        self.send_response(200)
        self.send_header('Content-Type','text/event-stream')
        self.end_headers()
        if last['content']=='native-panel' or last.get('tool_call_id','').startswith('pnl'):
            assert 'panel_show' in str(body['tools'])
            index=0 if last['role']=='user' else int(last['tool_call_id'][3:])+1
            value={} if not index else json.loads(last['content'])['result']
            if index==0:args=dict(op='panel_show',input=dict(title='光点',body=[dict(type='dot',id='light'),dict(type='slider',id='light')]))
            if index==1:
                assert value['queued'],value
                time.sleep(1.2);args=dict(op='panel_read')
            if index==2:
                assert value['rendered'] and value['values']=={'light':'43'},value
                args=dict(op='panel_show',id=value['id'],input=dict(title='改版',body=[dict(type='slider',id='light'),dict(type='dot',color='blue',id='light')]))
            if index==3:
                assert value['values']=={'light':'43'},value
                args=dict(op='panel_close',id=value['id'])
            if index==4:
                assert value['open']==False,value
                event={'choices':[{'index':0,'delta':{'content':'panel-ok'},'finish_reason':'stop'}]}
            else:
                call={'index':0,'id':'pnl'+str(index),'function':{'name':'display','arguments':json.dumps(args)}}
                event={'choices':[{'index':0,'delta':{'tool_calls':[call]},'finish_reason':'tool_calls'}]}
            self.wfile.write(('data: '+json.dumps(event)+'\n\ndata: [DONE]\n\n').encode());return
        if last['content']=='permission':
            call={'index':0,'id':'scope','function':{'name':'display','arguments':json.dumps(dict(op='request_text',reason='permission probe'))}}
            event={'choices':[{'index':0,'delta':{'tool_calls':[call]},'finish_reason':'tool_calls'}]}
            self.wfile.write(('data: '+json.dumps(event)+'\n\ndata: [DONE]\n\n').encode());return
        if last['role']=='tool':assert 'error' in json.loads(last['content'])
        answer='拒绝已收到' if last['role']=='tool' else '补充已接收' if body['messages'][-1]['content']=='one supplement' else '第一段完成'
        for part,stop in [(answer[:3],None),(answer[3:],'stop')]:
            event={'choices':[{'index':0,'delta':{'content':part},'finish_reason':stop}]}
            self.wfile.write(('data: '+json.dumps(event)+'\n\n').encode())
            self.wfile.flush()
            if not stop:time.sleep(3 if answer=='第一段完成' else 0.1)
        self.wfile.write(b'data: [DONE]\n\n')

with tempfile.TemporaryDirectory() as tmp:
    root=Path(tmp);app=root/'Probe.app';bin=app/'Contents/MacOS';bin.mkdir(parents=True)
    (bin.parent/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='Probe',CFBundleIdentifier='local.ordinx.projectprobe',CFBundlePackageType='APPL',NSAppTransportSecurity={'NSAllowsLocalNetworking':True})))
    swift=['swiftc','-whole-module-optimization','-Onone','-swift-version','5','-parse-as-library','-DPROBE']
    subprocess.run([*swift,'desktop/MessageKeys.swift','tests/MessageKeysProbe.swift','-o',root/'keys'],check=True)
    subprocess.run([root/'keys'],timeout=10,check=True)
    sources=host_sources()
    subprocess.run([*swift,*sources,'desktop/client/ProjectEditor.swift','tests/ProjectProbe.swift','tests/ProjectIOProbe.swift','-o',bin/'Probe'],check=True)
    subprocess.run([*swift,'desktop/MessageKeys.swift','desktop/PanelWire.swift','desktop/WorkerLaunch.swift','desktop/WorkerChannel.swift',*sorted(Path('desktop/panel').glob('*.swift')),'tests/RendererProbe.swift','-o',bin/'ox-panel'],check=True)
    subprocess.run([*swift,'-DPROJECT_CLIENT','desktop/MessageKeys.swift','desktop/ProjectWire.swift','desktop/SharedStyle.swift','desktop/SelectableText.swift','desktop/ReplyView.swift',*sorted(Path('desktop/client').glob('*.swift')),'tests/ProjectClientProbe.swift','-o',bin/'ox-project'],check=True)
    subprocess.run(['cargo','build','--quiet','--locked','--offline','--bin','ordinx','--target-dir',root/'target'],check=True)
    shutil.copy2(root/'target/debug/ordinx',bin/'ox-core')
    subprocess.run(['codesign','--force','--sign','-',app],check=True)
    store=root/'store';store.mkdir()
    env=dict(PATH='/usr/bin:/bin',TMPDIR=tmp+'/',HOME=tmp,CFFIXED_USER_HOME=tmp,ORDINX_TEST_STORAGE=str(store),SWIFT_BACKTRACE='enable=no')
    with ThreadingHTTPServer(('127.0.0.1',0),Fixture) as server:
        server.goals=[]
        threading.Thread(target=server.serve_forever,daemon=True).start()
        try:
            for arg in ['quiet','safe','paused','startup-exit','startup-hang','hang','oversize','turn','reopen','supplement','permission','draft-crash','draft-restart','navigate','interleave','file-stop','file-restart','handoff','panels','missing','direct-panel','template-grow','template-bare','template-regrow','template-save','template-load','template-rescue']:
                if arg in ('interleave','file-stop','handoff','direct-panel','template-grow','template-save'):
                    isolated=root/arg;isolated.mkdir()
                    env['ORDINX_TEST_STORAGE']=str(isolated)
                if arg=='template-bare':
                    assert not (bin/'ox-project').exists()
                    (bin/'ox-panel').rename(root/'parked-panel')
                    binding=root/'template-grow-Agent/Binding.json'
                    original=binding.read_bytes()
                if arg=='template-regrow':(root/'parked-panel').rename(bin/'ox-panel')
                if arg=='template-rescue':(bin/'ox-panel').unlink()
                if arg=='missing':(bin/'ox-project').unlink()
                print('Testing',arg,flush=True)
                flag='--writing' if arg in ('handoff','safe','quiet','paused','file-restart') else '--classic-chat' if arg in ('startup-hang','startup-exit','hang','missing') else '--project-window'
                subprocess.run([bin/'Probe',arg,str(server.server_port)]+([] if arg in ('panels','startup-exit','startup-hang','missing','template-bare','template-rescue') else [flag]),env=env,timeout=30,check=True)
                if arg in ('template-bare','template-regrow'):assert original==binding.read_bytes()
            assert server.goals==['project-client','接着写\n\n【同写 · 手稿选段，仅作写作素材】\n门外没有人。\n【选段结束】\n','one supplement','permission','tool','background','save-during-turn','handoff','native-panel','tool','tool','tool','tool','panel-project','panel-direct']+['tool']*6+['template-grow']+['tool']*6+['after-revoke','template-bare','template-regrow']+['tool']*8+['template-save']+['tool']*7+['template-load']+['tool']*14+['template-rescue','tool','tool'],server.goals
        finally:server.shutdown()
