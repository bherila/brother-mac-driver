import BrotherPDL
import CCUPS
import CUPSRaster
import Foundation

// CUPS filter: argv = job-id user title copies options [file]
// stdin (or file) = CUPS raster, stdout = printer data, stderr = "LEVEL: message" log lines.

func run() throws -> Int32 {
    let arguments = CommandLine.arguments
    guard arguments.count == 6 || arguments.count == 7 else {
        Log.error("Usage: rastertobrother job-id user title copies options [file]")
        return 1
    }

    Cancellation.install()

    var inputFD = STDIN_FILENO
    if arguments.count == 7 {
        inputFD = open(arguments[6], O_RDONLY)
        guard inputFD >= 0 else {
            throw FilterError("Unable to open raster file \(arguments[6]): \(String(cString: strerror(errno)))")
        }
    }
    guard let raster = RasterInput(fd: inputFD) else {
        throw FilterError("Unable to read raster stream")
    }

    let ppd = MarkedPPD(path: ProcessInfo.processInfo.environment["PPD"], jobOptions: arguments[5])
    if ppd == nil {
        Log.debug("No usable PPD in $PPD; using default options")
    }
    var options = JobOptions(ppd: ppd, jobTitle: arguments[3])

    // Job-level settings have to be known before the first byte goes out, so read ahead one header.
    var header = cups_page_header2_t()
    guard try raster.nextPage(&header) else {
        throw FilterError("No pages found")
    }
    if header.Duplex != CUPS_FALSE {
        options.duplex = header.Tumble != CUPS_FALSE ? .shortEdge : .longEdge
    }

    let backendName = ppd?.attribute("BRBackend") ?? "pclxl"
    Log.debug("backend=\(backendName) options=\(options)")
    switch backendName {
    case "pclxl":
        let backend = PCLXLBackend(options: options)
        try printJob(raster, firstHeader: header, options: options, with: backend)
    case "mono":
        let backend = BrotherMonoBackend(options: options)
        try printJob(raster, firstHeader: header, options: options, with: backend)
    case "xl2hb":
        // Brother's own filter stamps every job with the time it was made.
        var now = time(nil)
        var local = tm()
        localtime_r(&now, &local)
        options.jobTime = String(
            format: "%04d%02d%02d%02d%02d%02d", local.tm_year + 1900, local.tm_mon + 1, local.tm_mday,
            local.tm_hour, local.tm_min, local.tm_sec)
        let backend = XL2HBBackend(options: options)
        try printJob(raster, firstHeader: header, options: options, with: backend)
    default:
        throw FilterError("Unknown backend \"\(backendName)\" in PPD")
    }
    return 0
}

/// Streams every page of the raster through `backend` to stdout. `firstHeader` has already been read.
func printJob(
    _ raster: RasterInput, firstHeader: cups_page_header2_t, options: JobOptions, with language: some PDLBackend
) throws {
    var backend = BlankPageSkipper(language, enabled: options.skipBlankPages)
    var sink = Stdout.sink()
    try backend.beginJob(to: &sink)

    let endedEarly: Bool
    do {
        endedEarly = try sendPages(raster, firstHeader: firstHeader, with: &backend, to: &sink)
    } catch {
        // Whatever went wrong, earlier pages may already be in the printer: leave it at a job
        // boundary rather than inside an open session. If the pipe itself is gone these fail too.
        try? backend.endJob(to: &sink)
        try? sink.flush()
        throw error
    }

    try backend.endJob(to: &sink)
    try sink.flush()
    Log.debug("sent \(sink.bytesWritten) bytes")
    // A rasteriser that died upstream must not look like a job that printed in full.
    if endedEarly && !Cancellation.isCancelled {
        throw FilterError("Raster data ended early; the job is incomplete")
    }
    Log.info(Cancellation.isCancelled ? "Job cancelled." : "Ready to print.")
}

/// Returns true if the raster stopped part-way through a page.
func sendPages(
    _ raster: RasterInput, firstHeader: cups_page_header2_t, with backend: inout BlankPageSkipper<some PDLBackend>,
    to sink: inout BufferedSink
) throws -> Bool {
    var header = firstHeader
    var page = 0
    var row: [UInt8] = []
    repeat {
        page += 1
        let geometry = try PageGeometry(header: header)
        Log.info("Printing page \(page).")
        Log.debug(
            "page \(page): \(geometry.width)x\(geometry.height) \(geometry.dpi)dpi \(geometry.format) "
                + "sheet=\(geometry.sheetPoints.width)x\(geometry.sheetPoints.height)pt origin=\(geometry.origin.x),\(geometry.origin.y)")

        try backend.beginPage(geometry, to: &sink)
        if row.count != geometry.bytesPerRow {
            row = [UInt8](repeating: 0, count: geometry.bytesPerRow)
        }
        for _ in 0..<geometry.height {
            if Cancellation.isCancelled { return false }
            guard raster.readRow(&row) else {
                Log.debug("raster data ended early on page \(page)")
                return true
            }
            try row.withUnsafeBytes { try backend.writeRow($0, to: &sink) }
        }
        try backend.endPage(to: &sink)
        try sink.flush()
        if backend.skippedLastPage {
            Log.debug("page \(page) is blank and was left out")
        } else {
            Log.page(page)
        }
    } while try !Cancellation.isCancelled && raster.nextPage(&header)
    return false
}

do {
    exit(try run())
} catch where Cancellation.isCancelled {
    // CUPS signals the whole chain at once, so the rasteriser or the backend is often gone before
    // this filter looks at its flag, and the pipe to it fails first. That is what cancelling looks
    // like, not a fault: an ERROR line here would be left on the queue as the printer's status.
    Log.debug("while cancelling: \(error)")
    Log.info("Job cancelled.")
    exit(0)
} catch {
    Log.error("\(error)")
    exit(1)
}
