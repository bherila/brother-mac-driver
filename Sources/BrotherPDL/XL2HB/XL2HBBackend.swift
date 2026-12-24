/// XL2HB for Brother's host-based colour lasers (HL-3140CW and relatives): the host separates the
/// page into four toners and halftones it, and the printer gets finished dots.
///
/// The format is written the way Brother's own Linux filter writes it, checked byte for byte
/// against that filter given the same dots; the dots are this project's own (`XL2HBSeparation`,
/// `XL2HBScreen`). **No printer has been sent one of these jobs.**
public struct XL2HBBackend: PDLBackend {
    private let options: JobOptions
    private let separation: XL2HBSeparation
    private var jobOpen = false
    private var pagesStarted = 0

    private var composer: XL2HBComposer?
    private var image = XL2HBImageEncoder(bytesPerRow: 0)
    /// The next image line to send, and the next raster row to arrive.
    private var line = 0
    private var rasterRow = 0
    /// The image lines that end up inside the height `BeginImage` declares.
    private var declared = 0..<0

    public init(options: JobOptions) {
        self.options = options
        separation = XL2HBSeparation(mono: options.colorMode == .mono, tonerSave: options.tonerSave)
    }

    public mutating func beginJob(to sink: inout some ByteSink) throws {
        let settings = XL2HBSettings(colorMode: options.colorMode, jobTime: options.jobTime)
        try sink.write(XL2HBJob.pjlHeader(settings) + XL2HBJob.sessionHeader)
        jobOpen = true
    }

    public mutating func beginPage(_ geometry: PageGeometry, to sink: inout some ByteSink) throws {
        precondition(jobOpen && composer == nil, "beginPage outside a job or inside a page")
        guard geometry.format != .black1 else {
            throw PCLXLError.unsupported("XL2HB backend needs 8-bit gray or RGB raster")
        }
        guard geometry.dpi == 600 else {
            throw PCLXLError.unsupported("XL2HB backend is fixed at 600 dpi, got \(geometry.dpi)")
        }

        var page = XL2HBPage(paper: .matching(options.media, sheet: geometry.sheetPoints))
        page.mediaType = options.mediaType.xl2hbName
        switch options.inputSlot {
        // Brother's filter takes labels from the manual slot whatever tray was asked for.
        case _ where options.mediaType == .label: page.source = .manual
        case .auto: page.source = .auto
        case .tray1: page.source = .tray1
        case .manual: page.source = .manual
        case .tray2: throw PCLXLError.unsupported("XL2HB backend has no code for a second tray")
        }
        switch options.duplex {
        case .none: page.duplex = .none
        case .shortEdge: page.duplex = .shortEdge
        case .longEdge:
            page.duplex = .longEdge
            page.bottomUp = !pagesStarted.isMultiple(of: 2)
        }
        try sink.write(XL2HBJob.pageHeader(page, mono: options.colorMode == .mono))

        let composer = XL2HBComposer(geometry: geometry, paper: page.paper, separation: separation)
        image = XL2HBImageEncoder(bytesPerRow: page.bytesPerRow, bottomUp: page.bottomUp)
        line = 0
        rasterRow = 0
        let height = page.height, declaredHeight = page.paper.declaredHeight
        declared = page.bottomUp ? height - declaredHeight..<height : 0..<declaredHeight
        while line < min(composer.firstLine, page.height) {
            try image.writeBlankLine(to: &sink)
            line += 1
        }
        self.composer = composer
        pagesStarted += 1
    }

    public mutating func writeRow(_ row: UnsafeRawBufferPointer, to sink: inout some ByteSink) throws {
        guard var composer else { preconditionFailure("writeRow outside a page") }
        self.composer = nil  // keep `composer` uniquely referenced while it is mutated
        defer { self.composer = composer }
        defer { rasterRow += 1 }
        // Rows above or below what the image covers have nowhere to go.
        guard rasterRow + composer.firstLine >= 0, line < composer.paper.height else { return }
        try composer.withPlanes(of: row, line: line) { planes in
            if let planes, declared.contains(line) {
                try image.writeLine(planes, to: &sink)
            } else {
                try image.writeBlankLine(to: &sink)
            }
        }
        line += 1
    }

    public mutating func endPage(to sink: inout some ByteSink) throws {
        guard let composer else { preconditionFailure("endPage outside a page") }
        // The bottom-up side of a sheet starts from the image's last line, so every line has to exist.
        while line < composer.paper.height {
            try image.writeBlankLine(to: &sink)
            line += 1
        }
        try image.finish(to: &sink)
        try sink.write(XL2HBJob.pageTrailer)
        self.composer = nil
    }

    public mutating func endJob(to sink: inout some ByteSink) throws {
        guard jobOpen else { return }
        jobOpen = false
        // Mid-page there is no valid way to close the session, so leave the language: as with the
        // PCL XL backend, the partial page is given up to the UEL rather than finished as if whole.
        try sink.write(composer == nil ? XL2HBJob.trailer : PJL.uel)
        composer = nil
    }
}
