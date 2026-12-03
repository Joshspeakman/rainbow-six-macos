#!/usr/bin/env python3
"""r6relay: the internet relay for Rainbow Six co-op. Every player's game dials out to it, so nobody opens a port, a
firewall rule or a router mapping. A host gets a room code; joiners give the code; the relay carries the bytes of each
joiner's TCP connection to the host's game and back. Nothing is parsed past the frame header.

Wire format (relay.c speaks the same; docs/R6-RELAY.md): a frame is [u8 type][u8 peer][u16 length, big-endian] and
the payload.
  01 HELLO  client -> relay   "R6R1 host <build> <CODE|*> <listing> <name>", "R6R1 join <CODE> <build> <password hash|->"
                              or "R6R1 list <build>"; <listing>: "pub" (in the room list) or "priv" (its code only), then
                              ":<password hash>" when the room has one (16 hex digits of SHA-256("room:" + password): the
                              relay never sees the password); (an older host's <name> in its place: private, none; an
                              older joiner's hello ends at <build>); <build>: the first 16
                              hex digits of the game executable's SHA-256 (a join to a host of another build is
                              refused); a host's <CODE> is the room it asks for (the launcher's, shown before the game
                              starts), * for any free one
  02 ROOM   relay -> host     the room's code
  03 OPEN   relay -> host     joiner <peer> arrived;  relay -> joiner (peer 0): you are in
  04 DATA   both ways         host side: peer = the joiner; joiner side: peer 0
  05 CLOSE  both ways         that joiner's connection ended (to a joiner: the host closed it; then the relay hangs up)
  06 PING   07 PONG           either side, any time; a connection silent for IDLE seconds is dropped
  08 ERROR  relay -> client   text ("no such room", "room full", "wrong password", "version", ...); then the relay hangs up
  09 ROOMS  relay -> client   the answer to a list: the public rooms of that build, a line each:
                              "CODE<TAB>players<TAB>16<TAB>locked 0|1<TAB>name"; then the relay hangs up
A payload is at most MAX_PAYLOAD bytes (senders split larger reads); an empty DATA is legal. Every socket has TCP_NODELAY.

Behind a proxy that announces each client with the PROXY protocol (v1, the text header: Fly.io's "proxy_proto"
handler), --proxy-protocol takes the client's address from that header; otherwise every player would seem to come from
the proxy and share one address's limits. A connection without a valid header is then dropped.

On Edgegap (its injected ARBITRIUM_* variables are set) there is no proxy in front: --proxy-protocol is ignored, and
the relay stops its own deployment after EDGEGAP_IDLE_MINUTES (10) with no room and nobody connected.
On SIGTERM (a stop, a deploy, Edgegap's time limit) every connection is sent ERROR "the relay is shutting down" and
closed, and the relay exits 0.

Usage: r6relay.py [--port 2346 --port 443 ...] [--host 0.0.0.0] [--proxy-protocol]. Standard library only (Python 3.8+).
Deploying it: docs/R6-RELAY.md, "Running the relay" (Dockerfile, fly.toml and edgegap.json beside this file)."""
import argparse
import asyncio
import collections
import hmac
import logging
import os
import secrets
import signal
import socket
import struct
import time
import urllib.request

HELLO, ROOM, OPEN, DATA, CLOSE, PING, PONG, ERROR, ROOMS = range(1, 10)
VERSION = 'R6R1'
ALPHABET = 'BCDFGHJKMPQRTVWXY2346789'            # no vowels (no words), no 0/O, 1/I/L, 5/S: read out loud safely
CODE_LEN = 6
MAX_PEERS = 15                                   # joiners per room (the game itself allows fewer)
GAME_PLAYERS = 16                                # what the room list says a room holds (the host and 15 joiners)
ROOMS_BYTES = 3000
MAX_ROOMS = 2000
PER_IP_CONNS = 32
PER_IP_ROOMS = 4
BAD_JOINS_PER_MIN = 20                           # wrong codes from one address before it is refused for a minute
HELLO_TIMEOUT = 10
IDLE = 60
MAX_PAYLOAD = 4096
WRITE_LIMIT = 256 << 10                          # bytes queued for one connection before it is dropped as stuck

log = logging.getLogger('r6relay')


def canon(code):
    """a room code as typed: case and dashes don't matter"""
    return code.upper().replace('-', '')


def frame(kind, peer=0, payload=b''):
    return struct.pack('>BBH', kind, peer, len(payload)) + payload


class FrameTooLong(Exception): pass


def proxy_source(line):
    """a PROXY protocol v1 header ("PROXY TCP4 <src> <dst> <sport> <dport>\\r\\n"): the client's address; '' for
    "PROXY UNKNOWN" (the proxy's own connection, e.g. a health check); None if it isn't a header"""
    if len(line) > 107 or not line.endswith(b'\r\n'): return None
    p = line[:-2].decode('ascii', 'replace').split(' ')
    if p[:2] == ['PROXY', 'UNKNOWN']: return ''
    if len(p) == 6 and p[0] == 'PROXY' and p[1] in ('TCP4', 'TCP6'): return p[2]
    return None


async def read_frame(reader):
    kind, peer, n = struct.unpack('>BBH', await reader.readexactly(4))
    if n > MAX_PAYLOAD: raise FrameTooLong(n)
    return kind, peer, await reader.readexactly(n) if n else b''


class Conn:
    def __init__(self, reader, writer):
        self.reader, self.writer = reader, writer
        self.ip = (writer.get_extra_info('peername') or ('?',))[0]
        self.closed = False
        sock = writer.get_extra_info('socket')
        if sock is not None: sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)

    def send(self, kind, peer=0, payload=b''):
        if self.closed: return
        for k in range(0, max(len(payload), 1), MAX_PAYLOAD):   # a payload larger than one frame is split
            self.writer.write(frame(kind, peer, payload[k:k + MAX_PAYLOAD]))
        if self.writer.transport.get_write_buffer_size() > WRITE_LIMIT:
            log.info('%s: not reading, dropped', self.ip); self.close()

    def close(self):
        if not self.closed:
            self.closed = True
            self.writer.close()


def listing(word):
    """A host's <listing> word: (public, password hash), or None when it is an older host's name."""
    kind, _, pw = word.partition(':')
    if kind not in ('pub', 'priv') or (pw and (len(pw) != 16 or any(c not in '0123456789abcdef' for c in pw))):
        return None
    return kind == 'pub', pw


def clean(name):
    return ''.join(c for c in name if c.isprintable())[:32].strip()


class Room:
    def __init__(self, code, host, build, name='', public=False, password=''):
        self.code, self.host, self.build, self.peers = code, host, build, {}
        self.name, self.public, self.password = name, public, password

    def free_peer(self):
        return next((p for p in range(1, MAX_PEERS + 1) if p not in self.peers), 0)


class Relay:
    def __init__(self, proxy_protocol=False):
        self.proxy_protocol = proxy_protocol
        self.rooms = {}
        self.conns = collections.Counter()
        self.hosted = collections.Counter()
        self.bad = collections.defaultdict(collections.deque)
        self.live = set()                        # every open connection, for a clean shutdown and the idle stop
        self.last_busy = time.monotonic()

    def busy(self):
        return bool(self.live) or bool(self.rooms)

    def shutdown(self):
        """SIGTERM: everyone told, every connection closed."""
        for c in list(self.live):
            c.send(ERROR, 0, b'the relay is shutting down')
            c.close()

    async def idle_stop(self, seconds, stop):
        """On Edgegap: stop this deployment once nobody has been here for `seconds`."""
        while True:
            await asyncio.sleep(min(5.0, max(seconds / 4, 0.5)))
            now = time.monotonic()
            if self.busy():
                self.last_busy = now
            elif now - self.last_busy > seconds:
                log.info('nobody here for %g minutes: stopping this deployment', seconds / 60)
                await asyncio.get_running_loop().run_in_executor(None, stop)
                return

    def new_code(self):
        while True:
            code = ''.join(secrets.choice(ALPHABET) for _ in range(CODE_LEN))
            if code not in self.rooms: return code

    def refused(self, ip):
        q = self.bad[ip]; now = time.monotonic()
        while q and now - q[0] > 60: q.popleft()
        if not q: del self.bad[ip]
        return len(q) >= BAD_JOINS_PER_MIN

    async def serve(self, reader, writer):
        c = Conn(reader, writer)
        self.live.add(c)
        try:
            await self._serve(c, reader, writer)
        finally:
            self.live.discard(c)
            self.last_busy = time.monotonic()

    async def _serve(self, c, reader, writer):
        if self.proxy_protocol:                  # the client's own address, before any limit is counted
            async def header():                  # not "PROXY ": dropped at once, not after HELLO_TIMEOUT
                start = await reader.readexactly(6)
                return start + await reader.readuntil(b'\r\n') if start == b'PROXY ' else b''
            try: ip = proxy_source(await asyncio.wait_for(header(), HELLO_TIMEOUT))
            except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, asyncio.TimeoutError, ConnectionError, OSError): ip = None
            if ip is None: c.close(); return
            if ip: c.ip = ip
        if self.conns[c.ip] >= PER_IP_CONNS: c.close(); return
        self.conns[c.ip] += 1
        try:
            kind, _, body = await asyncio.wait_for(read_frame(reader), HELLO_TIMEOUT)
            words = body.decode('utf-8', 'replace').split()
            if kind != HELLO or len(words) < 2 or words[0] != VERSION:
                c.send(ERROR, 0, b'version: this relay speaks ' + VERSION.encode()); return
            if words[1] == 'host' and len(words) >= 5:
                how = listing(words[4])
                public, password = how or (False, '')
                await self.host(c, words[2].lower(), canon(words[3]), clean(' '.join(words[5:] if how else words[4:])), public, password)
            elif words[1] == 'join' and len(words) in (4, 5): await self.join(c, canon(words[2]), words[3].lower(), words[4] if len(words) == 5 else '-')
            elif words[1] == 'list' and len(words) == 3: c.send(ROOMS, 0, self.room_list(words[2].lower()))
            else: c.send(ERROR, 0, b'bad hello')
        except (asyncio.IncompleteReadError, asyncio.TimeoutError, ConnectionError, OSError, FrameTooLong):
            pass
        finally:
            c.close()
            self.conns[c.ip] -= 1
            if self.conns[c.ip] <= 0: del self.conns[c.ip]

    def room_list(self, build):
        out = b''
        for r in sorted(self.rooms.values(), key=lambda r: (-len(r.peers), r.name)):
            if not r.public or r.build != build:
                continue
            line = f'{r.code}\t{1 + len(r.peers)}\t{GAME_PLAYERS}\t{1 if r.password else 0}\t{r.name}\n'.encode()
            if len(out) + len(line) > ROOMS_BYTES:
                break
            out += line
        return out

    async def host(self, c, build, want, name='', public=False, password=''):
        if len(self.rooms) >= MAX_ROOMS or self.hosted[c.ip] >= PER_IP_ROOMS:
            c.send(ERROR, 0, b'relay full, try again later'); return
        if want != '*' and (len(want) != CODE_LEN or any(ch not in ALPHABET for ch in want)):
            c.send(ERROR, 0, b'bad room code'); return
        if want != '*' and self.refused(c.ip): c.send(ERROR, 0, b'too many wrong codes, wait a minute'); return
        if want in self.rooms:                   # tells that the code exists: counted like a wrong join code
            self.bad[c.ip].append(time.monotonic()); c.send(ERROR, 0, b'room code in use'); return
        room = Room(self.new_code() if want == '*' else want, c, build, name, public, password); self.rooms[room.code] = room; self.hosted[c.ip] += 1
        log.info('%s: hosting %s (%s%s)', c.ip, room.code, 'public' if public else 'private', ', password' if password else '')
        c.send(ROOM, 0, room.code.encode())
        try:
            while True:
                kind, peer, body = await asyncio.wait_for(read_frame(c.reader), IDLE)
                j = room.peers.get(peer)
                if kind == DATA and j: j.send(DATA, 0, body)
                elif kind == CLOSE and j: j.send(CLOSE); j.close(); room.peers.pop(peer, None)
                elif kind == PING: c.send(PONG, peer, body)
        finally:
            del self.rooms[room.code]
            self.hosted[c.ip] -= 1
            if self.hosted[c.ip] <= 0: del self.hosted[c.ip]
            for j in room.peers.values(): j.send(CLOSE); j.close()
            room.peers.clear()                   # a joiner leaving late has no host to tell
            log.info('%s: room %s closed', c.ip, room.code)

    async def join(self, c, code, build, password='-'):
        if self.refused(c.ip): c.send(ERROR, 0, b'too many wrong codes, wait a minute'); return
        room = self.rooms.get(code)
        if not room: self.bad[c.ip].append(time.monotonic()); c.send(ERROR, 0, b'no such room'); return
        if build != room.build: c.send(ERROR, 0, b'version: the host runs another build of the game'); return
        if room.password and not hmac.compare_digest(password, room.password):
            self.bad[c.ip].append(time.monotonic()); c.send(ERROR, 0, b'wrong password'); return
        peer = room.free_peer()
        if not peer: c.send(ERROR, 0, b'room full'); return
        room.peers[peer] = c
        log.info('%s: joined %s as %d', c.ip, code, peer)
        room.host.send(OPEN, peer); c.send(OPEN)
        try:
            while not c.closed:
                kind, _, body = await asyncio.wait_for(read_frame(c.reader), IDLE)
                if kind == DATA: room.host.send(DATA, peer, body)
                elif kind == CLOSE: break
                elif kind == PING: c.send(PONG, 0, body)
        finally:
            if room.peers.get(peer) is c:
                del room.peers[peer]
                room.host.send(CLOSE, peer)


def edgegap_self_stop():
    """On Edgegap: a function that stops this deployment (its injected ARBITRIUM_DELETE_URL/TOKEN), else None."""
    url, token = os.environ.get('ARBITRIUM_DELETE_URL', ''), os.environ.get('ARBITRIUM_DELETE_TOKEN', '')
    if not url or not token: return None

    def stop():
        try:
            with urllib.request.urlopen(urllib.request.Request(url, method='DELETE', headers={'Authorization': token}), timeout=15) as r:
                log.info('self-stop: Edgegap answered %d', r.status)
        except Exception as e:                   # Edgegap's own time limit still ends it
            log.info('self-stop failed: %s', e)
    return stop


async def main(argv=None):
    ap = argparse.ArgumentParser(description='Rainbow Six co-op relay')
    ap.add_argument('--host', default='0.0.0.0')
    ap.add_argument('--port', type=int, action='append', help='TCP port to listen on (repeatable; default 2346)')
    ap.add_argument('--proxy-protocol', action='store_true', help="each connection starts with a PROXY v1 header (behind Fly.io's proxy_proto)")
    a = ap.parse_args(argv)
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(message)s')
    on_edgegap = bool(os.environ.get('ARBITRIUM_REQUEST_ID'))
    if on_edgegap and a.proxy_protocol:
        log.info('on Edgegap: no proxy in front, so --proxy-protocol is ignored')
    relay = Relay(proxy_protocol=a.proxy_protocol and not on_edgegap)
    servers = [await asyncio.start_server(relay.serve, a.host, p) for p in (a.port or [2346])]
    for s in servers:
        for sock in s.sockets: log.info('listening on %s:%d', *sock.getsockname()[:2])
    tasks = []
    stop = edgegap_self_stop()
    if stop:
        minutes = float(os.environ.get('EDGEGAP_IDLE_MINUTES', '10') or 10)
        log.info('on Edgegap: deployment %s; it stops itself after %g minutes with nobody connected',
                 os.environ.get('ARBITRIUM_REQUEST_ID', '?'), minutes)
        tasks.append(asyncio.ensure_future(relay.idle_stop(minutes * 60, stop)))
    done = asyncio.Event()
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try: loop.add_signal_handler(sig, lambda s=sig: (log.info('%s: closing', signal.Signals(s).name), done.set()))
        except (NotImplementedError, RuntimeError): pass        # Windows: Ctrl+C still raises KeyboardInterrupt
    await done.wait()
    relay.shutdown()
    for s in servers: s.close()
    for t in tasks: t.cancel()
    await asyncio.sleep(0.2)                     # the ERROR frames out
    log.info('closed')


if __name__ == '__main__':
    try: asyncio.run(main())
    except KeyboardInterrupt: pass
