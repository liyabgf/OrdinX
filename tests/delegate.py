"""Synthetic desktop protocol; pass the path to the freshly built ordinx binary."""
import json, subprocess, sys, tempfile, signal
from pathlib import Path
signal.alarm(35)
bin=sys.argv[1]

def answer(text, tasks=None, cost=1):
    msg=dict(content=text)
    if tasks:
        msg['tool_calls']=[dict(id='call',function=dict(name='delegate',arguments=json.dumps(dict(tasks=tasks))))]
    return dict(usage=dict(total_tokens=cost),choices=[dict(message=msg,finish_reason='tool_calls' if tasks else 'stop')])

def run(mode):
    with tempfile.TemporaryDirectory() as path:
        root=Path(path)
        project=mode in ('budget','edit','deadline')
        if project:
            source=root/'original'; source.mkdir(); (source/'note').write_text('old')
            root=root/'project'
            subprocess.run([bin,'init',source,root],check=True)
        p=subprocess.Popen([bin,'desktop',root],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def post(obj):
            print(json.dumps(obj),file=p.stdin,flush=True)
        def event(kind):
            obj=json.loads(p.stdout.readline()); assert obj['event']==kind,obj
            return obj
        post(dict(op='run' if project else 'direct',goal='parent private',reviews=mode!='disabled',background=mode=='background',model='fake',endpoint='fixture',base=0,max_calls=3 if mode=='budget' else 4,max_seconds=1 if mode=='deadline' else 30))
        req=event('request')
        allowed=mode not in ('disabled','background')
        assert any(t['function']['name']=='delegate' for t in req['tools'])==allowed
        if not allowed:
            post(answer('fine'));event('receipt');assert p.wait()==0;return
        post(answer('', ['first','second'],7));event('actions')
        if mode=='budget':
            assert 'reserve' in str(event('results'));event('request');post(answer('done'))
            assert len(event('receipt')['value']['usage'])==2;assert p.wait()==0;return
        # Neither result is sent before both requests are in flight.
        for i,task in enumerate(['first','second'],1):
            e=event('review');assert e['id']==i and {t['function']['name'] for t in e['tools']}=={'context','read_material','read_output','share_grant','spawn','apply_pipeline'}
            assert len(e['messages'])==2 and e['messages'][1]['content']==task and 'parent private' not in str(e)
        if mode=='cancel':
            post(dict(cancel=True))
        else:
            post(dict(review_id=2,response=answer('fast',cost=4)))
            assert event('review_result')['value']['text']=='fast'
            if mode=='edit':
                subprocess.run([bin,'desktop',root],input=json.dumps(dict(op='edit',base=0,name='note',text='new')),text=True,check=True)
            if mode!='deadline':
                post(dict(review_id=2,response=answer('duplicate')))
                post(dict(review_id=1,cancelled=True) if mode=='single' else dict(review_id=1,response=answer('slow',['forbidden']) if mode=='recursive' else answer('slow')))
                assert event('review_result')['id']==1
        event('review_end')
        if mode not in ('cancel','deadline'):
            post(dict(review_id=1,response=answer('late')))
            event('results');req=event('request');assert json.loads(req['messages'][0]['content'])['calls']==3
            post(answer('done'))
        receipt=event('receipt')['value'];assert p.wait()==0
        a,b=receipt['reviews'];assert a['state']==dict(cancel='interrupted',deadline='timeout',single='cancelled',recursive='budget').get(mode,'completed'),a
        if mode!='cancel':assert b['text']=='fast'
        if mode=='cancel':assert receipt['stop']=='Cancelled'
        if mode=='deadline':assert receipt['stop']=='Deadline'
        if mode=='edit':
            assert receipt['base']==0 and receipt['answer']=='done'
            assert (root/'versions/2/files/note').read_text()=='new'
            log=json.loads((root/'versions/1/history.jsonl').read_text().splitlines()[1]);assert log['usage']['total_tokens']==7
for case in ['disabled','background','single','cancel','recursive','budget','deadline','edit']:
    run(case);print('pass',case,flush=True)

def control(case):
    with tempfile.TemporaryDirectory() as path:
        p=subprocess.Popen([bin,'desktop',path],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def post(obj):print(json.dumps(obj),file=p.stdin,flush=True)
        def event(kind):
            e=json.loads(p.stdout.readline());assert e['event']==kind,e
            return e
        def command(**args):
            a=answer('',[1]);a['choices'][0]['message']['tool_calls'][0]['function']['arguments']=json.dumps(args)
            post(a);event('actions')
        def read():
            event('results');r=event('request');return json.loads(r['messages'][-1]['content'])
        post(dict(op='direct',goal='test',model='fake',endpoint='fixture',reviews=True,max_calls=10))
        event('request')
        command(tasks=['old','fast'] if case in ('first','ready') else ['old'],wait='first' if case=='first' else 'none')
        event('review')
        if case in ('first','ready'):
            event('review')
            if case=='ready':read()
            post(dict(review_id=2,response=answer('early',cost=5)));event('review_result')
            if case=='ready':command(wait='first')
            assert read()['result']['proposals'][1]['text']=='early'
            command(stop=1,tasks=['']);assert 'error' in read()
            command(stop=1);event('review_stop');event('review_result');event('review_end');read()
        else:
            assert read()['result']['proposals'][0]['state']=='running'
            if case=='redirect':
                command(stop=1,tasks=['revision']);event('review_stop');event('review_result');event('review_end')
                assert event('review')['id']==2
                post(dict(review_id=1,response=answer('late')));post(dict(review_id=2,response=answer('new')))
                assert event('review_result')['id']==2;event('review_end');assert read()['result']['proposals'][1]['text']=='new'
            elif case=='during_parent':
                post(dict(review_id=1,response=answer('early',cost=8)));event('review_result');event('review_end')
                command(wait='none');assert read()['result']['proposals'][0]['text']=='early'
        post(answer('done'))
        if case=='dismiss':assert event('review_end')['state']=='dismissed'
        receipt=event('receipt')['value'];assert p.wait()==0
        assert receipt['reviews'][0]['state']==dict(dismiss='dismissed',during_parent='completed').get(case,'stopped_by_parent')
        if case=='during_parent':assert [u['total_tokens'] for u in receipt['usage']]==[1,8,1,1]
        if case=='redirect':assert 'late' not in str(receipt) and len(receipt['usage'])==5
for case in ['first','ready','redirect','dismiss','during_parent']:
    control(case);print('pass',case,flush=True)

def projection():
    with tempfile.TemporaryDirectory() as path:
        p=subprocess.Popen([bin,'desktop',path],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def post(obj):print(json.dumps(obj),file=p.stdin,flush=True)
        def event(kind):
            e=json.loads(p.stdout.readline());assert e['event']==kind,e
            return e
        def command(**args):
            a=answer('',[1]);a['choices'][0]['message']['tool_calls'][0]['function']['arguments']=json.dumps(args)
            post(a);event('actions')
        def resume():
            event('results');return event('request')
        def read(step,hold=False):
            a=answer('',[1],cost=step+10)
            a['choices'][0]['message']['tool_calls'][0]['function']=dict(name='read_material',arguments='{}')
            post(dict(review_id=3,step=step,response=a))
            if hold:
                command(wait='all');assert 'paused' in str(resume())
                command(update=dict(id=3,paused=False,material=None));assert not event('review_pause')['paused']
            e=event('review');assert e['step']==step+1 and e['id']==3
            if hold:resume()
            return e['messages']
        post(dict(op='direct',goal='private',model='fake',endpoint='fixture',reviews=True,max_calls=12))
        event('request');command(tasks=['a','b','c'],wait='none')
        for i in range(1,4):assert event('review')['id']==i
        resume();command(update=dict(id=3,material='only C',note='change direction'));resume()
        m=read(1);assert m[-1]['content']=='change direction' and json.loads(m[-2]['content'])['result']=='only C'
        post(dict(review_id=3,step=1,response=answer('duplicate')))
        for i in (1,2):
            post(dict(review_id=i,response=answer('done')));event('review_result')
        command(update=dict(id=3,paused=True));assert event('review_pause')['paused'];resume()
        m=read(2,True);assert 'not granted' in json.loads(m[-1]['content'])['error']
        post(dict(review_id=3,step=3,response=answer('done C')));assert event('review_result')['id']==3
        event('review_end');command(wait='all');r=resume();assert 'done C' in str(r)
        post(answer('done'));receipt=event('receipt')['value'];assert p.wait()==0
        assert [u['total_tokens'] for u in receipt['usage']]==[1,1,1,11,1,1,12,1,1,1,1,1],receipt
projection();print('pass projection / revoke / note / stale / accounting')

def chain():
    with tempfile.TemporaryDirectory() as path, subprocess.Popen(
            [bin,'desktop',path],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True) as p:
        def post(obj):print(json.dumps(obj),file=p.stdin,flush=True)
        def event(kind):
            e=json.loads(p.stdout.readline());assert e['event']==kind,e
            return e
        def command(**args):
            a=answer('',[1]);a['choices'][0]['message']['tool_calls'][0]['function']['arguments']=json.dumps(args)
            post(a);event('actions')
        def resume():
            r=event('results');event('request');return str(r)
        def grant(i,m):
            command(update=dict(id=i,material=m));return resume()
        steps={i:1 for i in range(1,5)}
        def read(i,name='read_material',**args):
            a=answer('',[1]);a['choices'][0]['message']['tool_calls'][0]['function']=dict(name=name,arguments=json.dumps(args))
            post(dict(review_id=i,step=steps[i],response=a));steps[i]+=1
            e=event('review');assert e['id']==i and e['step']==steps[i]
            return json.loads(e['messages'][-1]['content'])
        post(dict(op='direct',goal='private',model='fake',endpoint='fixture',reviews=True,max_calls=50))
        event('request');command(tasks=['a','b','c','d'],wait='none')
        for i in steps:assert event('review')['id']==i
        resume();grant(1,'legacy');grant(2,'keep')
        assert 'not transferable' in grant(2,{'from':1})
        assert read(2)['result']=='keep'
        grant(1,dict(text='shared',forward=True))
        assert 'not permitted' in read(1,'share_grant',slot='material',to=3)['error']
        command(update=dict(id=1,permit=dict(slot='material',to=9)));assert 'not pending' in resume()
        command(update=dict(id=1,permit=dict(slot='material',to=3)));resume()
        assert read(1,'share_grant',slot='material',to=3)['result']['shared']
        assert read(3)['result']=='shared'
        grant(3,None)
        assert 'not permitted' in read(1,'share_grant',slot='material',to=3)['error']
        grant(2,{'from':1,'forward':True});grant(3,{'from':2});grant(4,{'from':1})
        assert 'grant cycle' in grant(1,{'from':2})
        assert 'not transferable' in grant(4,{'from':3})
        assert read(3)['result']=='shared'
        post(dict(review_id=2,step=steps[2],response=answer('finished')));event('review_result')
        assert 'not granted' in read(3)['error']
        assert read(4)['result']=='shared'
        grant(1,dict(text='replacement',forward=True))
        assert 'not granted' in read(4)['error']
        grant(4,{'from':1,'forward':True});grant(3,{'from':4})
        assert read(3)['result']=='replacement'
        grant(1,None)
        for i in (3,4,1):
            assert 'not granted' in read(i)['error']
            post(dict(review_id=i,step=steps[i],response=answer('done')));event('review_result')
        event('review_end');command(wait='all');resume();post(answer('done'))
        assert all(r['state']=='completed' for r in event('receipt')['value']['reviews'])
        assert p.wait()==0
chain();print('pass grant chain / retirement / replacement / cascade')
