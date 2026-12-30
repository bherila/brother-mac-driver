# brother-mac-driver

An open-source, native macOS printer driver for Brother laser printers that Brother no longer
(or never) supported on current macOS — starting with the **MFC-9330CDW** colour family and the
**HL-2140** mono family.

Written in Swift. Targets Apple Silicon Macs running macOS 26 or later.

> **Early development.** A Brother HL-2140 printed a 600 dpi Letter calibration page
> over USB through the macOS print queue. The colour models still need hardware tests.

## Install from GitHub

**[Download the latest installer](https://github.com/bherila/brother-mac-driver/releases/latest)**
for Apple Silicon Macs running macOS 26 or later. You need an administrator account.
No Xcode, Command Line Tools, Homebrew or source checkout required.

1. Under **Assets**, download just the file ending in `.pkg`. Double-click it and follow Installer.
2. Turn on the printer, connect it to the Mac or network and allow USB access if prompted.
3. Open **System Settings → Printers & Scanners**. To add a printer, click **Add Printer,
   Scanner or Fax**, then select it. Under **Use → Select Software…**, choose your model
   labelled **brother-mac-driver** and click **Add**.

The package is unsigned and has not been notarised. If macOS cannot verify the developer,
first check that you trust the download. After trying to open the package, go to **System
Settings → Privacy & Security** and choose **Open Anyway** for this package if offered.
See [Apple’s instructions](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).

To update, install the newer package. Installer leaves your queues and default printer alone.
If a queue already uses a different driver, add a queue with this driver to try it.

## Check the printer

The installer includes optional Terminal commands. The first checks the queue without printing.
The second prints one greyscale calibration page. Load plain US Letter paper first.

```sh
/Library/Printers/BrotherOSS/scripts/printer.sh doctor
/Library/Printers/BrotherOSS/scripts/printer.sh test-print
```

If several queues use the driver, prefix either command with `QUEUE=your_queue_name`.
Both commands require a readable queue PPD and ignore the system default printer.
For USB printers, the check also looks for the device. If it is missing, check the cable and power,
unlock the Mac and allow the accessory when prompted. Network queues are checked locally only.

To remove the packaged driver, run the following command in Terminal, then remove any remaining
queues for this driver in Printers & Scanners.

```sh
/Library/Printers/BrotherOSS/scripts/uninstall.sh
```

## Build from source

For development, use Swift 6.2 or later on an Apple Silicon Mac running macOS 26 or later.
If needed, run `xcode-select --install` and wait for the developer tools to finish installing.

```sh
git clone https://github.com/bherila/brother-mac-driver.git
cd brother-mac-driver
make install
```

`make install` builds the driver, then asks for administrator access to copy it into
`/Library/Printers`. Add the printer as described [above](#install-from-github).
Use `make doctor` and `make test-print` from the checkout. Specify `QUEUE=name` to select
a queue or use `make test-print DRY_RUN=1` to check the setup without printing.

- **Build only** — run `make build` or just `make`. You can also run `sudo make install` directly.
  It builds as the user who invoked sudo.
- **Preview** — `make install DRY_RUN=1` builds and lists the files it would install.
- **Update** — from the same folder run `make update`. It looks up the latest release on GitHub, builds
  it from source and installs it if it is newer than what you have. It leaves your checkout and your
  print queues alone. `make update DRY_RUN=1` lists the files without installing them. For changes that
  are not in a release yet, run `git pull --ff-only && make install`.
- **Remove** — run `make uninstall`, then remove any remaining printer queues in Printers & Scanners.

If Swift reports an invalid manifest or does not recognise `.v26`, check that your command line
tools are up to date. With Xcode 26 or later installed in Applications, you can select it for
just this build with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer make install`.

## Is my printer supported?

Plug the printer in over USB and run:

```sh
/Library/Printers/BrotherOSS/bin/pxltool usb-probe      # after installing
.build/release/pxltool usb-probe                        # from a checkout
```

It reads what the printer reports about itself (nothing is printed) and says whether this driver
can drive it. Serial numbers are left out of the output, so it is safe to paste into an issue.
`scripts/probe-printer.sh` gathers the same facts with only the tools that ship with macOS.

| Model | Language | Status |
|---|---|---|
| MFC-9330CDW | PCL XL | untested on hardware |
| MFC-9340CDW, HL-3170CDW | PCL XL | untested on hardware; added because Brother lists the same PCL 6 emulation |
| HL-3140CW, HL-3150CDW, MFC-9130CW | XL2HB (Brother host-based colour) | untested on hardware, and the colours are uncalibrated |
| HL-2140 series | Brother host-based mono | USB calibration page printed. [Further tests](docs/hl2140-session.md) pending. |

Other Brother colour lasers that accept PCL XL (PCL 6) — the probe says so — should be easy to add.
Other colour models that only accept Brother's host-based XL2HB language may turn out to take what
the three above do; the probe says when a printer reports it.

## Print issues?

If a page comes out wrong, or not at all, please [open an issue](https://github.com/bherila/brother-mac-driver/issues/new).
These printers cannot be tested automatically, so a good report is often the only way to find and
fix a problem. You may be asked to print another page to check a fix.

**1. Rule out the printer.** Print its built-in test page (the printer's manual says how).
White lines, smudges or faint patches that show up there too usually come from the drum, toner or
fuser. No driver can fix those.

**2. Update and check the setup.** From the checkout:

```sh
git pull --ff-only && make install
make doctor
```

If you installed the package instead, check for a newer [release](https://github.com/bherila/brother-mac-driver/releases).

**3. Print a calibration page.** Load plain paper. For the HL-2140, run `make test-print`.
It sends one US Letter page. For a colour model, for another paper size or without a checkout,
make the page yourself:

```sh
/Library/Printers/BrotherOSS/bin/pxltool testpdf --out ~/Desktop/calibration.pdf --model HL-2140
```

Use your own model's name from [the table above](#is-my-printer-supported), and add `--size A4` for A4.
Open the file in Preview and print it at 100% scale.

**4. Photograph the sheet.** Lay it flat in even light and take one picture of the whole page, edges
included, and one close-up of the problem. Attach them as JPEG or PNG. Photos can record where they
were taken, so remove the location first.

**5. Collect the logs.** From the checkout, or from the unzipped `visit-kit.zip` of a release with
`bash collect-logs.sh`:

```sh
scripts/collect-logs.sh
```

This makes a folder on your Desktop and changes nothing else. Use an administrator account, because
others may not be able to read the print log. If the page never printed or the job stopped with an
error, turn on detailed logging first:

```sh
cupsctl --debug-logging
```

Print the page again and collect the logs again. Then turn it back off:

```sh
cupsctl --no-debug-logging
```

> **Look through the folder before you post it.** Issues are public. Serial numbers are blanked, but
> the files can still contain your account name, document names and network addresses. Remove
> anything you don't want to share, then compress the folder and attach the zip.

**6. Open the issue.** [Search the existing ones](https://github.com/bherila/brother-mac-driver/issues?q=is%3Aissue)
first. If yours is new, report one problem per issue and give it a title that says what is wrong,
such as "HL-2140: bottom of the page cut off on A4". Copy this into it:

```markdown
**Printer model:**
**Connection:** USB / network
**macOS version:**
**Driver version:** release number, or the output of `git rev-parse --short HEAD`
**App I printed from:**
**Paper size and type:**
**Print settings I changed:**

**What I expected:**
**What came out instead:**
**Does it happen every time?**
**Does the calibration page show it?**
**Does the printer's own test page show it?**
**Does it print correctly from another computer or driver?**

Attached: photo of the whole sheet, close-up, log folder (zipped)
```

If the problem only happens with one document, attach a PDF that shows it, as long as it holds
nothing private. A one-page example is best.

**Printer not in the table?** Open an issue with its model name and the output of
[`pxltool usb-probe`](#is-my-printer-supported), which leaves out the serial number.

## How it works

The driver is a classic CUPS driver: a PPD file per model plus one raster filter.

```
app → PDF → cgpdftoraster (macOS) → rastertobrother (this project) → USB / network backend
```

| Target | Role |
|---|---|
| `BrotherPDL` | Pure-Swift encoders for the printer languages (PCL XL, Brother's host-based mono format as documented by the brlaser project, and its host-based colour format XL2HB), the PPD generator, and readers for all three used to check the encoders. No CUPS dependency. |
| `rastertobrother` | The CUPS filter: reads CUPS raster, writes printer data. |
| `pxltool` | Developer tool: `dump` and `render` a print job, `compare` a job against the raster it came from, `check` a job against the printer language and this driver's own output rules, generate the `ppd` files, and draw a calibration `testpdf`. |
| `CCUPS`, `CCUPSShim` | Module map for the `libcups` that ships with macOS, and C wrappers for its PPD API (which Swift cannot call directly). |

Every setting is in the print dialog, under Printer Features or Printer Options: paper type, toner
save, skipping blank pages and, for the XL2HB models, "Fine" quality, paper curl and toner fixing, colour matching,
brightness, contrast, saturation and enhanced black. macOS builds that panel from the PPD; the driver
has no dialog plug-in of its own.

Colour pages are sent as RGB and neutral pages as grayscale, decided once per page, so black
text prints with black toner only. For XL2HB the driver itself turns the page into dots of four
toners, using a colour conversion and halftone screens of its own; neutral pixels are black toner
only there too. See [docs/protocol-notes.md](docs/protocol-notes.md) for what
is known about the printers' languages and what still needs confirming on hardware.

## Building and testing

```sh
make build
make test
scripts/e2e-test.sh     # PDF → macOS rasteriser → filter → decode → pixel compare, plus cupstestppd
scripts/test-queue.sh   # after installing: print through the real print system into a fake printer
```

`scripts/make-visit-kit.sh` builds what a first session with a real printer needs — the installer,
numbered ready-made jobs that each answer one question, a log collector and
[a checklist](docs/hardware-visit.md). `pxltool usb-send` sends such a job straight to a Brother
printer over USB, with no print queue involved, and shows what the printer says back.

`test-queue.sh` creates a temporary queue pointed at a listener on localhost, prints a calibration
page to it, and decodes and checks what the print system actually sent. It needs the driver
installed and an administrator account, and removes the queue again when it finishes. CI runs it
for every model, on a runner with no printer attached.

`pxltool check <job>` is the preflight: it reads a finished job and reports what a printer would
reject — attributes of the wrong type, operators out of order, a protocol class that does not
match the compression, PJL a Brother printer does not spell that way, images that fall off the
sheet. Pixel comparison cannot see any of that, and on a printer it comes back as
`PCL XL error … Operator: …` and a sheet that never prints. Every job the end-to-end test and the
visit kit produce is checked this way.

CI uses Xcode 26. [AGENTS.md](AGENTS.md) has the conventions, what each check covers,
and how to run the unit tests on a machine without macOS.

## Releasing

`scripts/make-pkg.sh` builds a local installer. CI also uploads an unsigned
`brother-mac-driver-pkg` artifact. macOS may block downloaded unsigned installers.
The [source installation](#build-from-source) above needs no downloaded package.

Set `driverVersion` in `Sources/BrotherPDL/PPDGenerator.swift`, merge, then push a tag `v<version>`.
The release workflow refuses a tag that disagrees with that version, runs the tests and the
end-to-end check, and opens a **draft** release with the unsigned package, visit kit and
`SHA256SUMS`. It downloads and verifies the assets, installs the downloaded package, tests
the bundled tools with a temporary queue and uninstalls the driver on the hosted Mac.
Check that the workflow succeeded before publishing. For a signed release, rebuild the
package and kit with the signing variables in `scripts/make-pkg.sh`, regenerate the checksums
and verify the replacement assets before publishing.

## Licence

GPL-2.0-or-later. See [LICENSE](LICENSE).

The mono-laser line and block encoding is a Swift port of the encoder in
[brlaser](https://github.com/pdewacht/brlaser) (Copyright 2013 Peter De Wachter, GPL-2.0-or-later),
which worked the format out.

This project is not affiliated with or endorsed by Brother Industries, Ltd.
