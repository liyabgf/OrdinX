"""Drive the actual desktop protocol with synthetic, local replies only."""
import json,subprocess,tempfile,os
from pathlib import Path
core=Path('OrdinX.app/Contents/MacOS/ox-core').resolve()
def send(proc,data):
    proc.stdin.write(json.dumps(data)+'\n')
    proc.stdin.flush()
def event(proc,wanted):
    while True:
        line=proc.stdout.readline()
        if not line:raise AssertionError(proc.stderr.read())
        obj=json.loads(line)
        if obj['event']==wanted:return obj
def start(key,grant=True):
    project=root/key
    subprocess.run([core,'init',src,project],env=env,cwd=root,check=True,capture_output=True)
    proc=subprocess.Popen([core,'desktop',project],env=env,cwd=root,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    arg=dict(op='run',model='synthetic',account=key,endpoint='http://127.0.0.1:1',goal='台账',base=0)
    if grant:arg['agent_space']=dict(grant=key,path=str(space),identity=binding['identity'],charter='owner-charter')
    send(proc,arg)
    req=event(proc,'request')
    assert ('owner-charter' in str(req))==grant and ('AGENT_SPACE' in str(req))==grant
    return proc,req
def act(proc,cmd):
    call=dict(id='x',function=dict(name='shell',arguments=json.dumps(dict(command=cmd))))
    send(proc,dict(choices=[dict(finish_reason='tool_calls',message=dict(tool_calls=[call]))]))
    result=json.loads(event(proc,'results')['contents'][0])['result']
    assert result['success'],result
    event(proc,'request')
    return result['text']
def end(proc,stop=False):
    send(proc,dict(cancel=True) if stop else dict(choices=[dict(finish_reason='stop',message=dict(content='ok'))]))
    result=event(proc,'receipt')['value']
    assert proc.wait(timeout=5)==0
    return result
def control(action,**kw):
    v=subprocess.run([core,'desktop',space],env=env,cwd=root,input=json.dumps(dict(op='agent',action=action,**kw)),check=True,text=True,capture_output=True)
    return json.loads(v.stdout)
with tempfile.TemporaryDirectory() as t:
    root=Path(t).resolve()
    env=dict(PATH='/usr/bin:/bin',TMPDIR=str(root)+'/',CFFIXED_USER_HOME=str(root))
    src=root/'blank';src.mkdir()
    space=root/'space'
    binding=control('create')
    assert binding==control('inspect')
    p,r=start('first')
    act(p,'''set -e
test "$TMPDIR" = "$PWD" && test "$PWD" = "$HOME"
ls -la "$AGENT_SPACE"
mkdir -p "$AGENT_SPACE/across"
echo next-note > "$AGENT_SPACE/START.md"
echo 'print(7 * 6)' > "$AGENT_SPACE/across/calc.py"''')
    receipt=end(p)
    assert receipt['agent_space']['state']=='saved' and not receipt['changes'],receipt
    p,r=start('different')
    assert 'next-note' in str(r)
    assert act(p,'python3 "$AGENT_SPACE/across/calc.py"').strip()=='42'
    assert end(p)['agent_space']['state']=='unchanged'
    p,r=start('off',False)
    assert 'next-note' not in str(r)
    act(p,'test -z "$AGENT_SPACE"')
    assert 'agent_space' not in end(p)
    p,r=start('cancelled')
    act(p,'echo discarded > "$AGENT_SPACE/START.md"')
    assert end(p,True)['agent_space']['state']=='discarded'
    assert control('read',name='START.md')['text'].strip()=='next-note'
    p,r=start('concurrent')
    act(p,'echo late > "$AGENT_SPACE/START.md"')
    control('save',base=1,name='START.md',text='owner-note')
    assert end(p)['agent_space']['state']=='unsaved'
    assert control('read',name='START.md')['text']=='owner-note'
    control('delete',base=2,name='START.md')
    assert 'START.md' not in control('list')['files']
    control('restore',base=3,version=1)
    assert control('read',name='START.md')['text'].strip()=='next-note'
    p,r=start('invalid')
    act(p,'ln -s missing "$AGENT_SPACE/unsupported"')
    assert end(p)['agent_space']['state']=='unsaved'
    assert control('list')['head']==4
    print('PASS desktop workspace protocol, carryover, disconnected account, cancellation, concurrent edit, recovery and invalid file')
