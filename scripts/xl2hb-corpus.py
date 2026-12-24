#!/usr/bin/env python3
"""Builds a corpus of XL2HB jobs from Brother's own filter, for this driver's XL2HB to be checked against.

usage: scripts/xl2hb-corpus.py <output-dir>

Each page is a synthetic PPM at the size Brother's driver feeds its filter for that paper (4900 x
6400 for US Letter, from the package's `paperinfij2`), run through `scripts/xl2hb-reference.sh`,
which verifies the pinned package and blanks JOBTIME. The first nine jobs vary the pixels at the
filter's default settings; two of those pages come again at its "Fine" resolution. The rest keep one small mark and vary one setting each: every paper,
every media type, the trays, both kinds of duplex, colour modes, toner save, several pages. The
jobs land in <output-dir>; then, with the scratch package from AGENTS.md:

    XL2HB_REFERENCE_DIR=<output-dir> swift test --filter XL2HBReference

decodes every job to its settings and its four planes, writes them again with BrotherPDL's XL2HB
code and requires the bytes to come back identical, or for a "Fine" job, whose rows this driver
packs in its own way, the same settings and pixels. Brother's filter is 32-bit x86, so this runs on a
Linux x86 host only and is not part of CI. Nothing it writes belongs in the repository.

Why the page size matters: the filter does not scale its input. An earlier round of notes was
taken from 600 x 400 pages, which left most of the page undefined; full-size pages are what the
filter is given in normal use.
"""
import os
import random
import re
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


PAPERS = os.path.join(os.environ.get('BROTHER_ROOT', '/opt/brother/Printers/hl3140cw'), 'inf', 'paperinfij2')
MEDIA_TYPES = ['Thin', 'Thick', 'Thicker', 'BOND', 'Recycled', 'Env', 'EnvThin', 'EnvThick', 'Glossy', 'PostCard', 'Label']


def marked(width, height, page_number=0):
    """A page whose mark is off-centre both ways, so that turning or shifting it changes the job."""
    pixels = bytearray(b'\xff' * (width * height * 3))
    for y in range(300 + 40 * page_number, 340 + 40 * page_number):
        for x0, x1, colour in [(200, 700, (0, 0, 0)), (800, 1100, (200, 40, 40)), (1100, 1400, (128, 128, 128))]:
            pixels[(y * width + x0) * 3:(y * width + x1) * 3] = bytes(colour) * (x1 - x0)
    pixels[-3 * width:] = bytes(3 * width)
    return ppm(width, height, pixels)


def ppm(width, height, pixels):
    return b'P6\n%d %d\n255\n' % (width, height) + bytes(pixels)


def settings():
    """(job name, PPM pages, settings by the names in Brother's own settings file)"""
    one, two = marked(WIDTH, HEIGHT), marked(WIDTH, HEIGHT) + marked(WIDTH, HEIGHT, 1)
    three = two + marked(WIDTH, HEIGHT, 2)
    papers = {}
    with open(PAPERS) as table:
        for line in table:
            entry = re.match(r'\s*(\S+):\s*(\d+)\s+(\d+)', line)
            if entry:
                papers[entry[1]] = (int(entry[2]), int(entry[3]))
    if len(papers) < 20:
        raise SystemExit('%s lists %d papers; expected 24' % (PAPERS, len(papers)))
    for paper, size in papers.items():
        yield 'paper-' + paper, marked(*size), 'PageSize=' + paper
    for media in MEDIA_TYPES:
        yield 'media-' + media, one, 'MediaType=' + media
    yield 'media-Label-tray1', one, 'MediaType=Label InputSlot=Tray1'
    yield 'tray1', one, 'InputSlot=Tray1'
    yield 'manual', one, 'InputSlot=Manual'
    yield 'colour-forced', one, 'BRMonoColor=FullColor'
    yield 'gray', one, 'BRMonoColor=Mono'
    yield 'gray-tonersave', one, 'BRMonoColor=Mono TonerSaveMode=ON'
    yield 'tonersave', one, 'TonerSaveMode=ON'
    yield 'less-curl', one, 'BRImproveOutput=BRLessPaperCurl'
    yield 'fix-intensity', one, 'BRImproveOutput=BRFixIntensity'
    yield 'enhance-black', one, 'BREnhanceBlkPrt=ON'
    yield 'pages', three, ''
    yield 'long-edge', three, 'BRDuplex=DuplexNoTumble'
    yield 'short-edge', three, 'BRDuplex=DuplexTumble'
    yield 'fine-gray', one, 'BRResolution=Fine BRMonoColor=Mono'
    yield 'fine-long-edge-a4', marked(*papers['A4']) * 2, 'PageSize=A4 BRDuplex=DuplexNoTumble BRResolution=Fine'
    yield 'long-edge-gray-a4', marked(*papers['A4']) * 2, 'PageSize=A4 BRDuplex=DuplexNoTumble BRMonoColor=Mono'


def main():
    if len(sys.argv) != 2:
        print(__doc__.splitlines()[2], file=sys.stderr)
        return 64
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    script = os.path.join(HERE, 'xl2hb-reference.sh')
    # Once up front, because the list of papers comes with it. Every run then verifies and installs
    # the package again, so they go one at a time.
    subprocess.run([script, '--setup'], check=True)

    def reference(name, data, options=''):
        with tempfile.TemporaryDirectory() as work:
            page_file = os.path.join(work, name + '.ppm')
            with open(page_file, 'wb') as f:
                f.write(data)
            subprocess.run([script, page_file, os.path.join(out, name + '.xl2hb')], check=True,
                           env={**os.environ, 'XL2HB_SETTINGS': options})

    for name, pixels in pages():
        reference(name, ppm(WIDTH, HEIGHT, pixels))
        if name in ('edges', 'mixed'):
            reference('fine-' + name, ppm(WIDTH, HEIGHT, pixels), 'BRResolution=Fine')
    for name, data, options in settings():
        reference(name, data, options)
    return 0


if __name__ == '__main__':
    sys.exit(main())
