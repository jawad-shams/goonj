#!/usr/bin/env python3
"""Pretends to be the phone: streams a test tone to Goonj on a Mac.

Use it to check the Mac app on its own, e.g. on the Mac itself:

    python3 tools/fake_phone.py 127.0.0.1
    python3 tools/fake_phone.py 192.168.1.20 --code 4821

It speaks the same protocol as the Android app (docs/protocol.md): HELLO, then 2.5 ms
AUDIO packets that each carry a backup copy of the slice before, PONG for every PING,
and BYE on Ctrl+C. Needs only Python 3.
"""
import argparse, math, os, select, socket, struct, sys, time

PORT = 47390
RATE = 48000
SLICE = 120
HELLO, WELCOME, DENIED, AUDIO, PING, PONG, BYE = range(1, 8)


def header(kind):
    return b'GJ' + bytes([1, kind])


def hello(device_id, code, probe, name):
    n = name.encode()[:64]
    return (header(HELLO) + bytes([1 if probe else 0]) + device_id
            + struct.pack('>HIBB', 0xFFFF if code is None else code, RATE, 2, len(n)) + n)


def audio(session, seq, pos, cur, prev):
    frames = len(cur) // 4
    backup = len(prev) // 4
    return header(AUDIO) + struct.pack('>IIQHH', session, seq, pos, frames, backup) + cur + prev


def parse(data):
    if len(data) < 4 or data[:3] != b'GJ\x01':
        return None
    kind = data[3]
    if kind == WELCOME and len(data) >= 9:
        session, n = struct.unpack('>IB', data[4:9])
        return ('welcome', session, data[9:9 + n].decode(errors='replace'))
    if kind == DENIED and len(data) >= 5:
        return ('denied', data[4])
    if kind == PING and len(data) >= 16:
        return ('ping',) + struct.unpack('>IQ', data[4:16])
    if kind == BYE and len(data) >= 8:
        return ('bye', struct.unpack('>I', data[4:8])[0])
    return None


def tone(pos, frames, freq):
    out = bytearray()
    for i in range(frames):
        v = int(9000 * math.sin(2 * math.pi * freq * (pos + i) / RATE))
        out += struct.pack('<hh', v, v)
    return bytes(out)


def handshake(sock, addr, device_id, code):
    msg = hello(device_id, code, False, 'Fake phone')
    for _ in range(5):
        sock.sendto(msg, addr)
        end = time.time() + 0.6
        while time.time() < end:
            ready, _, _ = select.select([sock], [], [], 0.1)
            if not ready:
                continue
            m = parse(sock.recv(2048))
            if m and m[0] == 'welcome':
                return m
            if m and m[0] == 'denied':
                return m
    return None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('host')
    ap.add_argument('--port', type=int, default=PORT)
    ap.add_argument('--code', type=int, help='pairing code shown on the Mac')
    ap.add_argument('--freq', type=float, default=440.0)
    ap.add_argument('--loss', type=float, default=0.0, help='drop this share of packets, e.g. 0.05')
    args = ap.parse_args()

    addr = (args.host, args.port)
    id_file = os.path.expanduser('~/.goonj_fake_phone_id')
    if os.path.exists(id_file):
        device_id = bytes.fromhex(open(id_file).read().strip())
    else:
        device_id = os.urandom(16)
        open(id_file, 'w').write(device_id.hex())

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.IPPROTO_IP, socket.IP_TOS, 0xB8)
    answer = handshake(sock, addr, device_id, args.code)
    if answer is None:
        sys.exit(f'No answer from {addr[0]}:{addr[1]}. Is Goonj running there?')
    if answer[0] == 'denied':
        sys.exit({1: 'The Mac wants the pairing code: add --code NNNN.',
                  2: 'Wrong pairing code.'}.get(answer[1], 'The Mac refused this format.'))
    session, mac = answer[1], answer[2]
    print(f'Streaming a {args.freq:.0f} Hz tone to {mac}. Ctrl+C to stop.')

    import random
    start = time.perf_counter()
    pos, seq, prev = 0, 0, b''
    try:
        while True:
            due = start + (pos + SLICE) / RATE
            while True:
                wait = due - time.perf_counter()
                ready, _, _ = select.select([sock], [], [], max(0.0, wait))
                if ready:
                    m = parse(sock.recv(2048))
                    if m and m[0] == 'ping' and m[1] == session:
                        sock.sendto(header(PONG) + struct.pack('>IQ', m[1], m[2]), addr)
                    elif m and m[0] == 'bye' and m[1] == session:
                        print('The Mac ended the stream.')
                        return
                if wait <= 0:
                    break
            cur = tone(pos, SLICE, args.freq)
            if random.random() >= args.loss:
                sock.sendto(audio(session, seq, pos, cur, prev), addr)
            prev = cur
            seq += 1
            pos += SLICE
    except KeyboardInterrupt:
        sock.sendto(header(BYE) + struct.pack('>I', session), addr)
        print('\nStopped.')


if __name__ == '__main__':
    main()
