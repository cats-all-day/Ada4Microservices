#!/usr/bin/env python3
import socket
import sys
import threading
import time

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 18182


def handle(conn):
    try:
        data = conn.recv(4096)
        if b"GET /slow" in data:
            time.sleep(0.35)
            conn.sendall(
                b"HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nslow-ok"
            )
        elif b"GET /fast" in data:
            conn.sendall(
                b"HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nfast-ok"
            )
        elif b"GET /stall" in data:
            time.sleep(2.0)
            conn.sendall(
                b"HTTP/1.1 200 OK\r\nContent-Length: 8\r\n\r\nstall-ok"
            )
        elif b"GET /trace-full" in data:
            tp = b"missing"
            ts = b"none"
            for line in data.split(b"\r\n"):
                low = line.lower()
                if low.startswith(b"traceparent:"):
                    tp = line.split(b":", 1)[1].strip()
                elif low.startswith(b"tracestate:"):
                    ts = line.split(b":", 1)[1].strip()
            body = tp + b"|" + ts
            resp = (
                b"HTTP/1.1 200 OK\r\nContent-Length: "
                + str(len(body)).encode()
                + b"\r\n\r\n"
                + body
            )
            conn.sendall(resp)
        elif b"GET /trace" in data:
            tp = b"missing"
            for line in data.split(b"\r\n"):
                low = line.lower()
                if low.startswith(b"traceparent:"):
                    tp = line.split(b":", 1)[1].strip()
                    break
            resp = (
                b"HTTP/1.1 200 OK\r\nContent-Length: "
                + str(len(tp)).encode()
                + b"\r\n\r\n"
                + tp
            )
            conn.sendall(resp)
        else:
            conn.sendall(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n")
    finally:
        conn.close()


def main():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen(16)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()


if __name__ == "__main__":
    main()
