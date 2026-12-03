#!/usr/bin/env python3
"""Sends one JSON line to the test instance's socket and prints the reply line.
usage: mt.py SOCKET '{"cmd":"test.state"}'   (the id is added when missing)"""
import json, socket, sys

def call(sock_path, req, timeout=15):
    if isinstance(req, str):
        req = json.loads(req)
    req.setdefault("id", 1)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(sock_path)
    s.sendall((json.dumps(req) + "\n").encode())
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        buf += chunk
    s.close()
    return json.loads(buf.decode())

if __name__ == "__main__":
    try:
        print(json.dumps(call(sys.argv[1], sys.argv[2])))
    except Exception as e:
        print(json.dumps({"ok": False, "error": "client: %s" % e}))
        sys.exit(1)
