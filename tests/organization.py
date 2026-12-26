"""Real core; disposable spaces and synthetic replies. No shell, network or model."""
import json,signal,subprocess,sys,tempfile
from pathlib import Path
signal.alarm(30)
core=sys.argv[1]

def reply(content="",tool=None,**args):
    message=dict(content=content)
    if tool:message['tool_calls']=[dict(id='op',function=dict(name=tool,arguments=json.dumps(args)))]
    return dict(choices=[dict(message=message,finish_reason='tool_calls' if tool else 'stop')])
class Turn:
    def __init__(self,root,home=None,calls=40):
        self.p=subprocess.Popen([core,'desktop',tempfile.mkdtemp(dir=root)],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        self.steps={}
        args=dict(op='direct',model='test',account='test',endpoint='fixture',reviews=True,goal='private',max_calls=calls)
        if home:args['agent_space']=dict(grant='test',path=str(home),charter='')
        self.send(args);self.event('request')
    def send(self,value):print(json.dumps(value),file=self.p.stdin,flush=True)
    def event(self,kind,i=None):
        v=json.loads(self.p.stdout.readline());assert v['event']==kind and (i is None or v['id']==i),(kind,i,v)
        if kind=='review':self.steps[i]=v['step']
        return v
    def command(self,**kw):self.send(reply(tool='delegate',**kw));self.event('actions')
    def parent(self):
        r=json.loads(self.event('results')['contents'][0]);self.event('request');return r
    def call(self,i,tool,**kw):self.send(dict(review_id=i,step=self.steps[i],response=reply(tool=tool,**kw)))
    def child(self,i):return json.loads(self.event('review',i)['messages'][-1]['content'])
    def done(self,i):
        self.send(dict(review_id=i,step=self.steps[i],response=reply('done'+str(i))))
        return self.event('review_result',i)['value']
    def end(self):
        self.send(reply('ok'));v=self.event('receipt')['value'];assert self.p.wait(timeout=3)==0;return v
    def book(self,op,**kw):self.call(1,'notebook',op=op,name='demo',**kw);return self.child(1)

with tempfile.TemporaryDirectory() as root:
    t=Turn(root,calls=10);t.command(tasks=['A'],create=2);t.event('review',1)
    t.call(1,'spawn',task='B',allocate=2);assert 'error' in t.child(1)
    t.call(1,'spawn',task='B',allocate=1,wait=True,material='B only');e=t.event('review',2);assert e['creator']==1 and e['creation_left']==1
    t.call(2,'read_material');assert t.child(2)['result']=='B only'
    t.call(2,'spawn',task='C',wait=True);e=t.event('review',3);assert e['creator']==2 and 'B only' not in str(e)
    t.call(3,'spawn',task='overflow');assert 'error' in t.child(3)
    t.done(3);assert t.child(2)['result']['text']=='done3';t.done(2);assert t.child(1)['result']['text']=='done2';t.done(1);t.event('review_end')
    assert t.parent()['result']['started']==[1];assert len(t.end()['usage'])==10
    print('pass recursive split / no inherited material / result channels / usage')
    t=Turn(root,calls=3);t.command(tasks=['A'],create=2);t.event('review',1);t.call(1,'spawn',task='blocked')
    assert t.event('review_result',1)['value']['state']=='budget';t.event('review_end');t.parent();assert len(t.end()['usage'])==3
    print('pass nested budget reserve')
    for detach in (True,False):
        t=Turn(root);t.command(tasks=['A'],create=1,wait='none');t.event('review',1);t.parent()
        t.call(1,'spawn',task='B',wait=True);t.event('review',2)
        if detach:
            t.command(update=dict(id=2,detach=True));t.event('review_detach',2)
            packets=[json.loads(t.p.stdout.readline()) for _ in range(3)]
            assert sorted(e['event'] for e in packets)==['request','results','review']
            e=next(e for e in packets if e['event']=='review');assert e['id']==1 and json.loads(e['messages'][-1]['content'])['result']['state']=='detached'
        t.send(dict(review_id=1,owner_stop=True));t.event('review_result',1)
        if detach:assert t.done(2)['depends'] is None
        else:
            t.event('review_stop',2);assert t.event('review_result',2)['value']['state']=='dependency_ended'
        t.event('review_end');t.end();print('pass owner stop / detach',detach)
    t=Turn(root);t.command(tasks=['A'],home='x');assert 'error' in t.parent();t.end()
    home=Path(root)/'books'
    subprocess.run([core,'desktop',home],input=json.dumps(dict(op='agent',action='create')),check=True,text=True,capture_output=True)
    t=Turn(root,home);t.command(tasks=['A'],home='work',wait='none');t.event('review',1);t.parent()
    t.command(tasks=['B'],home='work');assert 'error' in t.parent()
    assert 'result' in t.book('put',text='carry')
    assert 'result' in t.book('define',steps=['trim','upper','sort','unique'])
    assert 'error' in t.book('replace',steps=['shell'])
    t.command(tasks=['B'],wait='none');t.event('review',2);t.parent()
    def project():
        t.command(update=dict(id=2,pipeline=dict(name='demo',**{'from':1})));assert 'result' in t.parent()
    def apply():t.call(2,'apply_pipeline',text=' b\na\nb ');return t.child(2)
    assert 'error' in apply();project();assert apply()['result']=='A\nB'
    t.book('replace',steps=['trim','count']);assert 'error' in apply();project();assert apply()['result']=='5'
    t.done(1);assert 'error' in apply();t.done(2);t.event('review_end');assert t.end()['agent_space']['state']=='saved'
    print('pass no home / exclusive checkout / validation / projection / replacement / source exit')
    for mode in ('abort','resume'):
        t=Turn(root,home);t.command(shelf='list');assert t.parent()['result']['homes']==['work']
        t.command(tasks=['new'],home='work');t.event('review',1)
        assert t.book('get')['result']=='carry' and t.book('run',text=' 好 ')['result']=='1'
        assert 'result' in t.book('drop');assert 'error' in t.book('run',text='x')
        t.done(1);t.event('review_end');t.parent()
        if mode=='abort':
            t.send(dict(cancel=True));t.event('receipt');assert t.p.wait()==0
        else:
            t.command(shelf='delete',home='work');t.parent();assert t.end()['agent_space']['state']=='saved'
        print('pass cross-process',mode)
    t=Turn(root,home);t.command(shelf='list');assert not t.parent()['result']['homes'];t.end()
    print('pass retirement')
    t=Turn(root);t.command(tasks=['A','B','C'],wait='none')
    for i in range(1,4):t.event('review',i)
    t.parent()
    def update(**args):
        t.command(update=dict(id=1,**args));assert 'result' in t.parent()
    update(material=dict(text='chosen',forward=True));update(permit=dict(slot='material',to=[2,3]))
    t.call(1,'share_grant',slot='material',to=3);assert 'result' in t.child(1)
    t.call(1,'share_grant',slot='material',to=2);assert 'error' in t.child(1)
    t.call(3,'read_material');assert t.child(3)['result']=='chosen'
    update(create=1);update(create=0);t.call(1,'spawn',task='no');assert 'error' in t.child(1)
    for i in range(1,4):t.done(i)
    t.event('review_end');t.end();print('pass one-of transfer / reset')
    t=Turn(root,home);t.command(tasks=['A'],home='new',wait='none');t.event('review',1);t.parent()
    assert 'result' in t.book('define',steps=['upper'])
    t.command(tasks=['B'],wait='none');t.event('review',2);t.parent();project()
    t.command(update=dict(id=2,paused=True));t.event('review_pause');t.parent()
    t.call(2,'apply_pipeline',text='secret')
    assert 'result' in t.book('drop');assert 'result' in t.book('define',steps=['upper'])
    t.command(update=dict(id=2,paused=False));t.event('review_pause')
    packets=[json.loads(t.p.stdout.readline()) for _ in range(3)]
    e=next(e for e in packets if e['event']=='review');assert e['id']==2 and 'error' in json.loads(e['messages'][-1]['content'])
    t.steps[2]=e['step'];t.done(2);t.send(dict(review_id=1,owner_stop=True));t.event('review_result',1);t.event('review_end')
    assert t.end()['agent_space']['state']=='unchanged';print('pass paused replacement / cancelled checkout')
