#!/usr/bin/env python3
"""Minimal RFC 1035 UDP mock DNS server for http2_webserver unit tests.

Modes (argv[2]):
  servfail     - Always reply with RCODE=2 (SERVFAIL)
  normal       - Reply to configured A / AAAA records:
                   api.svc.local       -> A 127.0.0.1 (AAAA empty NOERROR)
                   dual.test           -> AAAA ::1, A 127.0.0.1
                   pgdb.db.local       -> A 127.0.0.1 (AAAA empty NOERROR)
                   everything else     -> NXDOMAIN (RCODE=3)
"""

import socket
import struct
import sys


def decode_qname(data: bytes, offset: int) -> tuple[str, int]:
    labels = []
    while offset < len(data):
        length = data[offset]
        offset += 1
        if length == 0:
            break
        labels.append(data[offset : offset + length].decode("ascii", errors="replace"))
        offset += length
    return ".".join(labels).lower(), offset


def build_response(req: bytes, mode: str) -> bytes:
    if len(req) < 12:
        return b""
    txid, flags, qdcount = struct.unpack("!HHH", req[:6])
    rd = flags & 0x0100
    if qdcount < 1:
        return b""
    qname, pos = decode_qname(req, 12)
    if pos + 4 > len(req):
        return b""
    qtype, qclass = struct.unpack("!HH", req[pos : pos + 4])
    question = req[12 : pos + 4]

    if mode == "servfail":
        hdr = struct.pack("!HHHHHH", txid, 0x8080 | rd | 2, 1, 0, 0, 0)
        return hdr + question

    a_map = {
        "api.svc.local": socket.inet_aton("127.0.0.1"),
        "dual.test": socket.inet_aton("127.0.0.1"),
        "pgdb.db.local": socket.inet_aton("127.0.0.1"),
    }
    aaaa_map = {
        "dual.test": socket.inet_pton(socket.AF_INET6, "::1"),
    }

    if qname not in a_map and qname not in aaaa_map:
        # NXDOMAIN (RCODE=3)
        hdr = struct.pack("!HHHHHH", txid, 0x8080 | rd | 3, 1, 0, 0, 0)
        return hdr + question

    answers = b""
    ancount = 0
    if qtype == 1 and qname in a_map:
        rdata = a_map[qname]
        answers += struct.pack("!HHHIH", 0xC00C, 1, 1, 30, len(rdata)) + rdata
        ancount = 1
    elif qtype == 28 and qname in aaaa_map:
        rdata = aaaa_map[qname]
        answers += struct.pack("!HHHIH", 0xC00C, 28, 1, 30, len(rdata)) + rdata
        ancount = 1

    hdr = struct.pack("!HHHHHH", txid, 0x8080 | rd, 1, ancount, 0, 0)
    return hdr + question + answers


def main() -> None:
    port = int(sys.argv[1])
    mode = sys.argv[2] if len(sys.argv) > 2 else "normal"
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", port))
    while True:
        data, addr = sock.recvfrom(512)
        resp = build_response(data, mode)
        if resp:
            sock.sendto(resp, addr)


if __name__ == "__main__":
    main()
