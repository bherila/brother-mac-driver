#!/usr/bin/env python3
"""Regression tests for scripts/capture-listener.py. Needs no CUPS and no macOS.

usage: scripts/capture-listener-test.py
"""
import os
import socket
import subprocess
import sys
import tempfile
import unittest

LISTENER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "capture-listener.py")
JOB = bytes(range(256)) * 4096  # 1 MiB: many reads, so a partly received job would show


class CaptureListenerTests(unittest.TestCase):
    def setUp(self):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            self.port = probe.getsockname()[1]
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.output = os.path.join(self.directory.name, "capture")
        self.process = subprocess.Popen(
            [sys.executable, LISTENER, str(self.port), self.output], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.stop)
        self.assertEqual(self.process.stdout.readline(), b"listening\n")

    def stop(self):
        self.process.kill()
        self.process.communicate()

    def connect(self):
        return socket.create_connection(("127.0.0.1", self.port), timeout=10)

    def send_job(self):
        """Sends the way CUPS's socket backend does: half-close, then wait for the printer to close."""
        with self.connect() as connection:
            connection.sendall(JOB)
            connection.shutdown(socket.SHUT_WR)
            self.assertEqual(connection.recv(1), b"")
            self.check_capture()  # already complete by the time the sender is let go

    def check_capture(self):
        with open(self.output, "rb") as file:
            self.assertEqual(file.read(), JOB)

    def test_captures_a_job_and_exits(self):
        self.send_job()
        self.assertEqual(self.process.wait(timeout=10), 0)

    def test_survives_a_connection_that_sends_nothing(self):
        with self.connect() as connection:
            connection.shutdown(socket.SHUT_WR)
            self.assertEqual(connection.recv(1), b"")
        self.assertFalse(os.path.exists(self.output))
        self.send_job()
        self.assertEqual(self.process.wait(timeout=10), 0)
        self.assertIn(b"that sent nothing", self.process.stderr.read())

    def test_an_idle_connection_does_not_hold_up_the_job(self):
        with self.connect():
            self.send_job()
            self.assertEqual(self.process.wait(timeout=10), 0)


if __name__ == "__main__":
    unittest.main()
