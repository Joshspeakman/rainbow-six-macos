#!/usr/bin/env python3
"""Find a Game and room passwords, end to end on this Mac: the relay (recomp/relay/r6relay.py), hosting stand-ins with
the game's relay side (tests/relay_test.c) for a public room, a public room with a password and a private room, the
launch window's own room list (DS_LAUNCHER_ROOMS: what Find a Game would show), and joiners with no password, a wrong
one and the right one.

  cc -O1 -g -o /tmp/relay_test tests/relay_test.c -pthread
  python3 tests/room_list_e2e.py /tmp/relay_test --app <work>/app/RainbowSix --game <the co-op mod's folder>
  (RELAY_E2E_ADDR=host:port: against a relay already running instead)
"""
import argparse, hashlib, os, socket, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent
ap = argparse.ArgumentParser()
ap.add_argument('bin'); ap.add_argument('--app', required=True); ap.add_argument('--game', required=True)
a = ap.parse_args()
KEY = "hklm\\software\\red storm entertainment\\tom clancy's rainbow six"


def free():
    s = socket.socket(); s.bind(('127.0.0.1', 0)); p = s.getsockname()[1]; s.close(); return p


def pw_hash(pw):
    return hashlib.sha256(('room:' + pw).encode()).hexdigest()[:16]


def status(path, until, timeout=15):
    end = time.time() + timeout; st = {}
    while time.time() < end:
        try: st = dict(l.split('=', 1) for l in Path(path).read_text().splitlines() if '=' in l)
        except OSError: st = {}
        if until(st): break
        time.sleep(0.05)
    return st


tmp = Path(tempfile.mkdtemp(prefix='r6-rooms-')); rp = free()
remote = os.environ.get('RELAY_E2E_ADDR', '').strip()
relay = None if remote else subprocess.Popen([sys.executable, str(HERE.parent / 'relay' / 'r6relay.py'), '--host', '127.0.0.1', '--port', str(rp)],
                                             stderr=subprocess.PIPE, text=True)
addr = remote or f'127.0.0.1:{rp}'
procs = []
try:
    if relay:
        while 'listening' not in relay.stderr.readline(): pass
    exe = Path(a.game) / 'RainbowSix.exe'
    build = hashlib.sha256(exe.read_bytes()).hexdigest()[:16]                 # what the launcher reports
    base = dict(os.environ, R6_RELAY=addr, R6_RELAY_BUILD=build)
    for k, (code, name, extra) in enumerate([('K7QM4X', 'Open Ops', {'R6_RELAY_PUBLIC': '1'}),
                                             ('TMV4Q2', 'Locked Ops', {'R6_RELAY_PUBLIC': '1', 'R6_RELAY_PASS': pw_hash('hunter2')}),
                                             ('QMX7KD', 'Hidden Ops', {})]):
        gp = free()
        procs.append(subprocess.Popen([a.bin, 'host', str(gp)], stdin=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                      env=dict(base, R6_ROOM='host', R6_RELAY_CODE=code, R6_RELAY_NAME=name, R6_RELAY_GAME_PORT=str(gp),
                                               R6_RELAY_STATUS=str(tmp / f'host{k}.txt'), **extra)))
        status(tmp / f'host{k}.txt', lambda s: s.get('state') == 'hosting')
    data = tmp / 'data'; data.mkdir()
    rows = {'R6RelayMode': 'join', 'R6RelayServer': addr}
    (data / 'registry.txt').write_text(''.join(f'{KEY}\t{n}\t1\t{(v + chr(0)).encode().hex()}\n' for n, v in rows.items()))
    r = subprocess.run([a.app, '--exe', str(exe), '--game', a.game, '--data', str(data)], env=dict(os.environ, DS_LAUNCHER_ROOMS='1'),
                       capture_output=True, text=True, timeout=60)
    listed = [l for l in r.stdout.splitlines() if l.startswith('launcher: room ')]
    print('\n'.join(listed) or r.stdout + r.stderr[-2000:])
    assert len(listed) == 2, listed
    assert any('K7QM4X 1/16 locked=0 Open Ops' in l for l in listed) and any('TMV4Q2 1/16 locked=1 Locked Ops' in l for l in listed), listed

    def join(tag, pw):
        port = str(free()); env = dict(base, R6_ROOM='TMV4Q2', R6_RELAY_LOCAL_PORT=port, R6_RELAY_STATUS=str(tmp / f'{tag}.txt'))
        if pw is not None: env['R6_RELAY_PASS'] = pw_hash(pw)
        p = subprocess.Popen([a.bin, 'join', port, '1000'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env=env)
        out = p.communicate(timeout=30)[0].split()
        return out, status(tmp / f'{tag}.txt', lambda s: s.get('state') in ('error', 'joined', 'idle'), 5)
    for tag, pw in (('nopw', None), ('wrongpw', 'hunter3')):
        out, st = join(tag, pw); assert st.get('message') == 'wrong password', (tag, out, st)
    out, st = join('rightpw', 'hunter2'); assert out[:1] == ['ok'], (out, st)
    # a code typed by hand and the Password row: the launcher hands the game the hash it checks (DS_LAUNCHER_APPLY)
    data2 = tmp / 'data2'; data2.mkdir()
    rows = {'R6RelayMode': 'join', 'R6RelayServer': addr, 'R6RelayJoinCode': 'TMV-4Q2', 'R6RelayJoinPassHash': pw_hash('hunter2')}
    (data2 / 'registry.txt').write_text(''.join(f'{KEY}\t{n}\t1\t{(v + chr(0)).encode().hex()}\n' for n, v in rows.items()))
    r = subprocess.run([a.app, '--exe', str(exe), '--game', a.game, '--data', str(data2)],
                       env=dict(os.environ, DS_LAUNCHER_SHOT=str(tmp / 'x.png'), DS_LAUNCHER_APPLY='1'), capture_output=True, text=True, timeout=60)
    given = dict(l[len('launcher: '):].split('=', 1) for l in r.stdout.splitlines() if l.startswith('launcher: R6_'))
    assert given.get('R6_ROOM') == 'TMV4Q2' and given.get('R6_RELAY_PASS') == pw_hash('hunter2'), given
    print('room list e2e: OK (public rooms listed by the launch window, a private one not; a room with a password refuses no password and a wrong one, takes the right one; a typed code with the Password row hands the game the hash)')
finally:
    for p in procs:
        if p.stdin: p.stdin.close()
        p.kill()
    if relay: relay.terminate(); relay.wait(timeout=10)
