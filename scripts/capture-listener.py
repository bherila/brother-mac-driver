#!/usr/bin/env python3
"""A stand-in for a network printer: writes the first job sent to a localhost port to a file.

usage: scripts/capture-listener.py <port> <output-file>

Prints "listening" once a job can be sent. Unlike `nc -l`, which serves one connection whatever it
carries, this ignores a connection that closes without sending anything and goes on waiting, because
one such connection is enough to end the queue test before its job arrives. Each one is reported on
stderr with where it came from. The output file appears complete or not at all, and the sender's
connection is closed only once it has.
"""
import os
import socket
import sys
import threading


def main(port, output):
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", port))
    server.listen()
    print("listening", flush=True)

    first = threading.Lock()  # taken by the first job and never released
    done = threading.Event()

    def receive(connection, peer):
        chunks = []
        try:
            while chunk := connection.recv(1 << 16):
                chunks.append(chunk)
        except OSError as error:
            print("connection from %s:%d failed: %s" % (*peer, error), file=sys.stderr, flush=True)
        size = sum(map(len, chunks))
        if size == 0:
            print("ignored a connection from %s:%d that sent nothing" % peer, file=sys.stderr, flush=True)
        elif first.acquire(blocking=False):
            with open(output + ".partial", "wb") as file:
                file.writelines(chunks)
            os.replace(output + ".partial", output)
            done.set()
        else:
            print("ignored a second job of %d bytes from %s:%d" % (size, *peer), file=sys.stderr, flush=True)
        connection.close()

    def accept():
        # A thread each, so a connection that is opened and then left idle cannot hold up the job.
        while True:
            connection, peer = server.accept()
            threading.Thread(target=receive, args=(connection, peer), daemon=True).start()

    threading.Thread(target=accept, daemon=True).start()
    done.wait()


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(int(sys.argv[1]), sys.argv[2])
