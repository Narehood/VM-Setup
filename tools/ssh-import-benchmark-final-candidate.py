#!/usr/bin/env python3
"""Complete the existing 1000:0 pair with its final corrected candidate only."""
import fcntl
import hashlib
import importlib.util
from pathlib import Path
import tempfile

root = Path('/root/10wh-final-ssh')
candidate = root / 'Installers/github-ssh-keys.sh'
digest = hashlib.sha256(candidate.read_bytes()).hexdigest()
assert digest == '3981ee336dad05e15ae07ab88027f66d3e09267d2c04f30d0b88cb48deb9ed69'
spec = importlib.util.spec_from_file_location('ssh_benchmark', root / 'tools/benchmark-ssh-import.py')
benchmark = importlib.util.module_from_spec(spec)
spec.loader.exec_module(benchmark)
with open('/tmp/bench.lock', 'w') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    with tempfile.TemporaryDirectory(prefix='ssh-final-candidate-') as temporary:
        fixture = Path(temporary)
        existing, fetched = benchmark.fixtures(fixture)
        elapsed, _, state = benchmark.run(candidate, fixture / 'home', fetched[1000], existing[0], 'bash', False)
        assert state[0] == fetched[1000].read_bytes()
        assert state[1] == [b'']
        assert state[2:4] == (0o600, 0o700)
        print('candidate_sha256=' + digest)
        print('fetched,existing,existing_bytes,round,variant,seconds,execve')
        print('1000,0,0,1,candidate-final,%.6f,' % elapsed)
        print('PASS: 1000 exact merged lines, empty-file backup and modes match expected state')
