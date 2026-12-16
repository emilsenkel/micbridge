#!/usr/bin/env python3
"""Serves this Mac's microphone as raw PCM (s16le, 48 kHz, mono) over TCP.

Run it inside an app that already has microphone permission (a terminal app
the user allowed). Without that permission the capture silently produces
zeros.

Each connected client gets its own bounded queue, so a slow client cannot
stall the capture and no client blocks another.

Environment:
    MICBRIDGE_PORT   TCP port to listen on (default 8765)
    MICCAP           capture binary (default: ../build/miccap)
"""
import os
import queue
import socket
import subprocess
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
PORT = int(os.environ.get("MICBRIDGE_PORT", "8765"))
MICCAP = os.environ.get("MICCAP", os.path.join(HERE, "..", "build", "miccap"))

clients = []
lock = threading.Lock()


def capture():
    """Runs miccap forever, restarting it if it exits, and fans chunks out."""
    while True:
        proc = subprocess.Popen([MICCAP], stdout=subprocess.PIPE, bufsize=0)
        while True:
            chunk = proc.stdout.read(4096)
            if not chunk:
                break
            with lock:
                for q in clients:
                    if q.full():
                        try:
                            q.get_nowait()  # drop oldest, stay live
                        except queue.Empty:
                            pass
                    q.put_nowait(chunk)
        proc.wait()


def serve_client(conn, q):
    try:
        while True:
            conn.sendall(q.get())
    except (OSError, queue.Empty):
        pass
    finally:
        with lock:
            if q in clients:
                clients.remove(q)
        conn.close()


def main():
    threading.Thread(target=capture, daemon=True).start()
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", PORT))
    srv.listen(4)
    print("micbridge server on", PORT, flush=True)
    while True:
        conn, addr = srv.accept()
        q = queue.Queue(maxsize=64)
        with lock:
            clients.append(q)
        print("client", addr, flush=True)
        threading.Thread(target=serve_client, args=(conn, q), daemon=True).start()


if __name__ == "__main__":
    main()
