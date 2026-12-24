/// Reads an XL2HB job back into its settings and planes, for the tests and for `pxltool`.
extension XL2HBJob {
    public struct Decoded: Equatable, Sendable {
        public var settings: XL2HBSettings
        public var pages: [PlanarPage]
    }

    /// Whether `job` is XL2HB: its stream header follows directly on the PJL, near the start.
    public static func recognizes(_ job: [UInt8]) -> Bool {
        job.prefix(8192).firstRange(of: Array("\n) BROTHER XL2HB".utf8)) != nil
            || job.starts(with: Array(") BROTHER XL2HB".utf8))
    }

    public static func decode(_ job: [UInt8]) throws -> Decoded {
        let stream = try PCLXLReader.parse(job)
        guard stream.streamHeader.hasPrefix(") BROTHER XL2HB") else {
            throw PCLXLError.malformed("not an XL2HB stream: \(stream.streamHeader)")
        }
        var decoded = Decoded(settings: settings(fromPJL: stream.pjlHeader), pages: [])
        var page: XL2HBPage?
        var inImage = false
        for record in stream.operators {
            switch PCLXLOperator(rawValue: record.tag) {
            case .beginPage:
                page = try self.page(record)
                inImage = false
            case .beginImage:
                guard var described = page, !inImage else {
                    throw PCLXLError.malformed("BeginImage outside a page, or a second image on one")
                }
                let size = try imageSize(record)
                described.fine = size.fine
                described.paper = paper(described.paper.size, image: size)
                let empty = [[UInt8]](
                    repeating: [UInt8](repeating: 0, count: described.bytesPerRow), count: described.height)
                decoded.pages.append(PlanarPage(page: described, planes: [empty, empty, empty, empty]))
                inImage = true
            case .readImage:
                guard inImage, let last = decoded.pages.indices.last else {
                    throw PCLXLError.malformed("ReadImage outside an XL2HB image")
                }
                let described = decoded.pages[last].page
                let block = try self.block(record, of: described)
                for (index, row) in block.rows.enumerated() {
                    let line = described.bottomUp ? described.height - 1 - block.start - index : block.start + index
                    // In place: copying the page out and back would copy every plane for each block.
                    decoded.pages[last].planes[block.plane][line] = try block.codec
                        .decode(row[...], bytesPerRow: described.bytesPerRow)
                }
            case .endImage:
                inImage = false
            case .endPage:
                page = nil
            default:
                break
            }
        }
        guard !decoded.pages.isEmpty else { throw PCLXLError.malformed("XL2HB job without an image") }
        return decoded
    }

    private static func settings(fromPJL lines: [String]) -> XL2HBSettings {
        var settings = XL2HBSettings()
        if lines.contains("@PJL SET RENDERMODE=GRAYSCALE") {
            settings.colorMode = .mono
        } else if lines.contains("@PJL SET COLORADAPT=OFF") {
            settings.colorMode = .color
        }
        if lines.contains("@PJL SET LESSPAPERCURL=ON") { settings.improveOutput = .lessPaperCurl }
        if lines.contains("@PJL SET FIXINTENSITYUP=ON") { settings.improveOutput = .fixIntensity }
        settings.fine = lines.contains("@PJL SET APTMODE=ON4")
        settings.enhanceBlack = lines.contains("@PJL SET UCRGCRFORIMAGE=ON")
        let prefix = "@PJL SET JOBTIME = \""
        if let line = lines.first(where: { $0.hasPrefix(prefix) && $0.hasSuffix("\"") && $0.count > prefix.count }) {
            settings.jobTime = String(line.dropFirst(prefix.count).dropLast())
        }
        return settings
    }

    /// The page a `BeginPage` describes. Its paper's pixel size comes with the image and is left at 0.
    static func page(_ record: PCLXLOperatorRecord) throws -> XL2HBPage {
        let size: XL2HBPaper.Size
        switch (record[.mediaSize], record[.customMediaSize]) {
        case (.integer(let code)?, nil):
            guard let code = UInt8(exactly: code) else { throw PCLXLError.malformed("MediaSize \(code)") }
            size = .code(code)
        case (.bytes(let name)?, nil):
            size = .name(String(decoding: name, as: UTF8.self))
        case (nil, .integers(let custom)?) where custom.count == 2:
            size = .custom(width: custom[0], height: custom[1])
        default:
            throw PCLXLError.malformed("BeginPage without one readable paper size")
        }
        var page = XL2HBPage(paper: XL2HBPaper(size: size, width: 0, height: 0))
        guard let source = record[.mediaSource]?.intValue.flatMap(XL2HBPage.Source.init) else {
            throw PCLXLError.malformed("BeginPage without a MediaSource this format is known to use")
        }
        page.source = source
        guard case .bytes(let type)? = record[.mediaType] else {
            throw PCLXLError.malformed("BeginPage without a MediaType string")
        }
        page.mediaType = String(decoding: type, as: UTF8.self)
        switch (record[.simplexPageMode]?.intValue, record[.duplexPageMode]?.intValue) {
        case (0?, nil): page.duplex = .none
        case (nil, Int(longEdgeMode)?): page.duplex = .longEdge
        case (nil, Int(shortEdgeMode)?): page.duplex = .shortEdge
        default: throw PCLXLError.malformed("BeginPage without a sidedness this format is known to use")
        }
        switch record[.commentData]?.intValue {
        case nil: page.bottomUp = false
        case Int(bottomUpComment)?: page.bottomUp = true
        case let other?: throw PCLXLError.malformed("BeginPage CommentData \(other)")
        }
        return page
    }

    /// The stream carries the padded width and the declared height; the paper's own come from the
    /// table, if it has this paper at this size.
    static func paper(_ size: XL2HBPaper.Size, image: (width: Int, height: Int, fine: Bool)) -> XL2HBPaper {
        if let known = XL2HBPaper.byName.values.first(where: { $0.size == size }),
            XL2HBPage.pixelsPerRow(known.width, fine: image.fine) == image.width, known.declaredHeight == image.height {
            return known
        }
        return XL2HBPaper(size: size, width: image.width, height: image.height)
    }

    static func imageSize(_ record: PCLXLOperatorRecord) throws -> (width: Int, height: Int, fine: Bool) {
        // Brother writes both as uint16; anything outside that, or signed and negative, is a
        // damaged job, and must be refused before it sizes an allocation.
        let fine: Bool
        switch record[.colorDepth]?.intValue {
        case 0?: fine = false
        case 1?: fine = true
        case let other: throw PCLXLError.malformed("BeginImage ColorDepth \(other.map(String.init) ?? "missing")")
        }
        guard let width = record[.sourceWidth]?.intValue, let height = record[.sourceHeight]?.intValue,
            (1...65535).contains(width), XL2HBPage.pixelsPerRow(width, fine: fine) == width, (1...65535).contains(height)
        else { throw PCLXLError.malformed("BeginImage without a usable SourceWidth/SourceHeight") }
        return (width, height, fine)
    }

    static func block(
        _ record: PCLXLOperatorRecord, of page: XL2HBPage
    ) throws -> (plane: Int, start: Int, codec: XL2HBRowFormat, rows: [[UInt8]]) {
        guard let data = record.data, let plane = record[.commentData]?.intValue, (0..<4).contains(plane),
            let start = record[.startLine]?.intValue, let blockHeight = record[.blockHeight]?.intValue
        else { throw PCLXLError.malformed("ReadImage without its attributes") }
        let block = try XL2HBBlock.decode(data)
        // Both ends checked: a signed StartLine can be negative in a damaged job.
        guard block.codec == .forPlane(plane, fine: page.fine), block.bytesPerRow == page.bytesPerRow,
            block.rows.count == blockHeight, start >= 0, start + blockHeight <= page.height
        else { throw PCLXLError.malformed("XL2HB block disagrees with its ReadImage or the image") }
        return (plane, start, block.codec, block.rows)
    }
}

extension XL2HBJob.PlanarPage {
    /// The page's dots as 8-bit RGB, `pixelsPerRow` pixels across, each toner taking away its own
    /// component entirely. For looking at a job, not a picture of what a printer's toners look like.
    public func preview() -> [UInt8] {
        let width = page.pixelsPerRow, fine = page.fine
        var pixels = [UInt8](repeating: 0xFF, count: width * page.height * 3)
        pixels.withUnsafeMutableBufferPointer { pixels in
            for (plane, rows) in planes.enumerated() {
                // K darkens all three components; C, M and Y are planes 1 to 3, components 0 to 2.
                let components = plane == 0 ? 0..<3 : plane - 1..<plane
                for (y, row) in rows.enumerated() {
                    for (index, byte) in row.enumerated() where byte != 0 {
                        if fine {
                            for (half, amount) in [byte >> 4, byte & 15].enumerated() {
                                let left = UInt8(255 - Int(amount) * 255 / Int(XL2HBLevelCodec.solid))
                                for component in components {
                                    let at = (y * width + index * 2 + half) * 3 + component
                                    pixels[at] = min(pixels[at], left)
                                }
                            }
                            continue
                        }
                        for bit in 0..<8 where byte & 0x80 >> UInt8(bit) != 0 {
                            for component in components { pixels[(y * width + index * 8 + bit) * 3 + component] = 0 }
                        }
                    }
                }
            }
        }
        return pixels
    }

    /// Where these dots differ from the ones this driver makes of a raster page, or nil if nowhere.
    public func firstDifference(
        from pixels: [UInt8], geometry: PageGeometry, separation: XL2HBSeparation
    ) -> String? {
        // From the raster, not the job: of a paper outside the table a job only gives the padded width.
        let paper = XL2HBPaper.matching(nil, sheet: geometry.sheetPoints)
        guard paper.size == page.paper.size, paper.height == page.height else {
            return "the job is for paper \(page.paper.size), the raster for \(paper.size)"
        }
        var composer = XL2HBComposer(geometry: geometry, paper: paper, separation: separation, fine: page.fine)
        guard composer.bytesPerRow == page.bytesPerRow else {
            return "the image is \(page.bytesPerRow) bytes across, not \(composer.bytesPerRow)"
        }
        let blank = [UInt8](repeating: 0, count: page.bytesPerRow)
        let undeclared = page.paper.height - page.paper.declaredHeight
        return pixels.withUnsafeBytes { pixels in
            for line in 0..<page.height {
                let row = line - composer.firstLine
                // Off the raster, or off the declared image, which on a turned-round page is at the top.
                let outside = page.bottomUp ? line < undeclared : line >= page.paper.declaredHeight
                let difference: Int?
                if outside || !(0..<geometry.height).contains(row) {
                    difference = planes.firstIndex { $0[line] != blank }
                } else {
                    let source = UnsafeRawBufferPointer(
                        rebasing: pixels[row * geometry.bytesPerRow..<(row + 1) * geometry.bytesPerRow])
                    difference = composer.withPlanes(of: source, line: line) { expected in
                        (0..<4).first { plane in
                            if let expected { return !expected[plane].elementsEqual(planes[plane][line]) }
                            return planes[plane][line] != blank
                        }
                    }
                }
                if let difference { return "first difference on line \(line), plane \(difference)" }
            }
            return nil
        }
    }
}
