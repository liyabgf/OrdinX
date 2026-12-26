"""From a clean checkout with both Mac target dependency sets cached."""
import json, subprocess, pathlib, hashlib

def packages(target):
    m=json.loads(subprocess.check_output(['cargo','metadata','--offline','--locked','--format-version','1','--filter-platform',target+'-apple-darwin']))
    return {(p['name'],p['version']):p for p in m['packages'] if p['source']}

pk=packages('aarch64')
assert pk.keys()==packages('x86_64').keys()
out=pathlib.Path('licenses');out.mkdir()
lines=['# macOS dependency inventory','', 'Both Mac targets, including build dependencies. No vendored crate sources. These are upstream declarations and root-level notices, not a linked-binary inventory. Identical files share a content address.','', '| Crate | Version | Declared license | Upstream files |','|---|---|---|---|']
for (name,v),p in sorted(pk.items()):
    links=[]
    for f in sorted(pathlib.Path(p['manifest_path']).parent.iterdir()):
        if f.name.upper().startswith(('LICENSE','COPYING','COPYRIGHT','NOTICE','UNLICENSE')) and f.is_file():
            data=f.read_bytes();dest=out/(hashlib.sha256(data).hexdigest()+'.txt');dest.write_bytes(data)
            links.append(f'[{f.name}]({dest})')
    assert links and p['license'],name
    lines.append(f"| [{name}](https://crates.io/crates/{name}/{v}) | {v} | {p['license']} | {' · '.join(links)} |")
pathlib.Path('THIRD_PARTY_NOTICES.md').write_text('\n'.join(lines)+'\n')
print(len(pk),len(list(out.iterdir())))
