#!/usr/bin/env python3
"""Minimal stdlib-only HTTP/2 (h2c) verifier for Roadmap v6 unit tests:
  1) W3C tracestate pass-through when traceparent is valid.
  2) W3C tracestate discarded when traceparent is missing or invalid.
  3) Overall per-stream request deadline -> 504 Gateway Timeout well before
     downstream step's 5000 ms timeout.
  4) Uniform-slot multi-chunk inbound DATA streaming (> 16 KiB) via
     On_Request_Chunk preserving Stream_Context into On_Request.
"""

import re
import socket
import struct
import sys
import time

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


def send_frame(
    sock: socket.socket, ftype: int, flags: int, sid: int, payload: bytes
) -> None:
    hdr = (
        struct.pack(">I", len(payload))[1:]
        + bytes([ftype, flags])
        + struct.pack(">I", sid & 0x7FFFFFFF)
    )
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
    body_chunks: list[bytes] | None = None,
) -> tuple[bytes, bytes]:
    block = bytearray()
    block.extend(encode_hpack_literal_no_index(":method", method))
    block.extend(encode_hpack_literal_no_index(":scheme", "http"))
    block.extend(encode_hpack_literal_no_index(":path", path))
    block.extend(encode_hpack_literal_no_index(":authority", "127.0.0.1"))
    for k, v in (extra_headers or []):
        block.extend(encode_hpack_literal_no_index(k, v))

    has_body = body_chunks is not None and len(body_chunks) > 0
    hdr_flags = FLAG_END_HEADERS | (0 if has_body else FLAG_END_STREAM)
    send_frame(sock, FRAME_HEADERS, hdr_flags, sid, bytes(block))

    if has_body:
        assert body_chunks is not None
        for idx, ch in enumerate(body_chunks):
            fl = FLAG_END_STREAM if idx == len(body_chunks) - 1 else 0
            send_frame(sock, FRAME_DATA, fl, sid, ch)

    hdr_raw = bytearray()
    body = bytearray()
    got_headers = False
    while True:
        ftype, flags, rsid, payload = recv_frame(sock)
        if ftype == FRAME_SETTINGS and not (flags & FLAG_ACK):
            send_frame(sock, FRAME_SETTINGS, FLAG_ACK, 0, b"")
            continue
        if ftype == FRAME_PING and not (flags & FLAG_ACK):
            send_frame(sock, FRAME_PING, FLAG_ACK, 0, payload)
            continue
        if ftype == FRAME_WINDOW_UPDATE:
            continue
        if rsid != sid:
            continue
        if ftype == FRAME_HEADERS:
            got_headers = True
            hdr_raw.extend(payload)
            if flags & FLAG_END_STREAM:
                break
        elif ftype == FRAME_DATA:
            body.extend(payload)
            if len(payload) > 0:
                inc = struct.pack(">I", len(payload))
                send_frame(sock, FRAME_WINDOW_UPDATE, 0, 0, inc)
                send_frame(sock, FRAME_WINDOW_UPDATE, 0, sid, inc)
            if flags & FLAG_END_STREAM:
                break

    assert got_headers, "missing response HEADERS"
    return bytes(hdr_raw), bytes(body)


def main() -> int:
    port = int(sys.argv[1])
    sock = open_h2c(port)
    try:
        in_trace = "4bf92f3577b34da6a3ce929d0e0e4736"
        in_span = "00f067aa0ba902b7"
        in_tp = f"00-{in_trace}-{in_span}-01"
        in_ts = "vendor1=abc,vendor2=def"

        # 1) Valid traceparent + tracestate -> both propagated
        _, b1 = h2c_request(
            sock,
            1,
            "GET",
            "/trace-full",
            [("tracestate", in_ts), ("traceparent", in_tp)],
        )
        tp1, ts1 = b1.decode("ascii").split("|", 1)
        m1 = TP_RE.match(tp1)
        assert m1 is not None and m1.group(1) == in_trace and m1.group(2) != in_span
        assert ts1 == in_ts, f"expected tracestate {in_ts!r}, got {ts1!r}"

        # 2) Missing traceparent + tracestate -> tracestate discarded
        _, b2 = h2c_request(
            sock,
            3,
            "GET",
            "/trace-full",
            [("tracestate", in_ts)],
        )
        tp2, ts2 = b2.decode("ascii").split("|", 1)
        m2 = TP_RE.match(tp2)
        assert m2 is not None and m2.group(1) != in_trace
        assert ts2 == "none", f"expected discarded tracestate, got {ts2!r}"

        # 3) Invalid traceparent + tracestate -> tracestate discarded
        bad_tp = f"ff-{in_trace}-{in_span}-01"
        _, b3 = h2c_request(
            sock,
            5,
            "GET",
            "/trace-full",
            [("traceparent", bad_tp), ("tracestate", in_ts)],
        )
        tp3, ts3 = b3.decode("ascii").split("|", 1)
        m3 = TP_RE.match(tp3)
        assert m3 is not None and m3.group(1) != in_trace
        assert ts3 == "none", f"expected discarded tracestate on bad tp, got {ts3!r}"

        # 4) Uniform-slot multi-chunk inbound DATA streaming (40,000 bytes > 16,384)
        total_upload = 40000
        payload = bytes((i % 251) for i in range(total_upload))
        chunks = [payload[i : i + 10000] for i in range(0, total_upload, 10000)]
        expected_sum = sum(payload) % 1000000007
        _, b4 = h2c_request(
            sock, 7, "POST", "/upload-stream", body_chunks=chunks
        )
        s4 = b4.decode("ascii")
        expected_s4 = f"bytes={total_upload},sum={expected_sum}"
        assert s4 == expected_s4, f"upload mismatch: got {s4!r}, expected {expected_s4!r}"

        # 5) Per-route opt-in: non-streaming route receives buffered Request_Body
        #    even when On_Request_Chunk is registered on the server
        json_body = b'{"hello":"world"}'
        _, b_buf = h2c_request(
            sock, 9, "POST", "/json-buffered", body_chunks=[json_body]
        )
        assert b_buf == b"buffered=" + json_body, (
            f"non-streaming route body mismatch: got {b_buf!r}"
        )

        # 6) Overall per-stream request deadline -> 504 Gateway Timeout
        t0 = time.monotonic()
        _, b5 = h2c_request(sock, 11, "GET", "/stall-deadline")
        elapsed = time.monotonic() - t0
        s5 = b5.decode("ascii")
        assert "request_timeout" in s5, f"expected request_timeout 504 body, got {s5!r}"
        assert elapsed < 1.5, f"deadline took too long: {elapsed:.2f}s"
    finally:
        sock.close()

    return 0


if __name__ == "__main__":
    sys.exit(main())
