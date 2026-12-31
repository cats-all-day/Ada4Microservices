#!/usr/bin/env python3
"""Minimal stdlib-only HTTP/2 (h2c) verifier for Roadmap v5 unit tests:
  1) Streaming multi-chunk DATA responses > 16 KB & > 65,535-byte default
     flow-control window, respecting WINDOW_UPDATE frames.
  2) HEAD on a streaming route returns 200 with 0 body bytes.
  3) W3C traceparent propagation (valid -> same trace-id/flags + fresh span-id;
     invalid / missing -> freshly minted valid root trace).
"""

import re
import socket
import struct
import sys

CLIENT_PREFACE = b"PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
FRAME_DATA = 0x0
FRAME_HEADERS = 0x1
FRAME_SETTINGS = 0x4
FRAME_PING = 0x6
FRAME_WINDOW_UPDATE = 0x8

FLAG_END_STREAM = 0x1
FLAG_ACK = 0x1
FLAG_END_HEADERS = 0x4

TP_RE = re.compile(r"^00-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})$")


def encode_hpack_literal_no_index(name: str, value: str) -> bytes:
    nb = name.encode("ascii")
    vb = value.encode("ascii")
    assert len(nb) < 127 and len(vb) < 127
    return bytes([0x00, len(nb)]) + nb + bytes([len(vb)]) + vb


def send_frame(sock: socket.socket, ftype: int, flags: int, sid: int, payload: bytes) -> None:
    hdr = struct.pack(">I", len(payload))[1:] + bytes([ftype, flags]) + struct.pack(">I", sid & 0x7FFFFFFF)
    sock.sendall(hdr + payload)


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise RuntimeError(f"EOF after {len(buf)}/{n} bytes")
        buf.extend(chunk)
    return bytes(buf)


def recv_frame(sock: socket.socket) -> tuple[int, int, int, bytes]:
    hdr = recv_exact(sock, 9)
    length = (hdr[0] << 16) | (hdr[1] << 8) | hdr[2]
    ftype = hdr[3]
    flags = hdr[4]
    sid = struct.unpack(">I", hdr[5:9])[0] & 0x7FFFFFFF
    payload = recv_exact(sock, length) if length > 0 else b""
    return ftype, flags, sid, payload


def open_h2c(port: int) -> socket.socket:
    sock = socket.create_connection(("127.0.0.1", port), timeout=5.0)
    sock.sendall(CLIENT_PREFACE)
    send_frame(sock, FRAME_SETTINGS, 0, 0, b"")
    # Drain initial server SETTINGS and ACK it.
    ftype, flags, sid, _ = recv_frame(sock)
    assert ftype == FRAME_SETTINGS and not (flags & FLAG_ACK) and sid == 0
    send_frame(sock, FRAME_SETTINGS, FLAG_ACK, 0, b"")
    return sock


def h2c_request(
    sock: socket.socket,
    sid: int,
    method: str,
    path: str,
    extra_headers: list[tuple[str, str]] | None = None,
) -> tuple[bytes, int]:
    block = bytearray()
    block.extend(encode_hpack_literal_no_index(":method", method))
    block.extend(encode_hpack_literal_no_index(":scheme", "http"))
    block.extend(encode_hpack_literal_no_index(":path", path))
    block.extend(encode_hpack_literal_no_index(":authority", "127.0.0.1"))
    for k, v in (extra_headers or []):
        block.extend(encode_hpack_literal_no_index(k, v))

    send_frame(sock, FRAME_HEADERS, FLAG_END_STREAM | FLAG_END_HEADERS, sid, bytes(block))

    body = bytearray()
    data_frames = 0
    got_headers = False
    while True:
        ftype, flags, rsid, payload = recv_frame(sock)
        if ftype == FRAME_SETTINGS and not (flags & FLAG_ACK):
            send_frame(sock, FRAME_SETTINGS, FLAG_ACK, 0, b"")
            continue
        if ftype == FRAME_PING and not (flags & FLAG_ACK):
            send_frame(sock, FRAME_PING, FLAG_ACK, 0, payload)
            continue
        if rsid != sid:
            continue
        if ftype == FRAME_HEADERS:
            got_headers = True
            if flags & FLAG_END_STREAM:
                break
        elif ftype == FRAME_DATA:
            data_frames += 1
            body.extend(payload)
            if len(payload) > 0:
                inc = struct.pack(">I", len(payload))
                send_frame(sock, FRAME_WINDOW_UPDATE, 0, 0, inc)
                send_frame(sock, FRAME_WINDOW_UPDATE, 0, sid, inc)
            if flags & FLAG_END_STREAM:
                break

    assert got_headers, "missing response HEADERS"
    return bytes(body), data_frames


def main() -> int:
    port = int(sys.argv[1])
    expected_len = 131072

    # 1) Streaming 128 KB response across >= 8 sequential DATA frames + WINDOW_UPDATE
    sock = open_h2c(port)
    try:
        body, data_frames = h2c_request(sock, 1, "GET", "/stream")
        assert len(body) == expected_len, f"expected {expected_len}, got {len(body)}"
        assert data_frames >= 8, f"expected >= 8 DATA frames, got {data_frames}"
        expected = bytes(i % 251 for i in range(expected_len))
        assert body == expected, "streamed payload byte mismatch"

        # 2) HEAD /stream returns 0 body bytes
        h_body, h_frames = h2c_request(sock, 3, "HEAD", "/stream")
        assert len(h_body) == 0 and h_frames == 0, f"HEAD returned {len(h_body)} bytes / {h_frames} frames"

        # 3) Valid inbound traceparent propagates trace-id & flags with fresh span-id
        in_trace = "4bf92f3577b34da6a3ce929d0e0e4736"
        in_span = "00f067aa0ba902b7"
        in_tp = f"00-{in_trace}-{in_span}-01"
        tp_body, _ = h2c_request(sock, 5, "GET", "/trace-echo", [("traceparent", in_tp)])
        tp_str = tp_body.decode("ascii")
        m = TP_RE.match(tp_str)
        assert m is not None, f"invalid propagated traceparent: {tp_str!r}"
        assert m.group(1) == in_trace, f"trace-id not preserved: {tp_str!r}"
        assert m.group(2) != in_span, f"span-id was not rotated: {tp_str!r}"
        assert m.group(2) != "0000000000000000", "all-zero span-id"
        assert m.group(3) == "01", f"trace-flags not preserved: {tp_str!r}"

        # 4) Invalid inbound traceparent (version ff) -> ignored, fresh root trace minted
        bad_tp = f"ff-{in_trace}-{in_span}-01"
        tp_bad_body, _ = h2c_request(sock, 7, "GET", "/trace-echo", [("traceparent", bad_tp)])
        tp_bad_str = tp_bad_body.decode("ascii")
        m2 = TP_RE.match(tp_bad_str)
        assert m2 is not None, f"invalid minted root traceparent: {tp_bad_str!r}"
        assert m2.group(1) != in_trace, "invalid inbound trace-id must not be reused"
        assert m2.group(1) != "0" * 32 and m2.group(2) != "0" * 16

        # 5) Missing inbound traceparent -> fresh root trace minted
        tp_none_body, _ = h2c_request(sock, 9, "GET", "/trace-echo")
        tp_none_str = tp_none_body.decode("ascii")
        m3 = TP_RE.match(tp_none_str)
        assert m3 is not None, f"invalid root traceparent on missing header: {tp_none_str!r}"
        assert m3.group(1) != "0" * 32 and m3.group(2) != "0" * 16
    finally:
        sock.close()

    return 0


if __name__ == "__main__":
    sys.exit(main())
