# Goonj wire protocol, version 1

The phone app and the Mac app talk over UDP on the local network. The Mac app
listens on port **47390** (or a free port if that one is taken) and announces
itself with Bonjour as `_goonj._udp`. The phone uses one UDP socket for
everything, so the Mac always answers to the address it heard from.

All integers in headers are **big-endian**. Audio samples are **16-bit signed,
little-endian, interleaved stereo** (left, right, left, right, …), exactly as
Android captures them.

## Common header (4 bytes)

| Offset | Size | Field                         |
| ------ | ---- | ----------------------------- |
| 0      | 2    | Magic `GJ` (`0x47 0x4A`)      |
| 2      | 1    | Version, `1`                  |
| 3      | 1    | Type (see below)              |

| Type | Name    | Direction    |
| ---- | ------- | ------------ |
| 1    | HELLO   | phone → Mac  |
| 2    | WELCOME | Mac → phone  |
| 3    | DENIED  | Mac → phone  |
| 4    | AUDIO   | phone → Mac  |
| 5    | PING    | Mac → phone  |
| 6    | PONG    | phone → Mac  |
| 7    | BYE     | either way   |

## HELLO (29 bytes + name)

| Offset | Size | Field                                                       |
| ------ | ---- | ----------------------------------------------------------- |
| 4      | 1    | Flags. Bit 0 = probe: check pairing only, start no session  |
| 5      | 16   | Device id: 16 random bytes the phone makes once and keeps   |
| 21     | 2    | Pairing code 0–9999, or `0xFFFF` for none                   |
| 23     | 4    | Sample rate in Hz (48000, or 44100 on phones without 48k)   |
| 27     | 1    | Channels, always 2                                          |
| 28     | 1    | Name length *n* (at most 64)                                |
| 29     | *n*  | Phone name, UTF-8                                           |

The Mac answers:

- **WELCOME** when the device id is already trusted, or when the code matches
  the code shown on the Mac (the device id is trusted from then on).
- **DENIED** reason 1 (code needed) for an unknown device id with no code,
  reason 2 (wrong code), or reason 3 (unsupported format).

A HELLO without the probe flag starts a new session. It replaces any session
already running. If another phone was streaming, that phone gets a BYE.

The one exception is a HELLO from the phone that already owns the running session,
at the same sample rate. It **resumes** that session: the Mac answers with the same
session id and keeps what it has buffered, so a phone that briefly lost the Mac's
pings never cuts the sound.

## WELCOME (9 bytes + name)

| Offset | Size | Field                                       |
| ------ | ---- | ------------------------------------------- |
| 4      | 4    | Session id (0 in the answer to a probe)     |
| 8      | 1    | Name length *n*                             |
| 9      | *n*  | Mac name, UTF-8                             |

## DENIED (5 bytes)

| Offset | Size | Field                                              |
| ------ | ---- | -------------------------------------------------- |
| 4      | 1    | Reason: 1 code needed, 2 wrong code, 3 unsupported |

## AUDIO (24 bytes + samples)

| Offset | Size | Field                                                             |
| ------ | ---- | ----------------------------------------------------------------- |
| 4      | 4    | Session id                                                        |
| 8      | 4    | Sequence number, +1 per packet                                    |
| 12     | 8    | Position: index of the slice's first frame since capture started |
| 20     | 2    | Frames in this slice (*f*)                                        |
| 22     | 2    | Frames in the backup copy (*b*): the previous slice, or 0         |
| 24     | 4·*f* | This slice                                                       |
| 24+4·*f* | 4·*b* | Backup copy of the previous slice (position − *b*)             |

The phone sends a slice of **120 frames (2.5 ms at 48 kHz)** as soon as it is
captured. Each packet also carries the slice before it, so one lost packet
leaves no gap. A full packet is 24 + 480 + 480 = **984 bytes**, below the
1,400-byte limit, so Wi-Fi never splits it. That is 400 packets and about
3.1 Mbit/s.

Positions let the Mac put every slice in its place, whatever order packets
arrive in, and tell a lost slice from a late one.

## PING / PONG (16 bytes)

| Offset | Size | Field                                    |
| ------ | ---- | ---------------------------------------- |
| 4      | 4    | Session id                               |
| 8      | 8    | Mac clock in nanoseconds, echoed back    |

The Mac sends a PING every 0.5 s while a session runs, and the phone echoes it
as a PONG. The Mac gets the round-trip time from it.

- **Mac:** ends a session only after hearing nothing at all from the phone (no
  audio and no PONG) for 15 s. Audio alone is no sign of life, because some
  phones send nothing while no app is playing.
- **Phone:** if it hears no PING for 4 s, it sends a HELLO every 2 s until the Mac
  answers. The Mac resumes the same session, or starts a new one if the Mac app
  was restarted. After 8 s without a PING, the phone also looks for the Mac on
  Bonjour again, and follows it if the Mac's address or port changed.
- **Mac listener:** if the Mac's network changes, it listens again on the same
  port, because the phone keeps sending there.

## BYE (8 bytes)

| Offset | Size | Field       |
| ------ | ---- | ----------- |
| 4      | 4    | Session id  |

From the phone: streaming stopped. From the Mac: Disconnect was pressed, or
another phone took over. The phone then stops streaming.

## Golden bytes

Both apps' unit tests check these exact bytes (hex).

| Packet  | Values | Bytes |
| ------- | ------ | ----- |
| HELLO   | probe, id 00…0F, code 4821, 48000 Hz, 2 ch, "Spark 8" | `474A010101000102030405060708090A0B0C0D0E0F12D50000BB800207537061726B2038` |
| AUDIO   | session 0x01020304, seq 5, pos 0x100000002, 2 frames (1, −1, 256, −256), backup 1 frame (32767, −32768) | `474A010401020304000000050000000100000002000200010100FFFF000100FFFF7F0080` |
| PONG    | session 0x01020304, time 0x0102030405060708 | `474A0106010203040102030405060708` |
| WELCOME | session 0xA1B2C3D4, "MacBook" | `474A0102A1B2C3D4074D6163426F6F6B` |
| PING    | session 0x01020304, time 0x0102030405060708 | `474A0105010203040102030405060708` |
| DENIED  | wrong code | `474A010302` |
| BYE     | session 0x01020304 | `474A010701020304` |
