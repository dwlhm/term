#!/usr/bin/env python3
"""unix_proxy.py <listen.sock> <target.sock>: forward every connection on a
Unix socket to another, byte for byte, both ways, until either side closes.

Stands in for termbridge's peer socket in law C1 (location transparency):
termctl --peer <name> dials $TERM_SESSION_DIR/peers/<name>.sock, and this
forwards it to the local core.sock. It knows nothing of the protocol.
"""
import os, socket, sys, threading


def pump(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        for s in (src, dst):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


def main():
    listen_path, target_path = sys.argv[1], sys.argv[2]
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(listen_path)
    os.chmod(listen_path, 0o600)
    server.listen(16)
    while True:
        client, _ = server.accept()
        upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        upstream.connect(target_path)
        threading.Thread(target=pump, args=(client, upstream), daemon=True).start()
        threading.Thread(target=pump, args=(upstream, client), daemon=True).start()


if __name__ == "__main__":
    main()
