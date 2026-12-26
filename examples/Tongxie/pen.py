"""Local handoff for 同写. No background service. Never reads the manuscript."""
import json, os, pathlib, sys, tempfile, time

folder = pathlib.Path(__file__).resolve().parent
request, proposal, waiting = (folder / s for s in ('纸条.json','回稿.json','.waiting'))

def write(path, value):
    with tempfile.NamedTemporaryFile('w', dir=folder, delete=False, encoding='utf8') as f:
        json.dump(value, f, ensure_ascii=False)
    os.replace(f.name, path)

def read(path):
    return json.loads(path.read_text(encoding='utf8')) if path.exists() else {}

def take():
    item = read(request)
    if item and item['id'] != read(proposal).get('id'):
        print(json.dumps(item, ensure_ascii=False))
        return True
    return False

if __name__=='__main__':
    action = sys.argv[1]
    if action=='wait':
        end = time.monotonic() + min(75, int(sys.argv[2]))
        try:
            while not take() and time.monotonic() < end:
                write(waiting,time.time()+1.2)
                time.sleep(.45)
            else:
                if time.monotonic() >= end: print('wait ended')
        finally: waiting.unlink(missing_ok=True)
    elif action=='read':
        if not take(): print('no pending slip')
    elif action=='reply':
        target = sys.argv[2]
        if target != read(request).get('id','start') or read(proposal).get('id')==target:
            sys.exit('stale or duplicate response')
        write(proposal,dict(id=target, line=sys.argv[3], note=sys.argv[4]))
        print('placed:',target)
    else: sys.exit('read | wait SECONDS | reply ID LINE NOTE')
