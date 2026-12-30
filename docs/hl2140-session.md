# HL-2140 hardware checklist

[v0.1](https://github.com/bherila/brother-mac-driver/releases/tag/v0.1) shipped after one
[600 dpi Letter calibration page](protocol-notes.md#brothers-host-based-mono-format-hl-2140-family)
printed through a macOS USB queue. All four frame edges were visible. The grey ramp had streaks
of unknown origin. Exact margins, fine detail and the remaining checks are still open.

**Already have that sheet?** You can check the four margins, type and grey steps in
[step 5](#5-measure-sheet-20) without printing again. Record these as queue observations.
Sheet 20 is the separate raw USB comparison and still needs its own measurements.

Allow about an hour with the printer for the full checklist. Report hardware results in
[#11](https://github.com/bherila/brother-mac-driver/issues/11) and raw USB results in
[#12](https://github.com/bherila/brother-mac-driver/issues/12). These also inform
[#20](https://github.com/bherila/brother-mac-driver/issues/20) (more mono models).

Work from the top. Each step says what it decides. Write the results in the table at the end, and
photograph every sheet next to its job number. A wrong result is as useful as a right one, as long
as it is written down.

## You need

- A Mac with Apple Silicon and macOS 26 or later, and an administrator password.
- The HL-2140 on a USB cable. Unplug any other Brother printer: the USB tools refuse to choose
  between two.
- US Letter plain paper in the tray, plus a few loose sheets for the manual feed slot.
- A ruler marked in millimetres, and a phone camera.
- The visit kit (step 0).

## 0. Get the kit

Choose one source and record the version or revision you tested.

- **Released kit.** Download `visit-kit.zip` and `SHA256SUMS` from
  [v0.1](https://github.com/bherila/brother-mac-driver/releases/tag/v0.1).
  Compare `shasum -a 256 visit-kit.zip` with the listed digest before unzipping.
- **Development kit.** On GitHub, open Actions → CI → the latest green run on `main` → Artifacts →
  `visit-kit`. Unzip it.
- **Build it.** In a checkout, run `scripts/make-visit-kit.sh` (needs Xcode 26). It writes
  `build/visit-kit/`.

Every job in the kit has already been decoded back to the pixels it came from, and checked by the
preflight, before it was packed. So a sheet that comes out wrong is the printer's answer, not a
broken file.

Open Terminal in the kit folder and run:

```sh
alias pxltool=/Library/Printers/BrotherOSS/bin/pxltool
```

(It works after step 1 installs it.)

## 1. Install (prints nothing)

Double-click the `.pkg` in the kit and follow Installer. You need administrator access.

The package is unsigned and has not been notarised. If macOS cannot verify the developer,
first check that you trust the download. After trying to open the package, go to **System
Settings → Privacy & Security** and choose **Open Anyway** for this package if offered.
See [Apple’s instructions](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac).
Record whether macOS asked for approval in [#15](https://github.com/bherila/brother-mac-driver/issues/15).

## 2. Free the USB connection (prints nothing)

macOS may already have a queue for this printer, from an earlier plug-in or another driver. A queue
and `pxltool` fight over the USB connection, so pause any queue first:

```sh
lpstat -v | grep -i brother
```

For each queue listed, pause it with `cupsdisable <queue-name>`, and resume it at the end with
`cupsenable <queue-name>`. Alternatively, delete it in System Settings → Printers & Scanners. Step 6
adds the printer back with this driver. Whether pausing is enough to free the connection is itself
one of #12's open questions, so if `usb-send` says it cannot open the printer, note it and delete the
queue instead.

## 3. What does the printer say it is? (prints nothing)

```sh
pxltool usb-probe --pjl yes | tee probe.txt
```

- **Expected:** `HL-2140 series reports languages: … - supported by this driver (mono backend)`.
  Write down the exact `MDL:` and `CMD:` text. The PPD assumes `MDL:HL-2140 series`, and if that is
  wrong, macOS will not pick this driver by itself.
- **Says "not supported", or another model:** carry on, and write down exactly what it reports.
- **PJL replies (`INFO ID`, `INFO CONFIG`, `INFO VARIABLES`):** a host-based printer may answer
  none of these. That is fine, and worth writing down. If it does answer, `probe.txt` lists every
  setting the firmware knows and the values it accepts. Look for `RAS1200MODE`, `SOURCETRAY`
  (`T1`? `TRAY1`?), `MEDIATYPE` (which values), `ECONOMODE` and `PAPER`. The driver's spellings come
  from brlaser and have never been checked against this firmware.

## 4. Raw jobs, straight over USB

These skip the print system entirely, so the only question is whether the printer accepts the bytes.

```sh
pxltool usb-send jobs/20-hl2140-baseline.prn
```

Each send ends by printing whatever came back from the printer. A host-based printer may send
nothing; write down whatever does appear.

| Job | What it is | What it decides |
|---|---|---|
| `20-hl2140-baseline` | Calibration page, Letter | Does the mono format print at all? |
| `21-hl2140-toner-save` | Same page, `ECONOMODE = ON` | Is it visibly lighter than 20? |
| `22-hl2140-tray-1` | Same page, `SOURCETRAY = T1` | Is that tray code accepted, or does the printer stop and ask for paper? |
| `23-hl2140-manual-feed` | Same page, `SOURCETRAY = MANUAL` | Does it wait for a sheet in the manual feed slot? Feed one. |
| `24-hl2140-ten-pages` | Ten pages, several MB | Do all ten come out, numbered 1 to 10, with no hang? The printer pauses to print while `usb-send` is still sending, which tests the stall and retry path in #12. |

If 20 prints nothing at all, or prints garbage, stop here and go to step 7. The rest depends on it.

## 5. Measure sheet 20

The frame on the HL-2140 pages is drawn exactly where this driver thinks the printable area ends:
8 pt (2.8 mm) in from the left, right and bottom edges, and 16 pt (5.6 mm) from the top. Ticks are
every quarter inch, with longer ticks every inch.

- **Edges:** measure from each paper edge to the outside of the frame line, in millimetres: top,
  bottom, left, right.
  - A side close to its expected figure means the driver's margin and placement are right on that
    side.
  - A side that is consistently off means the page is shifted. Note by how much, and in which
    direction.
  - A side of the frame missing altogether means the real margin there is wider than assumed.
    Measure to where the ticks start instead.
- **Fine detail:** check that the 0.12 pt hairline is there and unbroken, that the 6 pt text can be
  read, and that the 16 steps of the gray ramp can be told apart.
- **Orientation:** the page should be upright, with the heading at the top.

## 6. Through the print system

This is how the printer will be used from now on.

1. **Add it.** In System Settings → Printers & Scanners → Add Printer, select the HL-2140. Note
   whether **Use** shows `Brother HL-2140 series` by itself. If it does, the device ID matched the
   PPD. If it doesn't, choose it under Select Software and note that you had to.
2. **Print sheet 20 again.** From Preview, print `calibration-hl2140.pdf`. Compare it with sheet
   20; it should be identical.
3. **Toner Save.** Print the same file with Toner Save Mode on (in the print dialog, under Printer
   Features or Printer Options). Compare it with sheet 21.
4. **Cancel mid-job.** Print `calibration-hl2140-ten-pages.pdf`. After two or three pages come
   out, cancel the job from the queue window. The printer should stop within a page or so. Then
   print sheet 20 once more: it should come out normally. If the printer sits with its lights on
   and accepts nothing, note that, then switch it off and on.
5. **Unplug and replug.** While the printer is idle, unplug the USB cable, wait ten seconds and
   plug it back in. Print sheet 20: the queue should still work without being re-added.

## 7. Collect

```sh
bash collect-logs.sh
```

This writes a folder on the Desktop with serial numbers blanked. Then attach everything to
[#11](https://github.com/bherila/brother-mac-driver/issues/11): that folder (zipped), `probe.txt`,
the photos, and the table below. If you paused a queue in step 2, `cupsenable` it.

| Step | Result | Notes |
|---|---|---|
| 1 Install | Terminal / Open Anyway / failed | |
| 3 `MDL:` | | |
| 3 `CMD:` | | |
| 3 PJL replies | none / some (in probe.txt) | |
| 20 baseline | printed? looks right? | |
| 21 toner save | lighter than 20? | |
| 22 tray 1 | printed? asked for paper? | |
| 23 manual feed | waited for a sheet? | |
| 24 ten pages | all ten, numbered 1–10? any hang? | |
| 6.1 driver chosen automatically | yes / no | |
| 6.2 queue sheet same as 20 | | |
| 6.3 Toner Save from the dialog | | |
| 6.4 cancel mid-job | stopped? next job fine? | |
| 6.5 replug | queue still works? | |

Margins on sheet 20 (mm), expected top 5.6, others 2.8: top ____ bottom ____ left ____ right ____

## What the results change

This section is for whoever picks up the results.

- **All of 4, 5 and 6 correct.** Set `verified: true` for the HL-2140 in `PrinterModel.swift`, update
  the README's model table, and close #11 after recording the results.
- **Margins off.** Correct `margins` for the HL-2140 in `PrinterModel.swift`. The PPD and the
  calibration frame both follow from that one value.
- **`MDL:` differs.** Change the model's `name`, which the PPD's `1284DeviceID` is built from.
- **PJL spellings.** Whatever `INFO VARIABLES` shows goes into `docs/protocol-notes.md`, with where
  it came from. The Media Type option sends brlaser's `MEDIATYPE` values: compare them with what it lists.
- **`usb-send` and `usb-probe`.** Tick off each item in #12 that this session exercised.
