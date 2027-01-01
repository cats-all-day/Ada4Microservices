#!/usr/bin/env python3
"""Minimal mock PostgreSQL wire-protocol v3 responder for unit testing
multi-step continuations (DB -> HTTP -> Respond, HTTP -> DB -> Respond)
without requiring a live PostgreSQL container."""
import socket
import struct
import sys
import threading

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 15432


def msg(tag: bytes, payload: bytes) -> bytes:
    return tag + struct.pack("!I", len(payload) + 4) + payload


def recv_exact(conn: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            return b""
        buf.extend(chunk)
    return bytes(buf)


def handle(conn: socket.socket) -> None:
    try:
        # Read StartupMessage or CancelRequest: 4-byte length + body
        hdr = recv_exact(conn, 4)
        if len(hdr) < 4:
            return
        total_len = struct.unpack("!I", hdr)[0]
        if total_len < 8 or total_len > 65536:
            return
        body = recv_exact(conn, total_len - 4)
        if len(body) >= 4 and struct.unpack("!I", body[:4])[0] == 80877102:
            # Out-of-band PostgreSQL CancelRequest (code 80877102)
            if len(body) >= 12:
                pid = struct.unpack("!I", body[4:8])[0]
                key = body[8:12]
                if pid == 4242 and key == b"\x11\x22\x33\x44":
                    with open("/tmp/ada4m_ws_v7_cancel_seen", "w") as f:
                        f.write("cancelled\n")
            return

        # Reply AuthenticationOk + BackendKeyData(4242, 0x11223344) + ReadyForQuery('I')
        conn.sendall(
            msg(b"R", struct.pack("!I", 0))
            + msg(b"K", struct.pack("!I", 4242) + b"\x11\x22\x33\x44")
            + msg(b"Z", b"I")
        )

        while True:
            mtype = recv_exact(conn, 1)
            if not mtype:
                return
            mlen_raw = recv_exact(conn, 4)
            if len(mlen_raw) < 4:
                return
            mlen = struct.unpack("!I", mlen_raw)[0]
            if mlen < 4 or mlen > 65536:
                return
            payload = recv_exact(conn, mlen - 4)

            if mtype == b"X":  # Terminate
                return
            elif mtype in (b"Q", b"S"):  # Simple Query or Extended Sync
                if b"STALL_QUERY" in payload:
                    import time
                    time.sleep(2.0)
                    return
                if payload.startswith(b"BEGIN"):
                    sql_txt = payload.rstrip(b"\x00").decode("ascii", errors="ignore")
                    with open("/tmp/ada4m_ws_v7_begin_sql", "w") as f:
                        f.write(sql_txt)
                    resp = (
                        msg(b"C", b"BEGIN\x00")
                        + msg(b"Z", b"T")
                    )
                    conn.sendall(resp)
                    continue
                # RowDescription (1 text column "v") + DataRow("db_ok")
                # + CommandComplete("SELECT 1") + ReadyForQuery('I')
                col = (
                    b"v\x00"
                    + struct.pack("!IhIhih", 0, 0, 25, -1, -1, 0)
                )
                row_desc = struct.pack("!H", 1) + col
                val = b"db_ok"
                row = struct.pack("!HI", 1, len(val)) + val
                resp = (
                    msg(b"T", row_desc)
                    + msg(b"D", row)
                    + msg(b"C", b"SELECT 1\x00")
                    + msg(b"Z", b"I")
                )
                conn.sendall(resp)
    finally:
        conn.close()


def main() -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen(16)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()


if __name__ == "__main__":
    main()
