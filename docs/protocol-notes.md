# Protocol notes

What is known about how these printers are driven, and where each fact came from. Anything not
yet confirmed on hardware says so.

## Languages by model

| Family | Models | Languages |
|---|---|---|
| Colour LED, PCL-capable | MFC-9330CDW, MFC-9340CDW, HL-3170CDW | PCL 6 (PCL XL), BR-Script3, XL2HB |
| Colour LED, host-based only | HL-3140CW, HL-3150CDW, MFC-9130CW, … | XL2HB |
| Mono laser, host-based | HL-2140 and relatives | Brother's PJL-wrapped compressed 1-bit raster (documented by the brlaser project) |

Only the MFC-9330CDW row has been checked against Brother's published specification; the
grouping of the other models is from memory of Brother's line-up and needs confirming. The
authoritative answer for a given unit is the `CMD:` field of its IEEE-1284 device ID
(`lpinfo -l -v`).

This driver sends PCL XL to the first family and the mono format to the third. For XL2HB there is
only a prototype encoder, with no colour path and not wired into the filter (below).

## PJL, as sent by Brother's own Linux filter

Observed as string constants in Brother's Linux LPR filter for the MFC-9330CDW. Lines end with a
bare LF. The job opens with `ESC %-12345X` followed by `@PJL ` (with a trailing space) on a line of
its own.

| Line | Values seen |
|---|---|
| `@PJL SET ECONOMODE=` | `ON`, `OFF` (toner save) |
| `@PJL SET RESOLUTION=` | `600` |
| `@PJL SET RENDERMODE=` | `COLOR`, `GRAYSCALE` |
| `@PJL SET SOURCETRAY=` | `AUTO`, `TRAY1`, `TRAY2` |
| `@PJL SET COLORADAPT=` | not determined |
| `@PJL SET LESSPAPERCURL=` / `FIXINTENSITYUP=` | "improve print output" options |
| `@PJL SET PAGEPROTECT=` | `AUTO` |
| `@PJL SET APTMODE=` | `ON4`, `OFF` — appears tied to the 2400-dpi-class "Fine" mode |
| `@PJL SET IMPROVEGRAY=` / `UCRGCRFORIMAGE=` | `ON`, `OFF` |
| `@PJL SET RET=` | `LIGHT`, `MEDIUM`, `DARK` |
| `@PJL SET MANUALDPX=ON` | manual duplex |
| `@PJL SET JOBTIME = "YYYYMMDDhhmmss"` | |
| `@PJL SET AUTOSLEEP = ON`, `@PJL SET TIMEOUTSLEEP = <n>` (also as `DEFAULT`) | |
| `@PJL ENTER LANGUAGE=XL2HB` | |

**Unconfirmed:** these were sent ahead of XL2HB. Whether the firmware accepts each of them ahead
of `ENTER LANGUAGE=PCLXL` has to be checked on hardware (`@PJL INFO VARIABLES` lists what it
knows). The driver therefore sends only `ECONOMODE`, `RESOLUTION`, `RENDERMODE` and `SOURCETRAY`,
and can switch all of them off together.

## XL2HB (prototype encoder only)

Everything below was read out of Brother's own Linux filter for the HL-3140CW, by running it and
decoding what it produced. `scripts/xl2hb-reference.sh` reproduces any of it: it fetches the
driver package (checksum-pinned, nothing of Brother's is kept in this repository), runs a PPM
through the filter and blanks the `JOBTIME` line, which is the only part of the output that is not
a function of the input. Two runs of the same page are then byte-identical, so the filter answers
"what should these pixels encode to" exactly. It is a 32-bit x86 binary needing only libc and
libm, so it runs on a Linux x86 host with the 32-bit loader installed, or under `qemu-i386-static`.

`Sources/BrotherPDL/XL2HB/` is a prototype built from these observations: the row compression, the
block framing, the order blocks are sent in, and the page envelope, for 1-bit planes the caller
supplies. It is not wired into the filter or any PPD, and it has no colour path.

### What was run

| | |
|---|---|
| package | `hl3140cwlpr-1.1.2-1.i386.deb`, sha256 `601f392b…` |
| filter binary | sha256 `51157a28…` |
| `paperinfij2` | sha256 `71fd58ef…` |
| `brhl3140cwrc` | sha256 `90803f6e…` (default settings: Letter, plain paper, colour) |

**The input has to be the full page.** The filter does not scale or place its input: it takes a
PPM of exactly the size `paperinfij2` gives for the paper — 4900 × 6400 for Letter at 600 dpi —
which is what Brother's own wrapper asks Ghostscript for (`-g${WIDTH}x${HEIGHT}`). The first round
of these notes fed it 600 × 400 pages, which leaves most of the page undefined, and several of its
conclusions were artefacts of that; they are corrected below.

`scripts/xl2hb-corpus.py` builds the pages used since: flat white, black, cyan, magenta, yellow,
red and 50% grey; a page of single runs, rectangles and rows built to separate the encoder's token
choices; and a page of halftoned gradients on every plane, colour blocks and isolated dots. That is
nine jobs, about 13 MB, 77,384 compressed rows. The prototype decodes every one of them to planes
and re-encodes them to **the same bytes as Brother's filter, whole job, byte for byte**
(`XL2HBReferenceTests`, opt-in; how to run it is in the script).

### Observed

**The envelope.** With default settings a one-page job is, after the PJL:

```
) BROTHER XL2HB;1;0
BeginSession    Measure=inch UnitsPerMeasure=[600, 600]
OpenDataSource  SourceType=default DataOrg=binaryLowByteFirst
BeginPage       Orientation=0 MediaSource=1 MediaSize=0 MediaType="dRegular" SimplexPageMode=0
SetPageOrigin   PageOrigin=[100, 100]                     (sint16 xy)
BeginImage      ColorMapping=0 ColorDepth=0 SourceWidth=4928 SourceHeight=6400
                DestinationSize=[4928, 6400] CommentData=[23 x uint16] PageCopies=0
ReadImage       StartLine=… BlockHeight=… CompressMode=1 CommentData=<plane>   (one per block)
…
EndImage, EndPage PageCopies=0, CloseDataSource, EndSession, then two UELs and no PJL EOJ
```

The body is PCL XL's tag encoding — the same data tags, attribute numbers and operator codes, and
`PCLXLReader` parses it unchanged. `SourceWidth` is the row padded to a multiple of 4 bytes (4900
pixels, 616 bytes). `ColorDepth=0` is 1 bit per pixel: the planes arrive already halftoned. A
white page sends `BeginImage` and `EndImage` with nothing between them.

**Planes.** Full-size flat pages: white sends no image data at all; black only plane 0; cyan only
plane 1; magenta only plane 2; yellow only plane 3; red planes 2 and 3; 50% grey all four. A plane
sends only the lines that have ink on that plane.

**`CompressMode=1` is not PCL XL's RLE.** Each `ReadImage` carries one block, all big-endian
although the stream declares `binaryLowByteFirst`:

```
u16 4, u16 codec (1034 or 532), u16 bytes per row, u16 rows, u32 block length, u16 0
per row: u16 n, n bytes, zeros to a multiple of 4, u16 n again
u16 0, then one byte that makes the whole block sum to 0 modulo 256
```

Planes 0 and 3 always carry 1034, planes 1 and 2 always 532.

**The row code.** A row's bits are read as fixed-width symbols — 10 bits under 1034, 20 bits under
532, the last symbol padded with zeros (616 bytes are 493 symbols of 10 bits, or 247 of 20) — and
sent as tokens, each starting on a byte boundary:

| Token | Bits | Means |
|---|---|---|
| run | `1`, count − 1 (5 bits for 10-bit symbols, 3 for 20-bit), the symbol | the symbol, count times; the token is exactly 2 or 3 bytes |
| literal | `01`, count − 2 (6 bits), the symbols, zeros to a byte | the symbols as given |
| copy | `00`, count − 1 (6 bits) | each symbol repeats the one 4 back (10-bit) or 2 back (20-bit); before the row starts, zero |

A count field at its maximum is followed by bytes added to it, continuing while a byte is 255
(brlaser's mono format extends its fields the same way). Every row decodes on its own; nothing
refers to the row above.

**The encoder's choices**, needed to reproduce Brother's bytes rather than merely a valid row:
copies and runs are only taken when they cover at least two symbols, and take everything they can.
After a literal symbol (including one sent alone as a run of one), a copy is preferred to a run.
At the start of a row and after a run of two or more, a run is preferred to a copy. Anything else
joins a literal. This was inferred from the corpus and then checked with rows built to separate
the candidates.

**Blocks** are cut as Brother's filter cuts them: lines top to bottom; within a line, planes in the
order 1, 2, 3, 0; a plane's open block is sent when a line has no ink on that plane, when its
framed rows reach 26988 bytes (rows totalling 26980 and 26984 stayed in one block), or at the end
of the page.

**`BeginImage`'s `CommentData`** was the same on every page, whatever planes carried ink:
`[0, 3, 1, 1, 5, 0, 4, 1034, 1, 5, 1, 4, 532, 1, 5, 2, 4, 532, 1, 5, 3, 4, 1034]`.

Corrections to the first round of these notes, all from the undersized input or an unchecked
assumption: plane 0 is *not* sent on every page (a white page sends none); `StartLine` does not
"skip 48 leading rows" (it is the first line with ink on that plane); and `CompressMode=1` is not
the RLE this driver already has — no PCL XL decoder reads it.

### Interpreted

- **0 = K, 1 = C, 2 = M, 3 = Y.** Each flat process colour now produces exactly one plane, red
  exactly magenta's and yellow's, and black only plane 0. That is strong but still an inference
  from one model's filter; the format does not name the planes.
- **The codec word is copy distance then symbol width**: 1034 = 0x040A (4, 10), 532 = 0x0214 (2,
  20). Those are the two behaviours observed, so the reading fits; nothing shows other values exist.
- **`CommentData` on `BeginImage`** reads as `0, 3, 1` and then, for planes 0 to 3, `1, 5, plane,
  4, codec word` — the same 4 and codec word as each block header. What `0, 3, 1`, the `1`s and the
  `5`s mean is not known, and the reading of 4 as a method number is a guess.
- `SetPageOrigin` carries **attribute 42, which is `PageOrigin`** — the operator's own operand in
  HP's schema, not a Brother extension. 100 units at 600 per inch is the 12 pt margin documented
  below. (Reading this as `Point`, attribute 76, is a mistake this repository made in
  `PCLXLValidator` until the owner's review caught it.)
- `MediaType` travels inside the stream as a `ubyteArray` string, not in PJL. The filter's strings
  are `dRegular`, `dThin`, `dThick`, `dThick2`, `dBond`, `dRecycled`, `dEnvelopes`, `dEnvthin`,
  `dEnvthick`, `dPostcard`, `dLabel`, `dGlossy`, `dTransparency`; only `dRegular` has been seen in a
  job here.

### Not established

- **The colour path**: RGB to CMYK, then halftoning against the package's dither tables (C, M, Y,
  K in normal and toner-save variants, for 600 dpi and a "CAPT" 2400-dpi-class mode, and colour
  matching named `Match Monitor`, `Vivid` and `None`). Without it the prototype can only send planes
  someone else halftoned; it is the larger half of a working backend.
- Anything other than one Letter page at default settings: other papers, media types, toner save,
  grayscale, duplex, trays, multiple pages.
- Why the symbols are 10 and 20 bits, what the 26988 limit is a limit of, and whether the plane
  order, the block sizes or the encoder's choices matter to the firmware or are only how Brother's
  filter happens to work. A different, valid encoding may well print; nothing here shows it.

Agreeing with Brother's encoder byte for byte is much better evidence than agreeing with our own
decoder, and it is still not a printer accepting a page. When a printer does take one of these
jobs, that shows it accepts the jobs it printed and nothing more — not that plane 0 must always be
sent, nor that another encoding would be refused. Record a hardware result against the model, the
firmware, the input, the captured job and what came out; a claim about what the format *requires*
needs a controlled comparison that separates the competing explanations.

## PCL XL, as emitted by this driver

Raster only: little-endian binding, protocol class 2.0 (2.1 when DeltaRow is selected), 600 units
per inch so user units are device pixels, origin at the physical page corner. Each page is a stack
of 8-bit direct-pixel images (gray or RGB), one per 128-row band, cropped to the ink they contain.

Details that are easy to get wrong:

- Uncompressed and RLE image rows are padded with zero bytes to a multiple of 4. DeltaRow rows are
  not padded; each is prefixed with a 2-byte little-endian byte count, and the seed row is zeros at
  the start of every ReadImage block. A row whose delta data would pass 65535 bytes cannot be counted (noise
  costs about 9/8 of the row, so roughly 58,000 bytes a row — wider than any sheet offered); the
  driver sends that band as RLE instead, which protocol class 2.1 also allows.
- MediaSize code 12 ("eB5Envelope") is ISO B5, 176 × 250 mm. Code 13 ("eB5Paper") is JIS B5 again.
- A page's gray-or-colour decision is made once for the whole page. Mixing gray and RGB images on
  one page risks a visible seam where neutral content changes from black toner to composite black.

**Unconfirmed on hardware:** which protocol class Brother's emulation accepts, whether custom
media sizes are honoured, MediaSource codes for the trays, and duplex back-side orientation.

The rules above are encoded in `PCLXLValidator`, which `pxltool check` runs over a finished job:
attribute data types and ranges per operator, session/page/image nesting, protocol class against
the compression used, image row accounting, and whether the images fit the sheet.
`BrotherMonoValidator` does the same for the mono format's PJL, PCL envelope and block framing.

What it reports is of three kinds, and they are not interchangeable:

- **protocol** — the job breaks the language, so a printer may answer
  `PCL XL error … Operator: … Position: …` and print nothing.
- **policy** — legal, and not what this driver means to emit. An image reaching past the sheet is
  the clearest case: PCL XL clips painting to the clipping region rather than refusing the job, so
  the printer prints the part that fits. It is still a bug here, because every image this driver
  places should land on the paper.
- **coverage** — a check that was not made, because the job used something the validator does not
  model. A claim about the validator, not about the job.

`pxltool check` fails on the first by default, on the first two with `--fail-on policy` (what CI
uses for jobs this driver wrote), and on all three with `--fail-on all`. Reporting all three as
"the printer will reject this" was this file's earlier claim and was too broad.

## Brother's host-based mono format (HL-2140 family)

Worked out by the [brlaser](https://github.com/pdewacht/brlaser) project (GPL-2.0-or-later), whose
encoder this driver's `BrotherMonoLine` / `BrotherMonoBackend` are a Swift port of. The device ID
calls the language `HBP`.

**Job.** 128 NUL bytes, then `ESC %-12345X@PJL` and `@PJL JOB NAME="…"`. Before the first page (and
again whenever a setting changes) a page header: `ESC %-12345X@PJL`, then `SET RAS1200MODE = FALSE`,
`SET RESOLUTION = 600`, `SET ECONOMODE = ON|OFF`, `SET SOURCETRAY = AUTO|T1|T2|MANUAL`,
`SET MEDIATYPE = PLAIN`, `SET PAPER = LETTER|A4|…`, `SET PAGEPROTECT = AUTO`,
`SET ORIENTATION = PORTRAIT`, `ENTER LANGUAGE = PCL`; then `ESC E`, `ESC &l1X` (one copy) and, for
duplex models, `ESC &l2S`. The job ends with `ESC %-12345X@PJL`, `@PJL EOJ NAME="…"`,
`ESC %-12345X` and a newline. Note the spaces around `=`, unlike the colour models' PJL.

**Page.** PCL is only an envelope: `ESC *b1030m`, then blocks, then `1030M` and a form feed. A block
is `<n>w`, a zero byte, a line-count byte, and the encoded lines; `n` counts the two bytes after the
`w` as well as the line data. brlaser keeps a block's line data under 16350 bytes and starts a new
block every 64 lines; Brother's own driver is said to use 128.

**Line.** 1 bit per pixel, 1 = black. A line is either the single byte `0xFF` (entirely white) or an
edit count (at most 254) followed by that many edits, applied left to right against the previous
line; each edit starts `offset` bytes after the end of the previous one:

- substitute, `0b0ooooccc`: replace `c + 1` bytes with the literal bytes that follow;
- repeat, `0b1oonnnnn`: replace `n + 2` bytes with the single byte that follows.

A field at its maximum (15 / 7 for substitute, 3 / 31 for repeat) is extended by overflow bytes,
each added to the field, continuing while the byte is 255; offset overflow comes before count
overflow. The first line of a block is sent as one substitute covering the whole line, so a block
never depends on the one before it.

**Raster.** The printer places the raster at the top-left of its printable area. brlaser's margins
are 8 pt left, right and bottom and 16 pt top, and this driver uses the same; US Letter therefore
arrives from the macOS rasteriser as 4967 × 6400 pixels at 600 dpi.

**Unconfirmed on hardware with this driver:** everything. brlaser's users have run this format on
the HL-2140 for years, but this port has only been checked by decoding its own output.

## Page geometry

Brother's Linux driver uses a 12 pt (4.23 mm) unprintable margin on every edge of every size, and
renders at 600 dpi. One exception in Brother's PPD: the "DL Long Edge" envelope has 18 pt left and
right margins.
