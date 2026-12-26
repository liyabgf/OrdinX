"""Exercise the real macOS owner store and core without a live profile or network."""
import os, plistlib, shutil, subprocess, tempfile
from host_sources import host_sources
from pathlib import Path

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    app = root/'Probe.app/Contents'
    binary = app/'MacOS/Probe'
    binary.parent.mkdir(parents=True)
    (app/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='Probe',CFBundleIdentifier='local.ordinx.agentprobe',CFBundlePackageType='APPL')))
    def run(*args, **kwargs):
        subprocess.run(args,check=True,**kwargs)
    run('cargo','test','--quiet','--offline','--locked','--target-dir',root/'build','--lib','agent::')
    run('cargo','build','--quiet','--offline','--locked','--target-dir',root/'build','--bin','ordinx')
    shutil.copy2(root/'build/debug/ordinx',binary.parent/'ox-core')
    for name in ('AutonomyProbe','AgentHomeProbe'):
        run('swiftc','-swift-version','5','-parse-as-library','-DPROBE','-module-cache-path',root/'modules',
            *host_sources(),'tests/'+name+'.swift','-o',binary)
        for mode in (['normal','missing'] if name=='AgentHomeProbe' else ['normal']):
            home=root/(name+'-'+mode)
            home.mkdir()
            run(binary,mode,timeout=30,env=dict(PATH='/usr/bin:/bin',TMPDIR=str(home)+'/',HOME=str(home),
                                               CFFIXED_USER_HOME=str(home),ORDINX_TEST_STORAGE=str(home/'A')))
