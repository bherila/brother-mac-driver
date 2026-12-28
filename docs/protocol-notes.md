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

This driver sends PCL XL to the first family, XL2HB to the second and the mono format to the third.
The first family takes XL2HB too, going by Brother's Linux drivers (below).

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

## XL2HB

Everything below was read out of Brother's own Linux filter for the HL-3140CW, by running it and
decoding what it produced. `scripts/xl2hb-reference.sh` reproduces any of it: it fetches the
driver package (checksum-pinned, nothing of Brother's is kept in this repository), runs a PPM
through the filter and blanks the `JOBTIME` line, which is the only part of the output that is not
a function of the input. Two runs of the same page are then byte-identical, so the filter answers
"what should these pixels encode to" exactly. It is a 32-bit x86 binary needing only libc and
libm, so it runs on a Linux x86 host with the 32-bit loader installed, or under `qemu-i386-static`.

`Sources/BrotherPDL/XL2HB/` writes the format as observed here. What goes into it — how much of each
toner a pixel gets, and which dots — is this project's own and described at the end of this section.
**No printer has been sent any of it.**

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

**The same filter serves the whole family.** Brother's Linux packages (version 1.1.2-1) for the
HL-3150CDW, HL-3170CDW, MFC-9130CW, MFC-9140CDN, MFC-9330CDW, MFC-9340CDW and DCP-9020CDW carry a filter
binary, a paper table and dither tables byte-identical to the HL-3140CW's (compared by checksum).
So what holds for one holds for all as far as the bytes go — including models that also have PCL XL,
which makes XL2HB a second way to reach an MFC-9330CDW.

`scripts/xl2hb-corpus.py` builds the pages used since: flat white, black, cyan, magenta, yellow,
red and 50% grey; a page of single runs, rectangles and rows built to separate the encoder's token
choices; and a page of halftoned gradients on every plane, colour blocks and isolated dots. That is
nine jobs, about 13 MB, 77,384 compressed rows, all at default settings. Another 49 keep a small
off-centre mark and change one setting each: all 24 papers in `paperinfij2`, all 12 media types, the
trays, both kinds of duplex, colour forced, grayscale, toner save, the output improvements, enhanced
black, three pages. This driver's code reads every one of those 58 to settings and planes and writes
them again as **the same bytes as Brother's filter, whole job, byte for byte** (`XL2HBReferenceTests`,
opt-in; how to run it is in the script). Four more are at "Fine" resolution, described with it below.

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

**`BeginImage`'s `CommentData`** does not depend on which planes carry ink:
`[0, 3, 1, 1, 5, 0, 4, 1034, 1, 5, 1, 4, 532, 1, 5, 2, 4, 532, 1, 5, 3, 4, 1034]`. In a grayscale job
the third number is 0 instead of 1, and nothing else changes.

**Settings.** One changed at a time, against the default job:

| Setting | What changes |
|---|---|
| Tray 1 | `MediaSource=1001`, as a uint16; automatic is 1 and manual 2, as ubytes |
| Media type | the `MediaType` string: `dRegular`, `dThin`, `dThick`, `dThick2` (thicker), `dRecycled`, `dEnvelopes`, `dEnvthin`, `dEnvthick`, `dGlossy`, `dPostcard`, `dLabel`. Bond is sent as `dTransparency`, although the filter also contains `dBond` |
| Labels | also `MediaSource=2`, even when Tray 1 was asked for |
| Colour, not automatic | `COLORADAPT=OFF` |
| Grayscale | `RENDERMODE=GRAYSCALE`, `COLORADAPT=OFF`, no `IMPROVEGRAY` or `UCRGCRFORIMAGE` line, only plane 0, `CommentData` as above |
| Toner save | nothing in the envelope, and `ECONOMODE` stays `OFF`: the dots themselves get sparser |
| Short-edge duplex | `DuplexPageMode=129` in place of `SimplexPageMode=0`, on both sides |
| Long-edge duplex | `DuplexPageMode=0` likewise; and on every second page `CommentData=16` as `BeginPage`'s first attribute, with **the lines sent last first** |
| Improve output | `LESSPAPERCURL=ON` or `FIXINTENSITYUP=ON`; the dots are the same |
| Improve gray | `IMPROVEGRAY=ON`, and grays are made of black toner alone. This driver always makes them that way, so it neither offers the setting nor sends the `ON` |
| Enhance black | `UCRGCRFORIMAGE=ON`, and solid black gets 0.38 C, 0.33 M and 0.33 Y underneath; dark grays do not change |
| Brightness, contrast, saturation, colour matching | nothing in the envelope, only the dots |
| Skip blank pages | the page is left out; in a two-sided job the next one takes its side |
| "Fine" resolution | `APTMODE=ON4`, `ColorDepth` 1 and rows of another kind: below |
| Copies | `PageCopies` *and* the pages repeated; not used here, CUPS repeats pages itself |
| Several pages | `BeginPage` to `EndPage` repeated inside one session. A blank page is an image with no blocks |

**Turned-round back pages.** On the back of a long-edge sheet, line *y* of the page goes out as line
*height − 1 − y*, each row still left to right. Turning a page round by 180° needs a mirror across as
well, so `CommentData=16` presumably asks the printer for that; the filter's own "reverse" option
sends the same 16 and the same order. **Interpretation, and job 32 of the visit kit is there to
settle it**: if it is wrong, the back page comes out mirrored.

**Papers.** `MediaSize` is PCL XL's number where there is one, else a string, and JIS B6 is sent as
`CustomMediaSize=[1276, 1820]` in tenths of a millimetre. The page origin is 100, 100 for all. The
table is `XL2HBPaper.byName`. For nine papers `SourceHeight` is 1 to 8 lines *less* than the raster the
filter is given (A4: 6812 lines in, 6808 declared). The filter still sends ink on those last lines, and
turns back pages round within the raster's height, not the declared one. This driver places pages
the same way but sends nothing outside the declared height.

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
  `dEnvthick`, `dPostcard`, `dLabel`, `dGlossy`, `dTransparency`; all but `dBond` have been seen in
  a job here.

### Not established

- Whether a printer accepts any of it, and what it does with `DuplexPageMode` 0 and 129 and with
  `CommentData=16`.
- Brother's colour path (its matching is named `Match Monitor`, `Vivid` and `None`) and the "CAPT"
  2400-dpi-class mode. They are not needed to print and are not reproduced.
- Why the symbols are 10 and 20 bits, what the 26988 limit is a limit of, and whether the plane
  order, the block sizes or the encoder's choices matter to the firmware or are only how Brother's
  filter happens to work. A different, valid encoding may well print; nothing here shows it.

Agreeing with Brother's encoder byte for byte is much better evidence than agreeing with our own
decoder, and it is still not a printer accepting a page. When a printer does take one of these
jobs, that shows it accepts the jobs it printed and nothing more — not that plane 0 must always be
sent, nor that another encoding would be refused. Record a hardware result against the model, the
firmware, the input, the captured job and what came out; a claim about what the format *requires*
needs a controlled comparison that separates the competing explanations.

### Toner and dots, as made by this driver

None of this comes from Brother, whose colour matching is compiled into its filter and whose dither
tables are its own files. It is a model with assumed constants, **not calibrated against any print**.

**Separation** (`XL2HBSeparation`). A colour's sRGB components are turned into reflectances and those
into dot areas with Yule and Nielsen's formula, assuming solid toner reflects 3% and n = 2. Neutral
pixels get black toner only; elsewhere black replaces equal parts of the other three increasingly as
the pixel gets darker or closer to neutral. No spot gets more than 2.4 layers' worth. Toner save puts
down three quarters of everything.

**"Fine"** (`XL2HBLevelCodec`). Still 600 pixels to the inch, but each carries one of nine amounts of toner
instead of a dot or none. Around the pixels little changes: `APTMODE=ON4`, `ColorDepth` 1, a width padded
to 8 pixels instead of 32, and method 12 with codec 0 in every block and in `BeginImage`'s
`CommentData`. Blocks are framed, ordered and closed at 26988 bytes as before. A row is read two pixels at
a time and sent as one-byte tokens. *a* and *b* are amounts, `.` is paper, `#` solid, and each pair of
characters one byte's worth of pixels:

| token | pixels | token | pixels |
|---|---|---|---|
| `10`–`17` | 1 to 8 of `..` | `18`–`1F` | 1 to 8 of `##` |
| `20`–`27`, `28`–`2F` | 1 or 2 of `..`, then *a*`#` | `30`–`37`, `38`–`3F` | 1 or 2 of `..`, then `.`*a* |
| `40`–`47` | `.`*a* | `48`–`7F` | *ab*, *a* not solid |
| `80`–`9F` | 1 to 4 of `##`, then *a*`.` | `A0`–`BF` | 0 to 3 of `..`, then *a*`.` |
| `C0`–`DF` | 0 to 3 of `##`, then `#`*a* | `E0`–`FF` | 1 to 4 of `##`, then *a*`#` |

The low three bits are the amount: 3, 1, 5, 0, 4, 2, 6, 7 from lightest to solid. In the last three rows
that follow solid (`80`, `C0`, `E0`) 0 is paper and the codes are one higher. Six smaller values repeat
tokens. A count follows, continued while it is 255, then the groups; the fixed tokens of a group are sent
once, the free ones for each:

| | `03` | `07` | `0F` | `09` | `0B` | `0D` |
|---|---|---|---|---|---|---|
| fixed + free tokens | 1 + 0 | 2 + 0 | 3 + 0 | 1 + 1 | 1 + 2 | 2 + 1 |
| groups for a count of 0 | 6 | 5 | 3 | 4 | 4 | 3 |

How this was established: the filter was given 1500 rows of paper, solid and gray runs, then the same
pixels split over 16 pages so that none had a neighbour. Those showed what each pixel is on its own, and
the first page decoded with the tables above to exactly that, on every row. Every token occurs in it but
`A7`, which would say the same as `C0`. When Brother's filter chooses a repeat was not worked out;
this driver takes the repeats that make the row shortest, so its fine jobs are not byte-identical. (`03`
is left alone below 12 groups, the fewest seen from Brother.) Written again by this driver, four reference
jobs (two full pages, grayscale, long-edge A4) decode to the same pixels in the same envelope: the page of
gradients in 1.35 MB where Brother's took 1.93, the three small ones within 3% either way. Solid ink lands
on the same pixels as in the 600 dpi job.

The order of the amounts is the one a pixel of Brother's screens goes through as a gray darkens. That they
are equal steps is an assumption. In a page of flat grays, about 96 in 100 part pixels had a solid one to
their right, so a part is presumably printed against the right edge.

**Adjustments.** Brightness, contrast and saturation run from -20 to 20 and act on the RGB values. Their
size follows Brother's, measured on flat patches: 20 of brightness moves a middle gray about 60 levels
there, and a step of contrast changes the slope by about a fiftieth. The curves are this driver's own
and leave black and paper where they are; Brother's shift and clip. "Vivid" and "None" are this
driver's reading of the words: 1.3 times the saturation, and no model of ink or paper at all.

**Screens** (`XL2HBScreen`). Clustered dots at 106 lines per inch and 45° for K, 95 at
18.4° and 71.6° for C and M, 120 at 0° for Y. All repeat every 40 pixels: that is how far back the copy
token reaches on all four planes, so an even tint costs a few bytes a line. "Fine" uses the same dots and
grades their left edges.

For a sense of where this stands, the share of dots printed for a gray, in a grayscale job:

| Gray (0 = black) | 32 | 64 | 96 | 128 | 160 | 192 | 224 | 240 |
|---|---|---|---|---|---|---|---|---|
| Brother's filter, measured | 0.84 | 0.78 | 0.72 | 0.60 | 0.51 | 0.37 | 0.23 | 0.15 |
| This driver | 0.96 | 0.87 | 0.75 | 0.62 | 0.47 | 0.32 | 0.16 | 0.08 |

Brother's is flatter: lighter in the shadows, heavier in the highlights. That is what a printer whose
dots close up when dark and drop out when light would need, so the first printed gray ramp is
expected to say whether this driver's curve should move the same way.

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

- `MediaType` is a byte array whose values the language leaves to the maker. Brother's for PCL XL are not
  known. The option sends the names XL2HB uses (`dThick`, `dEnvelopes`, …) as a guess, sits among the
  advanced options, and leaves the attribute out for plain paper, so an ordinary job does not depend on it.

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
`SET MEDIATYPE = PLAIN|THIN|THICK|THICKER|BOND|TRANS|ENV|ENV-THICK|ENV-THIN` (the list in brlaser
6's `brlaser.drv`), `SET PAPER = LETTER|A4|…`, `SET PAGEPROTECT = AUTO`,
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

**HL-2140 USB observation.** A physical printer reported `MDL:HL-2140 series` and `CMD:PJL,HBP`
to `pxltool usb-probe`. The macOS print queue selected the mono filter. A single 600 dpi Letter
calibration page on plain paper printed through that queue. On visual inspection the frame was there
on all four edges and the grey ramp had some streaks, whose cause is not known
([#11](https://github.com/bherila/brother-mac-driver/issues/11)). The margins have not been measured.
This print did not exercise raw USB sends, toner saving, manual feed, multi-page printing or
cancellation.

## Page geometry

Brother's Linux driver uses a 12 pt (4.23 mm) unprintable margin on every edge of every size, and
renders at 600 dpi. One exception in Brother's PPD: the "DL Long Edge" envelope has 18 pt left and
right margins.
