"""Use the shipping manifest; tests with legacy view fixtures explicitly opt in."""
from pathlib import Path
import subprocess


def host_sources(*, legacy_views=False):
    cmd = ['sh', 'desktop/host-sources']
    if legacy_views:
        cmd.append('--legacy-views')
    return list(map(Path, subprocess.check_output(cmd, text=True).splitlines()))
