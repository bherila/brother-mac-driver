# Working on this repository

Notes for anyone — person or agent — making changes here. The README says what the driver is and
how to use it; this says how the work is done.

## The one thing to keep straight

**The HL-2140 printed one calibration page through a macOS queue.** The remaining hardware
checks are in [docs/hl2140-session.md](docs/hl2140-session.md). A software round trip checks
that the output decodes back to the input pixels. It cannot establish what a printer accepts.

So: never write, in a commit message, a comment, the README or an issue, that something "works",
"is confirmed" or "is verified" on hardware. Say what was actually checked and how. Facts about
the printers' languages belong in [docs/protocol-notes.md](docs/protocol-notes.md), each with
where it came from, and anything unconfirmed says so there. `PrinterModel.verified` is false for
every model and stays false until a sheet with that model's name on it comes out of a printer.

[Issue #25](https://github.com/bherila/brother-mac-driver/issues/25) is the roadmap; the
`needs-hardware` label marks what cannot be settled from here.

## Layout

| Path | What lives there |
|---|---|
| `Sources/BrotherPDL` | The printer languages: PCL XL, Brother's host-based mono format and its host-based colour format XL2HB, their readers, their validators, the PPD generator, the media table. Pure Swift, no CUPS, almost no Foundation — which is what makes it testable anywhere. |
| `Sources/rastertobrother` | The CUPS filter. CUPS raster in, printer bytes out. Everything CUPS-shaped lives here. |
| `Sources/pxltool` | Developer tool: `dump`, `render`, `compare`, `check`, `ppd`, `testpdf`, `usb-probe`, `usb-send`, `redact`. |
| `Sources/CCUPS`, `Sources/CCUPSShim` | The system `libcups` and C wrappers for its PPD API, which Swift cannot call directly. |
| `Sources/CUPSRaster` | Reading a CUPS raster header into a `PageGeometry`. Shared by the filter and `pxltool`, so the two cannot disagree about where on the sheet a page's pixels belong. |
| `scripts/` | Install, uninstall, package, and the checks below. |
| `docs/` | What is known about the printers, and the hardware-visit checklist. |

`BrotherPDL` must not gain a CUPS dependency, and the CUPS-facing targets must not grow encoding
logic. That split is what keeps the encoders unit-testable.

## Building and checking

```sh
swift build -c release
swift test                 # unit tests, no system dependencies
shellcheck scripts/*.sh    # CI fails on style findings too, not just errors
scripts/e2e-test.sh        # PDF → the system rasteriser → the filter → decode → pixel compare
scripts/raster-header-test.py    # the independent raster header reader, including what it must refuse
scripts/capture-mono-headers.sh  # the mono raster header for every offered paper, 600 and 300 dpi
scripts/make-visit-kit.sh  # builds the installer, the ready-made jobs, and checks every one
scripts/pkg-test.sh <pkg>  # inspect the built installer without installing anything
scripts/test-queue.sh      # after installing: print through the real print system into a listener
scripts/ppd-identity-test.sh  # the queue test's PPD identity check, against fake PPDs; runs anywhere
scripts/capture-listener-test.py  # the queue test's fake printer; runs anywhere
scripts/update-test.py     # make update, against local repositories; runs anywhere
scripts/filter-failure-test.py <rastertobrother>  # cancelled and broken jobs; part of e2e-test.sh
```

`shellcheck` runs in CI and fails the build on findings it only calls "style", so a script change
that has not been through it is a red build waiting to happen. It installs anywhere
(`brew install shellcheck`, `apt-get install shellcheck`, `pip install shellcheck-py`), needs no
macOS, and takes a second — there is no reason to leave it to CI.

Needs macOS with Xcode 26 or later. CI runs all of it on `macos-26`, plus a second job that
installs the driver, prints through a real CUPS queue for every model PPD, and uninstalls again.

### Working on a machine without macOS

`BrotherPDL` and its tests are plain Swift, so they build and run on Linux even though the package
declares a macOS platform. Point a throwaway package at the same directories:

```sh
mkdir -p /tmp/shadow/Sources /tmp/shadow/Tests
ln -s "$PWD/Sources/BrotherPDL" /tmp/shadow/Sources/BrotherPDL
ln -s "$PWD/Tests/BrotherPDLTests" /tmp/shadow/Tests/BrotherPDLTests
cat > /tmp/shadow/Package.swift <<'EOF'
// swift-tools-version: 6.1
import PackageDescription
let package = Package(name: "shadow", targets: [
    .target(name: "BrotherPDL"),
    .testTarget(name: "BrotherPDLTests", dependencies: ["BrotherPDL"]),
])
EOF
(cd /tmp/shadow && swift test)
```

That covers the encoders, the readers, the validators, the media table and the PPD generator —
most of the code. The filter builds the same way against Linux's own libcups (`libcups2-dev`): link
`BrotherPDL`, `CCUPS`, `CCUPSShim`, `CUPSRaster` and `rastertobrother` into a second throwaway
package, copy those five targets from the repository's `Package.swift`, and leave out `platforms`.
`scripts/filter-failure-test.py` then runs against the result. That is Linux's CUPS and not Apple's,
so CI still has the last word. `pxltool` needs IOKit and is only built there.

An older toolchain may need a slow-to-type-check test file excluded; the package above is a scratch
file, so exclude it there and never in the repository's own `Package.swift`.

## What each check is for

- **`swift test`** — the encoders and everything around them, including the preflight validators.
- **`scripts/e2e-test.sh`** — the real macOS rasteriser and the real filter binary, then the output
  decoded and compared pixel for pixel with the raster that produced it. Also the failure paths: a
  raster that stops mid-page, a page the backend must refuse, a non-blocking stdout.
- **`scripts/filter-failure-test.py`** — what the filter does when its surroundings go away: a
  cancelled job, a rasteriser that dies between pages, a backend or a log that closes. It checks the
  exit status, the log lines CUPS shows the user, and that the job already sent was closed. The
  rasters are synthetic, so it needs only the filter binary; `e2e-test.sh` runs it.
- **`scripts/capture-mono-headers.sh`** — the evidence behind the mono row-width check. For every
  paper the HL-2140 PPD offers, at 600 dpi and (through a test-only copy of the PPD) at 300 dpi, it
  records the first page header the macOS rasteriser produces and the PJL the filter declares.
  The header is read by `scripts/raster-header.py`, which shares no code with the driver, so the
  numbers are not the validator agreeing with itself. It reads CUPS raster versions 2 and 3 only
  and refuses anything else rather than guess; `scripts/raster-header-test.py` holds it to that,
  runs anywhere with Python 3, and needs no macOS. The result is recorded in
  `Tests/Fixtures/mono-raster-headers.tsv`, which `MonoRasterHeaderFixtureTests` asserts the
  width helper against; CI re-captures with `--check` and fails if the rasteriser, the PPD or the
  paper list has moved away from it. When a width expectation changes, it has to be because the
  rasteriser was shown to produce something different — not because the helper did. To update
  the fixture, take the table from that CI step's log, not from a local edit.
- **`pxltool check`** — the preflight: what pixel comparison cannot see (attribute types, operator
  nesting, protocol class, PJL spellings, block framing, images falling off the sheet). It sorts
  what it finds into three kinds, because they are answerable by different evidence and conflating
  them was a real bug: **protocol** (the job breaks the language, so a printer may reject it),
  **policy** (legal, but not what this driver means to emit — an image clipped off the sheet is
  legal PCL XL and still a bug here), and **coverage** (a check that was not made, which is a
  claim about the validator rather than the job). It fails on protocol findings by default, and on
  policy ones too with `--fail-on policy`, which is what the e2e test, the visit kit and the queue
  test use — those jobs are ours, so our own rules apply to them. A capture from another driver is
  judged by the language alone.

  Rules asserted as protocol violations need a source in the language, not just a reading of what
  this driver happens to do. `docs/protocol-notes.md` is where that source is recorded.
- **`scripts/test-queue.sh`** — cupsd itself: the filter run the way CUPS runs it, the options a
  print dialog sets, and the bytes that reach the backend. `PPD_SOURCE=installed` builds the queue
  from the PPD the installer put in `/Library/Printers`, chosen by the model name cupsd indexed —
  the way System Settings does it — so the file under test is the one a user gets. CI runs every
  model that way. The printer at the other end is `scripts/capture-listener.py`, which keeps waiting
  through connections that send nothing; `nc -l` does not, and a run on `main` failed with
  it gone and nothing captured (what connected was never established; the listener now logs it).

A change to an encoder that no check notices is a change without evidence. Add the check.

`scripts/xl2hb-reference.sh` is not a check but a source of evidence: it runs Brother's own Linux
filter as a byte-exact reference for XL2HB ([#21](https://github.com/bherila/brother-mac-driver/issues/21)),
which is how the facts in `docs/protocol-notes.md` about that format were established. It needs a
Linux x86 host and so is deliberately outside CI. `scripts/xl2hb-corpus.py` drives it over full-size
synthetic pages and every setting this driver offers; with `XL2HB_REFERENCE_DIR` pointing at its
output, `XL2HBReferenceTests` reads every job, writes it again with `Sources/BrotherPDL/XL2HB/` and
requires Brother's bytes back exactly. **Run it after any change to how that format is written**: CI
only runs the fixed vectors in `XL2HBTests`, taken from the same filter.

What the reference cannot answer for is the colour. `XL2HBSeparation` and `XL2HBScreen` are this
project's own on purpose — Brother's matching is compiled into its filter and its screens are its
own files, and neither may be copied in. `pxltool compare` therefore re-derives the dots of an XL2HB
job with the driver's own code: that shows the job carries what was meant, where it was meant, and
nothing about whether the colours are good. Only a printed page can say that.

## Conventions

- Comments say **why**, not what. A comment that restates the code is noise; one that records a
  constraint, a source, or a mistake not to repeat again is worth having.
- British spelling in prose and comments (colour, rasteriser, behaviour). Identifiers follow the
  platform: `colorSpace` is a PCL XL attribute name, not a spelling choice.
- Every magic number in the printer languages has a source, named in a comment or in
  `docs/protocol-notes.md`.
- Keep line length near 120 columns, the format the existing files use.
- The mono encoder is a port of [brlaser](https://github.com/pdewacht/brlaser) (GPL-2.0-or-later).
  The whole project is GPL-2.0-or-later because of it; keep the attribution intact.

## Review

Pull requests get an automatic security review, and a general code review on request:

- Comment **`@codex review`** on the pull request to ask for the code review. It has to be asked
  for each time; it does not run by itself.
- The security review runs automatically. It frequently fails with a **quota error** — that is
  expected, and it does not usually affect the code review. Do not treat a security review quota
  error as a problem with the change.
- The code review has a separate limit and can run out too, answering `@codex review` with "you
  have reached your Codex usage limits for code reviews" instead of findings. A review that cannot
  run is not a clean review: say so rather than reading the silence as approval, and leave the
  request standing until someone tops the account up.

Address review findings or say why not. The encoders in `Sources/BrotherPDL/PCLXL/` and
`Sources/BrotherPDL/Mono/` were merged before an external reviewer was connected to this
repository and have had one pass of local review only; a second pair of eyes on them is welcome
([#24](https://github.com/bherila/brother-mac-driver/issues/24)).

## Releasing

Set `driverVersion` in `Sources/BrotherPDL/PPDGenerator.swift`, merge, then push a tag `v<version>`.
The release workflow refuses a tag that disagrees with that version and opens a draft release.
`make update` offers a release once the draft is published. It takes only a tag that is on `main`,
in the form `v1.2` or `v1.2.3`.
