"""Read Work capacity without waiting for a busy or offline engine."""
import json
import os
import subprocess
import sys
from pathlib import Path


def parallelism(default, capacity):
    host = capacity.get('host') or {}
    limit = (capacity.get('limits') or {}).get('softSwapPct', 80)
    swap = host.get('swapPct')
    if capacity.get('waiting') or capacity.get('level') in ('soft', 'hard'):
        return 1
    if isinstance(swap, (float, int)) and isinstance(limit, (float, int)):
        if swap >= limit - 5:
            return 1
        if swap >= limit - 15:
            return min(2, default)
    return min(2, default) if capacity.get('running') else default


def choose(default):
    try:
        # Do not forward release credentials to the capacity reader.
        env = {k: os.environ[k] for k in ('HOME', 'USER', 'PATH', 'TMPDIR') if k in os.environ}
        raw = subprocess.check_output([str(Path.home() / '.local/bin/laa-work'), 'capacity', '--json'],
                                      timeout=3, stderr=subprocess.DEVNULL, env=env)
        return parallelism(default, json.loads(raw))
    except (OSError, subprocess.SubprocessError, TypeError, AttributeError, ValueError):
        return min(2, default)


if __name__ == '__main__':
    print(choose(int(sys.argv[1])))
