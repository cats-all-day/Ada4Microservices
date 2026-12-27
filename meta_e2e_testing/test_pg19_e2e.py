#!/usr/bin/env python3
"""Reproducible Compose E2E integration test for http2_webserver against real PostgreSQL 19.

Exercises real wire-level interoperability across pg_wire (SCRAM-SHA-256 + Extended Queries),
pg_pooler (transaction-mode pooling under PG_POOL_SIZE=1 contention), and http2_webserver
(both TCP and Cloud SQL-style /run/postgresql AF_UNIX socket paths, readiness transitions,
and two-phase GOAWAY SIGTERM graceful drain).

Stdlib-only (Python 3.10+). Works with both `podman compose` and `docker compose`.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import socket
import struct
import subprocess
import sys
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
COMPOSE_FILE = SCRIPT_DIR / "compose.yaml"
SERVER_BIN = SCRIPT_DIR / "e2e_app" / "bin" / "e2e_app"
DEFAULT_PROJECT = "ada4m_pg19_e2e"

# HTTP/2 constants (RFC 9113)
CLIENT_PREFACE = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
FRAME_DATA = 0x0
FRAME_HEADERS = 0x1
FRAME_PRIORITY = 0x2
FRAME_RST_STREAM = 0x3
FRAME_SETTINGS = 0x4
FRAME_PUSH_PROMISE = 0x5
FRAME_PING = 0x6
FRAME_GOAWAY = 0x7
FRAME_WINDOW_UPDATE = 0x8
FRAME_CONTINUATION = 0x9

FLAG_END_STREAM = 0x1
FLAG_ACK = 0x1
FLAG_END_HEADERS = 0x4
FLAG_PADDED = 0x8
FLAG_PRIORITY = 0x20

MAX_STREAM_ID = 0x7FFFFFFF

# RFC 7541 Appendix A: Static Table (1-indexed; index 0 unused)
STATIC_TABLE: list[tuple[str, str]] = [
    ("", ""),
    (":authority", ""),
    (":method", "GET"),
    (":method", "POST"),
    (":path", "/"),
    (":path", "/index.html"),
    (":scheme", "http"),
    (":scheme", "https"),
    (":status", "200"),
    (":status", "204"),
    (":status", "206"),
    (":status", "304"),
    (":status", "400"),
    (":status", "404"),
    (":status", "500"),
    ("accept-charset", ""),
    ("accept-encoding", "gzip, deflate"),
    ("accept-language", ""),
    ("accept-ranges", ""),
    ("accept", ""),
    ("access-control-allow-origin", ""),
    ("age", ""),
    ("allow", ""),
    ("authorization", ""),
    ("cache-control", ""),
    ("content-disposition", ""),
    ("content-encoding", ""),
    ("content-language", ""),
    ("content-length", ""),
    ("content-location", ""),
    ("content-range", ""),
    ("content-type", ""),
    ("cookie", ""),
    ("date", ""),
    ("etag", ""),
    ("expect", ""),
    ("expires", ""),
    ("from", ""),
    ("host", ""),
    ("if-match", ""),
    ("if-modified-since", ""),
    ("if-none-match", ""),
    ("if-range", ""),
    ("if-unmodified-since", ""),
    ("last-modified", ""),
    ("link", ""),
    ("location", ""),
    ("max-forwards", ""),
    ("proxy-authenticate", ""),
    ("proxy-authorization", ""),
    ("range", ""),
    ("referer", ""),
    ("refresh", ""),
    ("retry-after", ""),
    ("server", ""),
    ("set-cookie", ""),
    ("strict-transport-security", ""),
    ("transfer-encoding", ""),
    ("user-agent", ""),
    ("vary", ""),
    ("via", ""),
    ("www-authenticate", ""),
]

# RFC 7541 Appendix B: Huffman code table (code, bit_length) for byte symbols 0..255
HUFFMAN_CODES: list[tuple[int, int]] = [
    (0x00001FF8, 13), (0x007FFFD8, 23), (0x0FFFFFE2, 28), (0x0FFFFFE3, 28),
    (0x0FFFFFE4, 28), (0x0FFFFFE5, 28), (0x0FFFFFE6, 28), (0x0FFFFFE7, 28),
    (0x0FFFFFE8, 28), (0x00FFFFEA, 24), (0x3FFFFFFC, 30), (0x0FFFFFE9, 28),
    (0x0FFFFFEA, 28), (0x3FFFFFFD, 30), (0x0FFFFFEB, 28), (0x0FFFFFEC, 28),
    (0x0FFFFFED, 28), (0x0FFFFFEE, 28), (0x0FFFFFEF, 28), (0x0FFFFFF0, 28),
    (0x0FFFFFF1, 28), (0x0FFFFFF2, 28), (0x3FFFFFFE, 30), (0x0FFFFFF3, 28),
    (0x0FFFFFF4, 28), (0x0FFFFFF5, 28), (0x0FFFFFF6, 28), (0x0FFFFFF7, 28),
    (0x0FFFFFF8, 28), (0x0FFFFFF9, 28), (0x0FFFFFFA, 28), (0x0FFFFFFB, 28),
    (0x00000014, 6),  (0x000003F8, 10), (0x000003F9, 10), (0x00000FFA, 12),
    (0x00001FF9, 13), (0x00000015, 6),  (0x000000F8, 8),  (0x000007FA, 11),
    (0x000003FA, 10), (0x000003FB, 10), (0x000000F9, 8),  (0x000007FB, 11),
    (0x000000FA, 8),  (0x00000016, 6),  (0x00000017, 6),  (0x00000018, 6),
    (0x00000000, 5),  (0x00000001, 5),  (0x00000002, 5),  (0x00000019, 6),
    (0x0000001A, 6),  (0x0000001B, 6),  (0x0000001C, 6),  (0x0000001D, 6),
    (0x0000001E, 6),  (0x0000001F, 6),  (0x0000005C, 7),  (0x000000FB, 8),
    (0x00007FFC, 15), (0x00000020, 6),  (0x00000FFB, 12), (0x000003FC, 10),
    (0x00001FFA, 13), (0x00000021, 6),  (0x0000005D, 7),  (0x0000005E, 7),
    (0x0000005F, 7),  (0x00000060, 7),  (0x00000061, 7),  (0x00000062, 7),
    (0x00000063, 7),  (0x00000064, 7),  (0x00000065, 7),  (0x00000066, 7),
    (0x00000067, 7),  (0x00000068, 7),  (0x00000069, 7),  (0x0000006A, 7),
    (0x0000006B, 7),  (0x0000006C, 7),  (0x0000006D, 7),  (0x0000006E, 7),
    (0x0000006F, 7),  (0x00000070, 7),  (0x00000071, 7),  (0x00000072, 7),
    (0x000000FC, 8),  (0x00000073, 7),  (0x000000FD, 8),  (0x00001FFB, 13),
    (0x0007FFF0, 19), (0x00001FFC, 13), (0x00003FFC, 14), (0x00000022, 6),
    (0x00007FFD, 15), (0x00000003, 5),  (0x00000023, 6),  (0x00000004, 5),
    (0x00000024, 6),  (0x00000005, 5),  (0x00000025, 6),  (0x00000026, 6),
    (0x00000027, 6),  (0x00000006, 5),  (0x00000074, 7),  (0x00000075, 7),
    (0x00000028, 6),  (0x00000029, 6),  (0x0000002A, 6),  (0x00000007, 5),
    (0x0000002B, 6),  (0x00000076, 7),  (0x0000002C, 6),  (0x00000008, 5),
    (0x00000009, 5),  (0x0000002D, 6),  (0x00000077, 7),  (0x00000078, 7),
    (0x00000079, 7),  (0x0000007A, 7),  (0x0000007B, 7),  (0x00007FFE, 15),
    (0x000007FC, 11), (0x00003FFD, 14), (0x00001FFD, 13), (0x0FFFFFFC, 28),
    (0x000FFFE6, 20), (0x003FFFD2, 22), (0x000FFFE7, 20), (0x000FFFE8, 20),
    (0x003FFFD3, 22), (0x003FFFD4, 22), (0x003FFFD5, 22), (0x007FFFD9, 23),
    (0x003FFFD6, 22), (0x007FFFDA, 23), (0x007FFFDB, 23), (0x007FFFDC, 23),
    (0x007FFFDD, 23), (0x007FFFDE, 23), (0x00FFFFEB, 24), (0x007FFFDF, 23),
    (0x00FFFFEC, 24), (0x00FFFFED, 24), (0x003FFFD7, 22), (0x007FFFE0, 23),
    (0x00FFFFEE, 24), (0x007FFFE1, 23), (0x007FFFE2, 23), (0x007FFFE3, 23),
    (0x007FFFE4, 23), (0x001FFFDC, 21), (0x003FFFD8, 22), (0x007FFFE5, 23),
    (0x003FFFD9, 22), (0x007FFFE6, 23), (0x007FFFE7, 23), (0x00FFFFEF, 24),
    (0x003FFFDA, 22), (0x001FFFDD, 21), (0x000FFFE9, 20), (0x003FFFDB, 22),
    (0x003FFFDC, 22), (0x007FFFE8, 23), (0x007FFFE9, 23), (0x001FFFDE, 21),
    (0x007FFFEA, 23), (0x003FFFDD, 22), (0x003FFFDE, 22), (0x00FFFFF0, 24),
    (0x001FFFDF, 21), (0x003FFFDF, 22), (0x007FFFEB, 23), (0x007FFFEC, 23),
    (0x001FFFE0, 21), (0x001FFFE1, 21), (0x003FFFE0, 22), (0x001FFFE2, 21),
    (0x007FFFED, 23), (0x003FFFE1, 22), (0x007FFFEE, 23), (0x007FFFEF, 23),
    (0x000FFFEA, 20), (0x003FFFE2, 22), (0x003FFFE3, 22), (0x003FFFE4, 22),
    (0x007FFFF0, 23), (0x003FFFE5, 22), (0x003FFFE6, 22), (0x007FFFF1, 23),
    (0x03FFFFE0, 26), (0x03FFFFE1, 26), (0x000FFFEB, 20), (0x0007FFF1, 19),
    (0x003FFFE7, 22), (0x007FFFF2, 23), (0x003FFFE8, 22), (0x01FFFFEC, 25),
    (0x03FFFFE2, 26), (0x03FFFFE3, 26), (0x03FFFFE4, 26), (0x07FFFFDE, 27),
    (0x07FFFFDF, 27), (0x03FFFFE5, 26), (0x00FFFFF1, 24), (0x01FFFFED, 25),
    (0x0007FFF2, 19), (0x001FFFE3, 21), (0x03FFFFE6, 26), (0x07FFFFE0, 27),
    (0x07FFFFE1, 27), (0x03FFFFE7, 26), (0x07FFFFE2, 27), (0x00FFFFF2, 24),
    (0x001FFFE4, 21), (0x001FFFE5, 21), (0x03FFFFE8, 26), (0x03FFFFE9, 26),
    (0x0FFFFFFD, 28), (0x07FFFFE3, 27), (0x07FFFFE4, 27), (0x07FFFFE5, 27),
    (0x000FFFEC, 20), (0x00FFFFF3, 24), (0x000FFFED, 20), (0x001FFFE6, 21),
    (0x003FFFE9, 22), (0x001FFFE7, 21), (0x001FFFE8, 21), (0x007FFFF3, 23),
    (0x003FFFEA, 22), (0x003FFFEB, 22), (0x01FFFFEE, 25), (0x01FFFFEF, 25),
    (0x00FFFFF4, 24), (0x00FFFFF5, 24), (0x03FFFFEA, 26), (0x007FFFF4, 23),
    (0x03FFFFEB, 26), (0x07FFFFE6, 27), (0x03FFFFEC, 26), (0x03FFFFED, 26),
    (0x07FFFFE7, 27), (0x07FFFFE8, 27), (0x07FFFFE9, 27), (0x07FFFFEA, 27),
    (0x07FFFFEB, 27), (0x0FFFFFFE, 28), (0x07FFFFEC, 27), (0x07FFFFED, 27),
    (0x07FFFFEE, 27), (0x07FFFFEF, 27), (0x07FFFFF0, 27), (0x03FFFFEE, 26),
]


def _build_huffman_trie() -> list[list]:
    # Node: [child0, child1, symbol_or_None]
    root: list = [None, None, None]
    for sym, (code, bits) in enumerate(HUFFMAN_CODES):
        node = root
        for shift in range(bits - 1, -1, -1):
            bit = (code >> shift) & 1
            if node[bit] is None:
                node[bit] = [None, None, None]
            node = node[bit]
        assert node[2] is None, f"Duplicate Huffman prefix for symbol {sym}"
        node[2] = sym
    return root


HUFFMAN_TRIE = _build_huffman_trie()


def huffman_decode(data: bytes) -> bytes:
    out = bytearray()
    node = HUFFMAN_TRIE
    bits_since_sym = 0
    all_ones = True
    for byte in data:
        for shift in range(7, -1, -1):
            bit = (byte >> shift) & 1
            nxt = node[bit]
            if nxt is None:
                raise ValueError("Invalid HPACK Huffman sequence")
            node = nxt
            bits_since_sym += 1
            if bit == 0:
                all_ones = False
            if node[2] is not None:
                out.append(node[2])
                node = HUFFMAN_TRIE
                bits_since_sym = 0
                all_ones = True
    if bits_since_sym > 7 or (bits_since_sym > 0 and not all_ones):
        raise ValueError(f"Invalid HPACK Huffman padding (bits={bits_since_sym})")
    return bytes(out)


def _encode_int(val: int, prefix_bits: int, first_mask: int) -> bytes:
    max_prefix = (1 << prefix_bits) - 1
    if val < max_prefix:
        return bytes([first_mask | val])
    out = bytearray([first_mask | max_prefix])
    val -= max_prefix
    while val >= 128:
        out.append((val & 0x7F) | 0x80)
        val >>= 7
    out.append(val)
    return bytes(out)


def _decode_int(buf: bytes, pos: int, prefix_bits: int) -> tuple[int, int]:
    max_prefix = (1 << prefix_bits) - 1
    val = buf[pos] & max_prefix
    pos += 1
    if val < max_prefix:
        return val, pos
    shift = 0
    while True:
        b = buf[pos]
        pos += 1
        val += (b & 0x7F) << shift
        if (b & 0x80) == 0:
            return val, pos
        shift += 7


def _encode_str_raw(s: str) -> bytes:
    raw = s.encode("latin-1")
    return _encode_int(len(raw), 7, 0x00) + raw


def _decode_str(buf: bytes, pos: int) -> tuple[str, int]:
    is_huff = (buf[pos] & 0x80) != 0
    length, pos = _decode_int(buf, pos, 7)
    end = pos + length
    if end > len(buf):
        raise ValueError("Truncated HPACK string")
    raw = buf[pos:end]
    if is_huff:
        raw = huffman_decode(raw)
    return raw.decode("latin-1"), end


def hpack_encode_request(headers: list[tuple[str, str]]) -> bytes:
    """Encode headers using static indexed entries or literal-without-indexing."""
    out = bytearray()
    for name, value in headers:
        lname = name.lower()
        exact = None
        name_only = None
        for idx in range(1, len(STATIC_TABLE)):
            sn, sv = STATIC_TABLE[idx]
            if sn == lname:
                if sv == value:
                    exact = idx
                    break
                if name_only is None:
                    name_only = idx
        if exact is not None:
            out.extend(_encode_int(exact, 7, 0x80))
        elif name_only is not None:
            out.extend(_encode_int(name_only, 4, 0x00))
            out.extend(_encode_str_raw(value))
        else:
            out.append(0x00)
            out.extend(_encode_str_raw(lname))
            out.extend(_encode_str_raw(value))
    return bytes(out)


class HPACKDecoder:
    def __init__(self, max_size: int = 4096) -> None:
        self.max_size = max_size
        self.dynamic: list[tuple[str, str]] = []
        self.current_size = 0

    def _entry_size(self, name: str, value: str) -> int:
        return len(name.encode("latin-1")) + len(value.encode("latin-1")) + 32

    def _evict(self) -> None:
        while self.current_size > self.max_size and self.dynamic:
            n, v = self.dynamic.pop()
            self.current_size -= self._entry_size(n, v)

    def _insert(self, name: str, value: str) -> None:
        sz = self._entry_size(name, value)
        if sz > self.max_size:
            self.dynamic.clear()
            self.current_size = 0
            return
        self.dynamic.insert(0, (name, value))
        self.current_size += sz
        self._evict()

    def _lookup(self, idx: int) -> tuple[str, str]:
        if idx == 0:
            raise ValueError("Invalid HPACK index 0")
        if idx < len(STATIC_TABLE):
            return STATIC_TABLE[idx]
        dyn_idx = idx - len(STATIC_TABLE)
        if dyn_idx >= len(self.dynamic):
            raise ValueError(f"HPACK index out of range: {idx}")
        return self.dynamic[dyn_idx]

    def decode(self, block: bytes) -> list[tuple[str, str]]:
        pos = 0
        out: list[tuple[str, str]] = []
        while pos < len(block):
            b = block[pos]
            if b & 0x80:
                idx, pos = _decode_int(block, pos, 7)
                out.append(self._lookup(idx))
            elif b & 0x40:
                idx, pos = _decode_int(block, pos, 6)
                if idx > 0:
                    name, _ = self._lookup(idx)
                else:
                    name, pos = _decode_str(block, pos)
                val, pos = _decode_str(block, pos)
                out.append((name, val))
                self._insert(name, val)
            elif b & 0x20:
                new_size, pos = _decode_int(block, pos, 5)
                self.max_size = new_size
                self._evict()
            else:
                idx, pos = _decode_int(block, pos, 4)
                if idx > 0:
                    name, _ = self._lookup(idx)
                else:
                    name, pos = _decode_str(block, pos)
                val, pos = _decode_str(block, pos)
                out.append((name, val))
        return out


@dataclass
class H2Response:
    stream_id: int
    status: int = 0
    headers: dict[str, str] = field(default_factory=dict)
    raw_headers: list[tuple[str, str]] = field(default_factory=list)
    body: bytearray = field(default_factory=bytearray)
    ended: bool = False
    reset_error: Optional[int] = None


class H2CClient:
    """Minimal RFC 9113 HTTP/2 cleartext (prior-knowledge) client."""

    def __init__(self, host: str, port: int, timeout: float = 10.0) -> None:
        self.host = host
        self.port = port
        self.timeout = timeout
        self.sock: Optional[socket.socket] = None
        self.next_stream_id = 1
        self.decoder = HPACKDecoder()
        self.goaways: list[tuple[int, int]] = []
        self.ping_acks: list[bytes] = []
        self.settings_acks = 0
        self.peer_settings: dict[int, int] = {}
        self.streams: dict[int, H2Response] = {}
        self._pending_header_sid: Optional[int] = None
        self._pending_header_buf = bytearray()
        self._pending_header_end_stream = False

    def __enter__(self) -> "H2CClient":
        self.connect()
        return self

    def __exit__(self, *args) -> None:
        self.close()

    def connect(self) -> None:
        self.sock = socket.create_connection((self.host, self.port), timeout=self.timeout)
        self.sock.settimeout(self.timeout)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.sock.sendall(CLIENT_PREFACE)
        # Empty client SETTINGS frame
        self.send_frame(FRAME_SETTINGS, 0, 0, b"")
        # Wait for server SETTINGS frame (and ack it) + server SETTINGS ACK
        got_peer_settings = False
        while not (got_peer_settings and self.settings_acks >= 1):
            ftype, flags, sid, payload = self.recv_raw_frame()
            if ftype == FRAME_SETTINGS and not (flags & FLAG_ACK):
                got_peer_settings = True
            self._handle_frame(ftype, flags, sid, payload)

    def close(self) -> None:
        if self.sock is not None:
            try:
                self.sock.close()
            except OSError:
                pass
            self.sock = None

    def send_frame(self, ftype: int, flags: int, stream_id: int, payload: bytes) -> None:
        assert self.sock is not None
        length = len(payload)
        header = struct.pack(">I", (length << 8) | ftype) + bytes([flags]) + struct.pack(">I", stream_id & 0x7FFFFFFF)
        self.sock.sendall(header + payload)

    def _recv_exact(self, n: int) -> bytes:
        assert self.sock is not None
        buf = bytearray()
        while len(buf) < n:
            chunk = self.sock.recv(n - len(buf))
            if not chunk:
                raise EOFError("Connection closed by peer")
            buf.extend(chunk)
        return bytes(buf)

    def recv_raw_frame(self) -> tuple[int, int, int, bytes]:
        hdr = self._recv_exact(9)
        length = (hdr[0] << 16) | (hdr[1] << 8) | hdr[2]
        ftype = hdr[3]
        flags = hdr[4]
        stream_id = struct.unpack(">I", hdr[5:9])[0] & 0x7FFFFFFF
        payload = self._recv_exact(length) if length > 0 else b""
        return ftype, flags, stream_id, payload

    def _handle_frame(self, ftype: int, flags: int, sid: int, payload: bytes) -> None:
        if ftype == FRAME_SETTINGS:
            if flags & FLAG_ACK:
                self.settings_acks += 1
            else:
                for off in range(0, len(payload), 6):
                    k, v = struct.unpack(">HI", payload[off:off + 6])
                    self.peer_settings[k] = v
                self.send_frame(FRAME_SETTINGS, FLAG_ACK, 0, b"")
        elif ftype == FRAME_PING:
            if flags & FLAG_ACK:
                self.ping_acks.append(payload)
            else:
                self.send_frame(FRAME_PING, FLAG_ACK, 0, payload)
        elif ftype == FRAME_GOAWAY:
            last_sid, err_code = struct.unpack(">II", payload[:8])
            last_sid &= 0x7FFFFFFF
            self.goaways.append((last_sid, err_code))
        elif ftype == FRAME_WINDOW_UPDATE:
            pass
        elif ftype == FRAME_RST_STREAM:
            err_code = struct.unpack(">I", payload[:4])[0]
            resp = self.streams.setdefault(sid, H2Response(stream_id=sid))
            resp.reset_error = err_code
            resp.ended = True
        elif ftype == FRAME_HEADERS:
            pos = 0
            end = len(payload)
            if flags & FLAG_PADDED:
                pad_len = payload[pos]
                pos += 1
                end -= pad_len
            if flags & FLAG_PRIORITY:
                pos += 5
            frag = payload[pos:end]
            if flags & FLAG_END_HEADERS:
                self._apply_headers(sid, frag, bool(flags & FLAG_END_STREAM))
            else:
                self._pending_header_sid = sid
                self._pending_header_buf = bytearray(frag)
                self._pending_header_end_stream = bool(flags & FLAG_END_STREAM)
        elif ftype == FRAME_CONTINUATION:
            assert self._pending_header_sid == sid
            self._pending_header_buf.extend(payload)
            if flags & FLAG_END_HEADERS:
                self._apply_headers(sid, bytes(self._pending_header_buf), self._pending_header_end_stream)
                self._pending_header_sid = None
                self._pending_header_buf.clear()
        elif ftype == FRAME_DATA:
            pos = 0
            end = len(payload)
            if flags & FLAG_PADDED:
                pad_len = payload[pos]
                pos += 1
                end -= pad_len
            data = payload[pos:end]
            resp = self.streams.setdefault(sid, H2Response(stream_id=sid))
            resp.body.extend(data)
            if data and not (flags & FLAG_END_STREAM):
                # Replenish flow-control windows while the stream remains open
                inc = struct.pack(">I", len(data))
                try:
                    self.send_frame(FRAME_WINDOW_UPDATE, 0, 0, inc)
                    self.send_frame(FRAME_WINDOW_UPDATE, 0, sid, inc)
                except OSError:
                    pass
            if flags & FLAG_END_STREAM:
                resp.ended = True

    def _apply_headers(self, sid: int, block: bytes, end_stream: bool) -> None:
        fields = self.decoder.decode(block)
        resp = self.streams.setdefault(sid, H2Response(stream_id=sid))
        resp.raw_headers.extend(fields)
        for k, v in fields:
            if k == ":status":
                resp.status = int(v)
            else:
                resp.headers[k] = v
        if end_stream:
            resp.ended = True

    def step(self) -> tuple[int, int, int, bytes]:
        ftype, flags, sid, payload = self.recv_raw_frame()
        self._handle_frame(ftype, flags, sid, payload)
        return ftype, flags, sid, payload

    def alloc_stream(self) -> int:
        sid = self.next_stream_id
        self.next_stream_id += 2
        self.streams[sid] = H2Response(stream_id=sid)
        return sid

    def send_request(
        self,
        method: str,
        path: str,
        body: bytes = b"",
        headers: Optional[list[tuple[str, str]]] = None,
        end_stream: bool = True,
        stream_id: Optional[int] = None,
    ) -> int:
        sid = stream_id if stream_id is not None else self.alloc_stream()
        req_headers: list[tuple[str, str]] = [
            (":method", method),
            (":scheme", "http"),
            (":authority", f"{self.host}:{self.port}"),
            (":path", path),
        ]
        if headers:
            req_headers.extend(headers)
        block = hpack_encode_request(req_headers)
        has_body = len(body) > 0
        hdr_flags = FLAG_END_HEADERS | (FLAG_END_STREAM if (end_stream and not has_body) else 0)
        self.send_frame(FRAME_HEADERS, hdr_flags, sid, block)
        if has_body:
            data_flags = FLAG_END_STREAM if end_stream else 0
            self.send_frame(FRAME_DATA, data_flags, sid, body)
        return sid

    def wait_stream(self, sid: int, timeout: float = 10.0) -> H2Response:
        deadline = time.monotonic() + timeout
        while not self.streams[sid].ended:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError(f"Timed out waiting for stream {sid}")
            assert self.sock is not None
            self.sock.settimeout(rem)
            self.step()
        return self.streams[sid]

    def ping_sync(self, opaque: bytes = b"E2EPING!", timeout: float = 5.0) -> None:
        assert len(opaque) == 8
        before = len(self.ping_acks)
        self.send_frame(FRAME_PING, 0, 0, opaque)
        deadline = time.monotonic() + timeout
        while len(self.ping_acks) == before or self.ping_acks[-1] != opaque:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError("Timed out waiting for PING ACK")
            assert self.sock is not None
            self.sock.settimeout(rem)
            self.step()

    def request(
        self,
        method: str,
        path: str,
        body: bytes = b"",
        headers: Optional[list[tuple[str, str]]] = None,
        timeout: float = 10.0,
    ) -> H2Response:
        sid = self.send_request(method, path, body=body, headers=headers, end_stream=True)
        return self.wait_stream(sid, timeout=timeout)


def h2_json_post(
    host: str,
    port: int,
    path: str,
    payload: dict,
    timeout: float = 10.0,
) -> H2Response:
    raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    with H2CClient(host, port, timeout=timeout) as cli:
        return cli.request(
            "POST",
            path,
            body=raw,
            headers=[
                ("content-type", "application/json"),
                ("content-length", str(len(raw))),
            ],
            timeout=timeout,
        )


def h2_get(host: str, port: int, path: str, method: str = "GET", timeout: float = 5.0) -> H2Response:
    with H2CClient(host, port, timeout=timeout) as cli:
        return cli.request(method, path, timeout=timeout)


class ComposeRunner:
    def __init__(self, engine: str, project: str, env: dict[str, str]) -> None:
        self.engine = engine
        self.project = project
        self.env = env

    def _run(
        self,
        args: list[str],
        check: bool = True,
        capture: bool = True,
        timeout: int = 120,
    ) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            args,
            cwd=str(SCRIPT_DIR),
            env=self.env,
            stdin=subprocess.DEVNULL,
            text=True,
            capture_output=capture,
            check=check,
            timeout=timeout,
        )

    def compose(
        self,
        *args: str,
        check: bool = True,
        capture: bool = True,
        timeout: int = 180,
    ) -> subprocess.CompletedProcess[str]:
        return self._run(
            [self.engine, "compose", "-p", self.project, "-f", str(COMPOSE_FILE), *args],
            check=check,
            capture=capture,
            timeout=timeout,
        )

    def engine_cmd(
        self,
        *args: str,
        check: bool = True,
        capture: bool = True,
        timeout: int = 60,
    ) -> subprocess.CompletedProcess[str]:
        return self._run([self.engine, *args], check=check, capture=capture, timeout=timeout)

    def container_id(self, service: str) -> str:
        res = self.engine_cmd(
            "ps", "-a", "-q",
            "--filter", f"label=com.docker.compose.project={self.project}",
            "--filter", f"label=com.docker.compose.service={service}",
        )
        lines = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
        assert lines, f"No container ID for service {service}"
        return lines[0]

    def inspect(self, cid: str, fmt: str) -> str:
        return self.engine_cmd("inspect", "--format", fmt, cid).stdout.strip()

    def psql(self, sql: str, pg_user: str, pg_db: str) -> str:
        pg_pw = self.env.get("PGPASSWORD", "")
        res = self.compose(
            "exec", "-T", "-e", f"PGPASSWORD={pg_pw}", "postgres",
            "psql", "-U", pg_user, "-d", pg_db, "-t", "-A", "-c", sql,
            timeout=30,
        )
        return res.stdout.strip()


def detect_engine(preferred: Optional[str]) -> str:
    if preferred:
        return preferred
    for cand in ("podman", "docker"):
        if shutil.which(cand):
            return cand
    raise RuntimeError("Neither podman nor docker found on PATH")


def ensure_binary(engine: str, rebuild: bool, env: dict[str, str]) -> None:
    if SERVER_BIN.exists() and not rebuild:
        return
    print(f"[build] Building e2e_app (linking http2_webserver) via localhost/spark-ada-env:latest ...")
    cmd = [
        engine, "run", "--rm",
        "-v", f"{REPO_ROOT}:/workspace",
        "localhost/spark-ada-env:latest",
        "bash", "-c",
        (
            "set -e; mkdir -p /tmp/ws/meta_e2e_testing; "
            "for d in app_auth http2 http2_router http2_webserver json_binder json_parser "
            "postgres_connection_pooler postgres_data_access "
            "postgres_wire_protocol_pg18_and_later rate_limiter; do "
            "mkdir -p /tmp/ws/$d; "
            "cp -a /workspace/$d/src /workspace/$d/*.gpr /workspace/$d/alire.toml /tmp/ws/$d/; "
            "done; "
            "mkdir -p /tmp/ws/meta_e2e_testing/e2e_app; "
            "cp -a /workspace/meta_e2e_testing/e2e_app/src "
            "/workspace/meta_e2e_testing/e2e_app/e2e_app.gpr "
            "/workspace/meta_e2e_testing/e2e_app/alire.toml /tmp/ws/meta_e2e_testing/e2e_app/; "
            "cd /tmp/ws/meta_e2e_testing/e2e_app && "
            "alr -n build -- -gnatwae -gnatyg -gnat2022 && "
            "mkdir -p /workspace/meta_e2e_testing/e2e_app/bin && "
            "cp -f bin/e2e_app /workspace/meta_e2e_testing/e2e_app/bin/e2e_app"
        ),
    ]
    subprocess.run(cmd, env=env, check=True)
    if not SERVER_BIN.exists():
        raise RuntimeError(f"Expected binary missing after build: {SERVER_BIN}")


def wait_for_h2(
    host: str,
    port: int,
    timeout: float = 30.0,
    per_try_timeout: float = 15.0,
) -> None:
    deadline = time.monotonic() + timeout
    last_err: Optional[Exception] = None
    while time.monotonic() < deadline:
        try:
            rem = max(0.5, min(per_try_timeout, deadline - time.monotonic()))
            resp = h2_get(host, port, "/healthz", timeout=rem)
            if resp.status == 200:
                return
        except Exception as exc:
            last_err = exc
        time.sleep(0.2)
    raise RuntimeError(f"Timed out waiting for h2c on {host}:{port}: {last_err}")


def wait_for_pg_healthy(runner: ComposeRunner, timeout: float = 45.0) -> str:
    pg_id = runner.container_id("postgres")
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        status = runner.inspect(pg_id, "{{.State.Health.Status}}")
        if status == "healthy":
            return pg_id
        time.sleep(0.25)
    logs = runner.compose("logs", "postgres", check=False).stdout
    raise RuntimeError(f"postgres container did not become healthy in {timeout}s:\n{logs}")


def wait_for_readyz(
    host: str,
    port: int,
    label: str,
    timeout: float = 30.0,
    per_try_timeout: float = 15.0,
) -> dict:
    deadline = time.monotonic() + timeout
    last_status = None
    last_body = ""
    while time.monotonic() < deadline:
        rem = max(0.5, min(per_try_timeout, deadline - time.monotonic()))
        try:
            resp = h2_get(host, port, "/readyz", timeout=rem)
        except Exception as exc:
            last_body = f"{type(exc).__name__}: {exc}"
            time.sleep(0.2)
            continue
        last_status = resp.status
        last_body = resp.body.decode("utf-8", errors="replace")
        if resp.status == 200:
            data = json.loads(last_body)
            if data.get("status") == "ready" and data.get("pool_ready") and data.get("backend_ready"):
                return data
        time.sleep(0.2)
    raise RuntimeError(f"[{label}] /readyz stayed {last_status}: {last_body}")


def assert_echo_cases(host: str, port: int, label: str, pg_db: str) -> None:
    # GET /api/db/ping
    ping = h2_get(host, port, "/api/db/ping")
    assert ping.status == 200, f"[{label}] /api/db/ping status={ping.status} body={ping.body!r}"
    ping_json = json.loads(ping.body.decode("utf-8"))
    assert ping_json == {"ok": 1, "database": pg_db}, f"[{label}] unexpected ping json: {ping_json}"

    # HEAD /api/db/ping
    hping = h2_get(host, port, "/api/db/ping", method="HEAD")
    assert hping.status == 200, f"[{label}] HEAD /api/db/ping status={hping.status}"
    assert len(hping.body) == 0, f"[{label}] HEAD /api/db/ping returned non-empty body"
    assert int(hping.headers.get("content-length", "0")) > 0, f"[{label}] HEAD missing content-length"

    # Parameterized Extended Queries over SCRAM-SHA-256
    test_messages = [
        "hello-postgres-19",
        "'; DROP TABLE users; -- $$ \\' \"",
        "Ada2022 SPARK Gold — PG19 🚀",
        "",
    ]
    for msg in test_messages:
        resp = h2_json_post(host, port, "/api/db/echo", {"message": msg})
        assert resp.status == 200, f"[{label}] echo {msg!r} status={resp.status} body={resp.body!r}"
        data = json.loads(resp.body.decode("utf-8"))
        assert data == {"echoed": msg}, f"[{label}] echo mismatch: got {data!r}, want {msg!r}"

    # Negative sanity checks + pool health check after errors
    with H2CClient(host, port) as cli:
        no_ct = cli.request("POST", "/api/db/echo", body=b'{"message":"x"}')
        assert no_ct.status == 415, f"[{label}] expected 415 without content-type, got {no_ct.status}"
        bad_json = cli.request(
            "POST",
            "/api/db/echo",
            body=b"{not-json",
            headers=[("content-type", "application/json"), ("content-length", "9")],
        )
        assert bad_json.status == 400, f"[{label}] expected 400 for malformed JSON, got {bad_json.status}"

    after = h2_json_post(host, port, "/api/db/echo", {"message": "post-error-ok"})
    assert after.status == 200 and json.loads(after.body.decode("utf-8")) == {"echoed": "post-error-ok"}
    print(f"  [PASS] {label}: /api/db/ping (GET/HEAD), 4 parameterized echo cases, 415/400 negative checks")


def assert_multi_conn_contention(host: str, port: int, count: int, prefix: str) -> None:
    barrier = threading.Barrier(count)
    errors: list[str] = []
    results: dict[int, dict] = {}
    lock = threading.Lock()

    def worker(idx: int) -> None:
        expected = f"{prefix}-{idx:02d}-" + ("x" * ((idx % 5) * 17))
        raw = json.dumps({"message": expected}).encode("utf-8")
        try:
            with H2CClient(host, port, timeout=15.0) as cli:
                barrier.wait(timeout=10.0)
                resp = cli.request(
                    "POST",
                    "/api/db/echo",
                    body=raw,
                    headers=[
                        ("content-type", "application/json"),
                        ("content-length", str(len(raw))),
                    ],
                    timeout=15.0,
                )
            if resp.status != 200:
                with lock:
                    errors.append(f"worker {idx}: status={resp.status} body={resp.body!r}")
                return
            data = json.loads(resp.body.decode("utf-8"))
            if data != {"echoed": expected}:
                with lock:
                    errors.append(f"worker {idx}: crosstalk got={data!r} want={expected!r}")
                return
            with lock:
                results[idx] = data
        except Exception as exc:
            with lock:
                errors.append(f"worker {idx}: {type(exc).__name__}: {exc}")

    threads = [threading.Thread(target=worker, args=(i,)) for i in range(count)]
    for t in threads:
        t.start()
    for t in threads:
        t.join(timeout=20.0)

    assert not errors, f"[{prefix}] contention errors: {errors}"
    assert len(results) == count, f"[{prefix}] expected {count} results, got {len(results)}"
    print(f"  [PASS] {prefix}: {count}/{count} concurrent connections queued & returned exact payloads")


def assert_multiplexed_stream_contention(host: str, port: int, count: int, prefix: str) -> None:
    expected_by_sid: dict[int, str] = {}
    with H2CClient(host, port, timeout=15.0) as cli:
        max_streams = cli.peer_settings.get(3, count)
        assert count <= max_streams, (
            f"[{prefix}] Requested {count} streams exceeds server SETTINGS_MAX_CONCURRENT_STREAMS={max_streams}"
        )
        for i in range(count):
            msg = f"{prefix}-stream-{i:02d}-payload-{i * 97}"
            raw = json.dumps({"message": msg}).encode("utf-8")
            sid = cli.send_request(
                "POST",
                "/api/db/echo",
                body=raw,
                headers=[
                    ("content-type", "application/json"),
                    ("content-length", str(len(raw))),
                ],
                end_stream=True,
            )
            expected_by_sid[sid] = msg

        for sid, expected in expected_by_sid.items():
            resp = cli.wait_stream(sid, timeout=15.0)
            assert resp.status == 200, f"[{prefix}] stream {sid}: status={resp.status} body={resp.body!r}"
            data = json.loads(resp.body.decode("utf-8"))
            assert data == {"echoed": expected}, f"[{prefix}] stream {sid}: got {data!r}, want {expected!r}"
    print(f"  [PASS] {prefix}: {count}/{count} multiplexed HTTP/2 streams returned exact payloads")


def verify_sigterm_drain(
    runner: ComposeRunner,
    host: str,
    port: int,
    service: str,
    label: str,
) -> None:
    cid = runner.container_id(service)
    expected_msg = f"graceful-drain-{label}-pg19"
    part1 = b'{"message":"graceful-drain-'
    part2 = f'{label}-pg19"}}'.encode("utf-8")
    total_len = len(part1) + len(part2)

    with H2CClient(host, port, timeout=10.0) as cli:
        # Step 1-2: Open stream 1 with partial JSON body (keeps stream in-flight)
        sid1 = cli.send_request(
            "POST",
            "/api/db/echo",
            body=b"",
            headers=[
                ("content-type", "application/json"),
                ("content-length", str(total_len)),
            ],
            end_stream=False,
        )
        cli.send_frame(FRAME_DATA, 0, sid1, part1)

        # Step 3: PING/ACK barrier guarantees stream 1 reached the server event loop
        cli.ping_sync(b"DRAIN001")

        # Step 4: Send SIGTERM
        runner.engine_cmd("kill", "--signal=SIGTERM", cid)

        # Step 5: Assert Phase-1 GOAWAY(last_stream_id=0x7fffffff, error_code=NO_ERROR)
        deadline = time.monotonic() + 5.0
        while not cli.goaways:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError(f"[{label}] Did not receive Phase-1 GOAWAY after SIGTERM")
            assert cli.sock is not None
            cli.sock.settimeout(rem)
            cli.step()
        last_sid, err_code = cli.goaways[0]
        assert last_sid == MAX_STREAM_ID and err_code == 0, (
            f"[{label}] Unexpected Phase-1 GOAWAY: last_stream_id={last_sid}, error_code={err_code}"
        )

        # Step 6: New TCP/h2c connections must be rejected after SIGTERM closes the listener
        new_conn_rejected = False
        try:
            with H2CClient(host, port, timeout=1.5) as probe:
                probe.request("GET", "/healthz", timeout=1.5)
        except (ConnectionRefusedError, ConnectionResetError, EOFError, TimeoutError, OSError):
            new_conn_rejected = True
        assert new_conn_rejected, f"[{label}] New h2c connection unexpectedly succeeded after SIGTERM"

        # Step 7: /readyz on EXISTING connection must flip to 503 with shutting_down=true
        sid_ready = cli.send_request("GET", "/readyz", end_stream=True)
        r_ready = cli.wait_stream(sid_ready, timeout=5.0)
        assert r_ready.status == 503, f"[{label}] /readyz after SIGTERM status={r_ready.status}"
        ready_json = json.loads(r_ready.body.decode("utf-8"))
        assert ready_json.get("status") == "not_ready" and ready_json.get("shutting_down") is True, (
            f"[{label}] Unexpected /readyz body after SIGTERM: {ready_json}"
        )

        # Step 8-9: Finish in-flight stream 1; must complete 200 against live PG 19
        cli.send_frame(FRAME_DATA, FLAG_END_STREAM, sid1, part2)
        r1 = cli.wait_stream(sid1, timeout=8.0)
        assert r1.status == 200, f"[{label}] In-flight stream 1 failed: status={r1.status} body={r1.body!r}"
        r1_json = json.loads(r1.body.decode("utf-8"))
        assert r1_json == {"echoed": expected_msg}, f"[{label}] In-flight payload mismatch: {r1_json}"

        # Step 10: Drain remaining frames (accepting Phase-2 GOAWAY and/or EOF)
        drain_deadline = time.monotonic() + 3.0
        while time.monotonic() < drain_deadline:
            try:
                assert cli.sock is not None
                cli.sock.settimeout(0.5)
                cli.step()
            except (EOFError, ConnectionResetError, BrokenPipeError, TimeoutError, OSError):
                break

    # Step 11: Verify container exited cleanly with exit code 0
    exit_deadline = time.monotonic() + 10.0
    state_str = ""
    while time.monotonic() < exit_deadline:
        state_str = runner.inspect(cid, "{{.State.Status}} {{.State.ExitCode}}")
        parts = state_str.split()
        if parts and parts[0] == "exited":
            exit_code = int(parts[1])
            assert exit_code == 0, f"[{label}] Container exited with non-zero code {exit_code}"
            goaway_note = f"goaways={cli.goaways}"
            print(
                f"  [PASS] {label}: SIGTERM drain (Phase-1 GOAWAY, new conn rejected, "
                f"/readyz=503, in-flight echo=200, exit=0, {goaway_note})"
            )
            return
        time.sleep(0.2)
    raise RuntimeError(f"[{label}] Container did not exit cleanly within 10s (last state: {state_str!r})")


def run_suite(args: argparse.Namespace) -> None:
    env = os.environ.copy()
    env.setdefault("PGUSER", "spark_test")
    env.setdefault("PGPASSWORD", "spark_test_scram_pw")
    env.setdefault("PGDATABASE", "ada4microservices_e2e")
    env.setdefault("PG_POOL_SIZE", "1")
    env.setdefault("HTTP2_TCP_PORT", str(args.tcp_port))
    env.setdefault("HTTP2_UNIX_PORT", str(args.unix_port))

    pg_user = env["PGUSER"]
    pg_db = env["PGDATABASE"]
    tcp_port = int(env["HTTP2_TCP_PORT"])
    unix_port = int(env["HTTP2_UNIX_PORT"])
    host = "127.0.0.1"

    engine = detect_engine(args.engine)
    ensure_binary(engine, args.rebuild_binary, env)
    runner = ComposeRunner(engine, args.project, env)

    print(f"[setup] engine={engine} project={args.project} tcp={host}:{tcp_port} unix={host}:{unix_port}")
    runner.compose("down", "-v", "--remove-orphans", check=False)

    try:
        # Phase 1: Start webservers BEFORE postgres to verify /healthz=200 & /readyz 503->200 transition
        print("[Phase 1] Readiness lifecycle (/healthz=200, /readyz 503 -> 200 on postgres:19 healthy)")
        runner.compose("up", "-d", "--build", "--no-deps", "http2_webserver", "http2_webserver_unix")
        wait_for_h2(host, tcp_port)
        wait_for_h2(host, unix_port)

        for label, port in (("tcp", tcp_port), ("unix", unix_port)):
            with H2CClient(host, port, timeout=15.0) as cli:
                hz = cli.request("GET", "/healthz", timeout=15.0)
                assert hz.status == 200, f"[{label}] /healthz expected 200, got {hz.status}"
                assert json.loads(hz.body.decode("utf-8")) == {"status": "alive"}
                rz = cli.request("GET", "/readyz", timeout=15.0)
                assert rz.status == 503, f"[{label}] /readyz before PG expected 503, got {rz.status}"
                rz_json = json.loads(rz.body.decode("utf-8"))
                assert rz_json["status"] == "not_ready"
                assert rz_json["pool_ready"] is False
                assert rz_json["backend_ready"] is False
                assert rz_json["shutting_down"] is False
        print("  [PASS] Both TCP and Unix servers report /healthz=200 and /readyz=503 before PG 19 starts")

        runner.compose("up", "-d", "postgres")
        wait_for_pg_healthy(runner)
        tcp_ready = wait_for_readyz(host, tcp_port, "tcp")
        unix_ready = wait_for_readyz(host, unix_port, "unix")
        assert tcp_ready["available_pool_slots"] == 1, f"unexpected tcp readyz: {tcp_ready}"
        assert unix_ready["available_pool_slots"] == 1, f"unexpected unix readyz: {unix_ready}"
        print("  [PASS] Both TCP and Unix servers transitioned /readyz -> 200 with available_pool_slots=1")

        pg_ver = runner.psql("SELECT version();", pg_user, pg_db)
        assert "PostgreSQL 19" in pg_ver, f"Expected PostgreSQL 19, got: {pg_ver}"
        hba = runner.psql(
            "SELECT type || ':' || auth_method FROM pg_hba_file_rules ORDER BY line_number;",
            pg_user,
            pg_db,
        )
        assert "scram-sha-256" in hba, f"SCRAM-SHA-256 not active in pg_hba_file_rules:\n{hba}"
        activity = runner.psql(
            "SELECT coalesce(host(client_addr), 'unix') || ':' || state "
            "FROM pg_stat_activity WHERE application_name = 'ada4microservices' ORDER BY 1;",
            pg_user,
            pg_db,
        )
        act_lines = [ln for ln in activity.splitlines() if ln.strip()]
        assert len(act_lines) == 2, f"Expected 2 ada4microservices backends (1 TCP + 1 Unix), got: {act_lines}"
        print(f"  [PASS] Server version: {pg_ver}")
        print(f"  [PASS] pg_stat_activity: {act_lines}")
        print(f"  [PASS] pg_hba_file_rules auth: {hba.splitlines()}")

        # Phase 2: Real Extended Queries over SCRAM-SHA-256 (TCP + Unix socket)
        print("[Phase 2] Parameterized Extended Queries over SCRAM-SHA-256")
        assert_echo_cases(host, tcp_port, "tcp", pg_db)
        assert_echo_cases(host, unix_port, "unix", pg_db)

        # Phase 3: Transaction-mode pooling contention (PG_POOL_SIZE=1)
        print("[Phase 3] pg_pooler transaction-mode pooling under PG_POOL_SIZE=1 contention")
        assert_multi_conn_contention(host, tcp_port, count=12, prefix="tcp-conn")
        assert_multiplexed_stream_contention(host, tcp_port, count=8, prefix="tcp-mux")
        assert_multi_conn_contention(host, unix_port, count=8, prefix="unix-conn")

        for label, port in (("tcp", tcp_port), ("unix", unix_port)):
            rz = h2_get(host, port, "/readyz")
            assert rz.status == 200
            rz_json = json.loads(rz.body.decode("utf-8"))
            assert rz_json["available_pool_slots"] == 1, (
                f"[{label}] Pool slot not released after contention: {rz_json}"
            )
        act_after = [
            ln for ln in runner.psql(
                "SELECT coalesce(host(client_addr), 'unix') || ':' || state "
                "FROM pg_stat_activity WHERE application_name = 'ada4microservices' ORDER BY 1;",
                pg_user,
                pg_db,
            ).splitlines()
            if ln.strip()
        ]
        assert len(act_after) == 2, f"Expected exactly 2 backends after contention, got {act_after}"
        print(f"  [PASS] Post-contention pool intact: available_pool_slots=1 on both, backends={act_after}")

        # Phase 4: Clean SIGTERM graceful drain against live PG 19
        print("[Phase 4] Clean SIGTERM graceful drain against live PostgreSQL 19")
        verify_sigterm_drain(runner, host, tcp_port, "http2_webserver", "tcp")
        verify_sigterm_drain(runner, host, unix_port, "http2_webserver_unix", "unix")

        pg_logs = runner.compose("logs", "postgres", check=False).stdout
        init_marker = "PostgreSQL init process complete; ready for start up."
        runtime_logs = pg_logs.split(init_marker, 1)[-1] if init_marker in pg_logs else pg_logs
        unexpected_fatals = [
            ln for ln in runtime_logs.splitlines()
            if "FATAL:" in ln and "the database system is starting up" not in ln
        ]
        assert not unexpected_fatals, (
            "Unexpected FATAL in postgres logs:\n" + "\n".join(unexpected_fatals)
        )
        scram_auth_lines = [
            ln for ln in runtime_logs.splitlines()
            if "connection authenticated:" in ln and "method=scram-sha-256" in ln
        ]
        app_auth_lines = [
            ln for ln in runtime_logs.splitlines()
            if "connection authorized:" in ln and "application_name=ada4microservices" in ln
        ]
        assert len(scram_auth_lines) >= 2, (
            f"Expected SCRAM-SHA-256 auth lines in postgres logs, got: {scram_auth_lines}"
        )
        assert len(app_auth_lines) >= 2, (
            f"Expected >=2 authorized ada4microservices connections in postgres logs, got: {app_auth_lines}"
        )
        print(
            f"  [PASS] PostgreSQL 19 logs clean (no unexpected FATALs; "
            f"{len(scram_auth_lines)} scram-sha-256 auths, {len(app_auth_lines)} ada4microservices connections)"
        )
        print("ALL PG 19 E2E CHECKS PASSED")
    finally:
        if not args.keep_up:
            print("[Phase 5] Tearing down Compose stack (down -v --remove-orphans)")
            down = runner.compose("down", "-v", "--remove-orphans", check=False)
            if down.returncode != 0:
                print(f"[WARN] compose down returned {down.returncode}: {down.stderr}", file=sys.stderr)
            else:
                print("  [PASS] Teardown complete")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", choices=("podman", "docker"), default=None)
    parser.add_argument("--project", default=DEFAULT_PROJECT)
    parser.add_argument("--tcp-port", type=int, default=18080)
    parser.add_argument("--unix-port", type=int, default=18081)
    parser.add_argument("--rebuild-binary", action="store_true")
    parser.add_argument("--keep-up", action="store_true")
    args = parser.parse_args()
    run_suite(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
