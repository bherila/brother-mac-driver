#!/usr/bin/env python3
"""Builds a corpus of XL2HB jobs from Brother's own filter, for the XL2HB prototype to be checked against.

usage: scripts/xl2hb-corpus.py <output-dir>

Each page is a synthetic US Letter PPM at the size Brother's driver feeds its filter (4900 x 6400,
from the package's `paperinfij2`), run through `scripts/xl2hb-reference.sh`, which verifies the
pinned package and blanks JOBTIME. The jobs land in <output-dir>; then, with the scratch package
from AGENTS.md:

    XL2HB_REFERENCE_DIR=<output-dir> swift test --filter XL2HBReference

decodes every job to its four planes, re-encodes them with BrotherPDL's XL2HB prototype and
requires the bytes to come back identical. Brother's filter is 32-bit x86, so this runs on a
Linux x86 host only and is not part of CI. Nothing it writes belongs in the repository.

Why the page size matters: the filter does not scale its input. An earlier round of notes was
taken from 600 x 400 pages, which left most of the page undefined; full-size pages are what the
filter is given in normal use.
"""
import os
import random
import subprocess
import sys
import tempfile

WIDTH, HEIGHT = 4900, 6400
WHITE = (255, 255, 255)
HERE = os.path.dirname(os.path.abspath(__file__))


def page(background=WHITE):
    return bytearray(bytes(background) * (WIDTH * HEIGHT))


def fill(pixels, x0, y0, x1, y1, colour):
    span = bytes(colour) * (x1 - x0)
    for y in range(y0, y1):
        pixels[(y * WIDTH + x0) * 3:(y * WIDTH + x1) * 3] = span


def gradient_band(pixels, y0, y1, start, end):
    row = bytearray()
    for x in range(WIDTH):
        t = x / (WIDTH - 1)
        row += bytes(int(start[i] + (end[i] - start[i]) * t) for i in range(3))
    for y in range(y0, y1):
        pixels[y * WIDTH * 3:(y + 1) * WIDTH * 3] = row


def pages():
    yield 'white', page()
    for name, colour in [('black', (0, 0, 0)), ('cyan', (0, 255, 255)), ('magenta', (255, 0, 255)),
                         ('yellow', (255, 255, 0)), ('red', (255, 0, 0)), ('gray50', (128, 128, 128))]:
        yield name, page(colour)

    # Rectangles and single runs: the run, copy and literal edges of the row code.
    pixels = page()
    y = 40
    for width in list(range(1, 70)) + [100, 127, 128, 129, 255, 256, 257, 400, 511, 512, 513, 600, 612]:
        fill(pixels, 0, y, width * 8, y + 1, (0, 0, 0))
        fill(pixels, 800, y + 3, 800 + width, y + 4, (0, 255, 255))
        y += 8
    # Rows that tell apart which token Brother tries first after a literal and after a run.
    for k, prefix in enumerate(['b48f0fffffb48f048fc3', '555552a8aa555552a923', 'b48f0f0d23b48f0554aa',
                                '2d20f0ffffcfcff0ffff48c3', '55555552a8aa55555552a923']):
        bits = int(prefix, 16)
        nbits = len(prefix) * 4
        for x in range(nbits):
            if bits >> (nbits - 1 - x) & 1:
                fill(pixels, x, 1900 + 4 * k, x + 1, 1901 + 4 * k, (0, 0, 0))
    fill(pixels, 1000, 2000, 1100, 2010, (0, 0, 0))
    fill(pixels, 4892, 2100, 4900, 2101, (255, 0, 255))
    yield 'edges', pixels

    # Halftoned gradients on every plane, and noisy colour blocks: the long tail of real pages.
    pixels = page()
    y = 0
    for start, end in [(WHITE, (0, 0, 0)), (WHITE, (0, 255, 255)), (WHITE, (255, 0, 255)), (WHITE, (255, 255, 0)),
                       ((255, 0, 0), (0, 0, 255)), ((0, 255, 0), (128, 128, 128))]:
        gradient_band(pixels, y, y + 300, start, end)
        y += 350
    rng = random.Random(11)
    palette = [(0, 0, 0), WHITE, (0, 128, 255), (200, 30, 30), (90, 90, 90), WHITE]
    for _ in range(30):
        height = rng.randint(1, 40)
        x = 0
        while x < WIDTH:
            run = rng.randint(1, 300)
            fill(pixels, x, y, min(WIDTH, x + run), y + height, rng.choice(palette))
            x += run
        y += 50
    # Isolated dots: copies and literals in K.
    for _ in range(4000):
        x, dot_y = rng.randrange(WIDTH), rng.randrange(y, HEIGHT)
        fill(pixels, x, dot_y, x + 1, dot_y + 1, (0, 0, 0))
    yield 'mixed', pixels


def main():
    if len(sys.argv) != 2:
        print(__doc__.splitlines()[2], file=sys.stderr)
        return 64
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        for name, pixels in pages():
            ppm = os.path.join(work, name + '.ppm')
            with open(ppm, 'wb') as f:
                f.write(b'P6\n%d %d\n255\n' % (WIDTH, HEIGHT))
                f.write(pixels)
            subprocess.run([os.path.join(HERE, 'xl2hb-reference.sh'), ppm, os.path.join(out, name + '.xl2hb')],
                           check=True)
            os.remove(ppm)
    return 0


if __name__ == '__main__':
    sys.exit(main())
