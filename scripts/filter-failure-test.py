#!/usr/bin/env python3
"""How the filter behaves when what surrounds it goes away: cancelled jobs, a rasteriser that dies
between pages, a backend or a log that closes.

The rasters are synthetic, so this needs only the filter binary: no PPD, no rasteriser, no printer.
What the pages look like is e2e-test.sh's business; this checks exit status, log lines and that the
job sent so far was closed.

usage: scripts/filter-failure-test.py <rastertobrother>
"""
import os
import random
import signal
import struct
import subprocess
import sys
import threading
import time

WIDTH, HEIGHT = 4900, 1200
SYNC = b"3SaR"  # CUPS raster version 3, little-endian, uncompressed
UEL = b"\x1b%-12345X"
PIPE = subprocess.PIPE
CANCELLED = "INFO: Job cancelled."


def header():
    """A cups_page_header2_t for a strip of 8-bit gray on Letter at 600 dpi."""
    raw = bytearray(1796)

    def put(offset, kind, *values):
        struct.pack_into("<%d%s" % (len(values), kind), raw, offset, *values)

    put(276, "I", 600, 600)  # HWResolution
    put(284, "I", 12, 12, 600, 780)  # ImagingBoundingBox
    put(340, "I", 1)  # NumCopies
    put(352, "I", 612, 792)  # PageSize
    put(372, "I", WIDTH, HEIGHT)
    put(384, "I", 8, 8, WIDTH, 0, 18)  # bits per colour, per pixel, bytes per line, order, sGray
    put(420, "I", 1)  # cupsNumColors
    put(424, "f", 1, 612, 792, 12, 12, 600, 780)  # scaling, cupsPageSize, cupsImagingBBox
    return bytes(raw)


# Noise, so the job is far larger than a pipe and a filter nobody reads from is sure to block.
PAGE = header() + random.Random(1).randbytes(WIDTH) * HEIGHT
failures = 0


def start(filter_path, **streams):
    environment = {name: value for name, value in os.environ.items() if name != "PPD"}
    return subprocess.Popen([filter_path, "1", "user", "title", "1", ""], env=environment, **streams)


def expect(name, process, log, status, line, job=None):
    global failures
    lines = [text for text in log.decode().splitlines() if not text.startswith("DEBUG:")]
    problems = []
    if process.returncode != status:
        problems.append("exit status %s, expected %s" % (process.returncode, status))
    if not any(text.startswith(line) for text in lines):
        problems.append("no log line starting '%s'" % line)
    if status == 0 and any(text.startswith("ERROR:") for text in lines):
        problems.append("an ERROR line from a job that did not fail")
    if job is not None and not job.endswith(UEL):
        problems.append("the job does not end with a UEL")
    report(name, problems + (["log: %s" % lines] if problems else []))


def report(name, problems):
    global failures
    print("%s: %s" % ("FAIL" if problems else "ok", name))
    for problem in problems:
        print("   " + problem, file=sys.stderr)
    failures += bool(problems)


def feed(process, data):
    """Writes in the background: the filter may stop reading, which is the point of the test."""
    def write():
        try:
            process.stdin.write(data)
            process.stdin.close()
        except OSError:
            pass
    thread = threading.Thread(target=write, daemon=True)
    thread.start()
    return thread


def wait_for(stream, text):
    """Reads log lines up to one containing `text`, so nothing here depends on how fast a machine is."""
    seen = b""
    for line in iter(stream.readline, b""):
        seen += line
        if text in line:
            break
    return seen


def main(filter_path):
    def whole(name, data, status, line):
        process = start(filter_path, stdin=PIPE, stdout=PIPE, stderr=PIPE)
        job, log = process.communicate(data)
        expect(name, process, log, status, line, job if status == 0 or b"PAGE:" in log else None)
        return job

    good = whole("two complete pages", SYNC + PAGE * 2, 0, "INFO: Ready to print.")
    whole("no pages at all", SYNC, 1, "ERROR: No pages found")
    incomplete = "ERROR: Raster data ended in an incomplete or invalid page header"
    whole("cut off inside the second page's header", SYNC + PAGE + header()[:900], 1, incomplete)
    # Linux's libcups refuses an all-zero header; Apple's hands it over and the filter refuses it. The
    # words differ, and either is right: the job must fail and say so.
    whole("second page's header is invalid", SYNC + PAGE + bytes(1796), 1, "ERROR: ")
    whole("cut off inside the second page's rows", SYNC + PAGE + PAGE[:100000], 1, "ERROR: Raster data ended early")

    # Nobody left to read the log: the job matters more than the log line.
    read_end, write_end = os.pipe()
    os.close(read_end)
    process = start(filter_path, stdin=PIPE, stdout=PIPE, stderr=write_end)
    os.close(write_end)
    job, _ = process.communicate(SYNC + PAGE * 2)
    problems = [] if process.returncode == 0 else ["exit status %s" % process.returncode]
    report("stderr closed", problems + ([] if job == good else ["the job differs from the one sent with a log"]))

    # The backend going away on its own is a failure ...
    process = start(filter_path, stdin=PIPE, stdout=PIPE, stderr=PIPE)
    feed(process, SYNC + PAGE * 2)
    log = wait_for(process.stderr, b"Printing page 1")
    process.stdout.close()
    log += process.stderr.read()
    process.wait()
    expect("backend gone", process, log, 1, "ERROR: Unable to send data to the printer")

    # ... and going away because the job was cancelled is not. The filter is blocked writing to it.
    process = start(filter_path, stdin=PIPE, stdout=PIPE, stderr=PIPE)
    feed(process, SYNC + PAGE * 2)
    log = wait_for(process.stderr, b"Printing page 1")
    process.send_signal(signal.SIGTERM)
    process.stdout.close()
    log += process.stderr.read()
    process.wait()
    expect("cancelled, and the backend went first", process, log, 0, CANCELLED)

    # Cancelled with the backend still reading: what was sent has to be closed.
    process = start(filter_path, stdin=PIPE, stdout=PIPE, stderr=PIPE)
    feed(process, SYNC + PAGE * 2)
    log = wait_for(process.stderr, b"Printing page 1")
    process.send_signal(signal.SIGTERM)
    job = process.stdout.read()
    log += process.stderr.read()
    process.wait()
    expect("cancelled in the middle of a page", process, log, 0, CANCELLED, job)

    # Cancelled while the rasteriser is still working on the first page. The filter says nothing
    # before then, so there is no line to wait for: give it time to install its signal handler.
    process = start(filter_path, stdin=PIPE, stdout=PIPE, stderr=PIPE)
    process.stdin.write(SYNC)
    process.stdin.flush()
    time.sleep(1)
    process.send_signal(signal.SIGTERM)
    time.sleep(0.2)
    _, log = process.communicate()
    expect("cancelled before the first page", process, log, 0, CANCELLED)

    if failures:
        print("%d check(s) failed" % failures, file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
