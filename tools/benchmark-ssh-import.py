#!/usr/bin/env python3
"""Offline A/B importer benchmark; run under flock on a shared Linux host.

Example (baseline is an exported Installers/github-ssh-keys.sh):
  flock /tmp/bench.lock python3 tools/benchmark-ssh-import.py \
    --base /tmp/baseline.sh --rounds 3 --trace > /tmp/ssh-import.csv
No network requests or real home directories are used. Times include Bash startup,
validation, merge, backup and replacement; fixture setup is outside the timer.
"""
import argparse
import base64
import csv
import os
from pathlib import Path
import random
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time


RUNNER = r'''
source "$1"
show_header() { :; }
resolve_target_home() { printf '%s\n' "$HOME"; }
fetch_keys() { cp "$FETCH_FIXTURE" "$2"; }
main <<< example
'''


def fixtures(directory):
    rng = random.Random(7)

    def field(value):
        return struct.pack('>I', len(value)) + value

    pool = []
    for i in range(11000):
        kind = b'ssh-ed25519' if i % 2 else b'ssh-rsa'
        size = 32 if i % 2 else 384
        data = bytes(rng.randrange(256) for _ in range(size))
        blob = field(kind)
        blob += field(data) if i % 2 else field(b'\x01\x00\x01') + field(b'\0' + data)
        pool.append(kind + b' ' + base64.b64encode(blob))
    existing = {}
    fetched = {}
    for n in (0, 100, 10000):
        existing[n] = b''.join(key + b' user@host\n' for key in pool[:n])
    for n in (1, 10, 100, 1000):
        old = rng.sample(pool[:100] if n // 2 <= 100 else pool[:10000], n // 2)
        lines = pool[10000:10000 + n - n // 2] + old
        rng.shuffle(lines)
        path = directory / ('fetch%d' % n)
        path.write_bytes(b''.join(key + b'\n' for key in lines))
        fetched[n] = path
    return existing, fetched


def run(importer, home, fetched, original, shell, trace):
    if home.exists():
        shutil.rmtree(home)
    ssh = home / '.ssh'
    ssh.mkdir(parents=True)
    auth = ssh / 'authorized_keys'
    auth.write_bytes(original)
    temporary = home / 'tmp'
    temporary.mkdir()
    env = dict(os.environ, HOME=str(home), TMPDIR=str(temporary),
               FETCH_FIXTURE=str(fetched), SUDO_USER='', LC_ALL='C')
    env.pop('BASH_ENV', None)
    command = [shell, '-c', RUNNER, '_', str(importer)]
    log = home / 'execve.log'
    if trace:
        command = ['strace', '-f', '-qq', '-e', 'trace=execve', '-o', str(log)] + command
    start = time.monotonic()
    result = subprocess.run(command, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    elapsed = time.monotonic() - start
    output = result.stdout.replace(str(home).encode(), b'HOME')
    output = re.sub(rb'\.bak\.\d{8}_\d{6}', b'.bak.TIMESTAMP', output)
    if result.returncode:
        raise RuntimeError(output.decode(errors='replace'))
    backups = [path.read_bytes() for path in ssh.glob('authorized_keys.bak.*')]
    state = (auth.read_bytes(), backups, auth.stat().st_mode & 0o777,
             ssh.stat().st_mode & 0o777, output)
    execs = sum(bool(re.search(r'execve.*= 0$', line))
                for line in log.read_text().splitlines()) if trace else ''
    return elapsed, execs, state


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--base', type=Path, required=True)
    parser.add_argument('--candidate', type=Path,
                        default=Path(__file__).resolve().parents[1] / 'Installers/github-ssh-keys.sh')
    parser.add_argument('--rounds', type=int, default=3)
    parser.add_argument('--cases', default=','.join('%d:%d' % (k, n)
                        for k in (1, 10, 100, 1000) for n in (0, 100, 10000)))
    parser.add_argument('--bash', default='bash')
    parser.add_argument('--trace', action='store_true', help='extra untimed execve count per variant')
    args = parser.parse_args()
    writer = csv.writer(sys.stdout)
    writer.writerow(('fetched', 'existing', 'existing_bytes', 'round', 'variant', 'seconds', 'execve'))
    with tempfile.TemporaryDirectory(prefix='ssh-import-bench-') as name:
        directory = Path(name)
        existing, fetched = fixtures(directory)
        variants = {'base': args.base.resolve(), 'candidate': args.candidate.resolve()}
        for case in args.cases.split(','):
            k, n = map(int, case.split(':'))
            reference = None
            for round_number in range(1, args.rounds + 1 + int(args.trace)):
                trace = round_number > args.rounds
                order = ('base', 'candidate') if round_number % 2 else ('candidate', 'base')
                for variant in order:
                    elapsed, execs, state = run(variants[variant], directory / 'home',
                                               fetched[k], existing[n], args.bash, trace)
                    if reference is None:
                        reference = state
                    if state != reference:
                        raise RuntimeError('Importer behavior differs for ' + case)
                    writer.writerow((k, n, len(existing[n]), 'trace' if trace else round_number,
                                     variant, '' if trace else '%.6f' % elapsed, execs))
                    sys.stdout.flush()


if __name__ == '__main__':
    main()
