/// Checks a finished XL2HB job without a printer, as `PCLXLValidator` does for PCL XL.
///
/// There is no specification to check against, so the two kinds of finding are drawn differently
/// here. An error means the job contradicts itself: a block whose length, checksum or rows do not
/// add up, lines outside the image, an operator out of place. No reader could make sense of it. A
/// policy warning means it says something Brother's own filter was never seen to say
/// (`docs/protocol-notes.md`), which a printer may or may not mind. Neither is a printer's verdict.
public enum XL2HBValidator {
    public static func check(job bytes: [UInt8]) -> [PDLFinding] {
        var scan = Scan()
        scan.framing(bytes)
        do {
            let stream = try PCLXLReader.parse(bytes)
            scan.pjl(stream)
            for record in stream.operators { scan.visit(record) }
            scan.finish()
        } catch {
            scan.findings.append(.error("parse", "the job does not parse as XL2HB: \(error)"))
        }
        return scan.findings.sorted { ($0.offset ?? 0, $0.rule) < ($1.offset ?? 0, $1.rule) }
    }

    /// Every `@PJL SET` variable Brother's filter was seen to send, with the values it was seen to
    /// give it. JOBTIME is checked separately, being a time.
    static let pjlValues: [String: Set<String>] = [
        "ECONOMODE": ["OFF"], "RENDERMODE": ["COLOR", "GRAYSCALE"], "COLORADAPT": ["ON", "OFF"],
        "LESSPAPERCURL": ["ON", "OFF"], "FIXINTENSITYUP": ["ON", "OFF"], "APTMODE": ["OFF", "ON4"],
        "IMPROVEGRAY": ["ON", "OFF"], "UCRGCRFORIMAGE": ["ON", "OFF"], "RESOLUTION": ["600"],
    ]

    /// What each operator carries, and as which data type. `BeginPage` has alternatives, which are in
    /// `pageAttributes`; whether it has the ones it needs is checked by reading it.
    static let attributes: [PCLXLOperator: [PCLXLAttribute: PCLXLDataTag]] = [
        .beginSession: [.measure: .ubyte, .unitsPerMeasure: .uint16XY],
        .openDataSource: [.sourceType: .ubyte, .dataOrg: .ubyte],
        .setPageOrigin: [.pageOrigin: .sint16XY],
        .beginImage: [
            .colorMapping: .ubyte, .colorDepth: .ubyte, .sourceWidth: .uint16, .sourceHeight: .uint16,
            .destinationSize: .uint16XY, .commentData: .uint16Array, .pageCopies: .uint16,
        ],
        .readImage: [.startLine: .uint16, .blockHeight: .uint16, .compressMode: .ubyte, .commentData: .uint16],
        .endImage: [:], .endPage: [.pageCopies: .uint16], .closeDataSource: [:], .endSession: [:],
    ]

    static let pageAttributes: [PCLXLAttribute: Set<PCLXLDataTag>] = [
        .commentData: [.ubyte], .orientation: [.ubyte], .mediaSource: [.ubyte, .uint16],
        .mediaSize: [.ubyte, .ubyteArray], .customMediaSize: [.uint16XY], .customMediaSizeUnits: [.ubyte],
        .mediaType: [.ubyteArray], .simplexPageMode: [.ubyte], .duplexPageMode: [.ubyte],
    ]

    /// Values that were the same in every job Brother's filter made. The session's units are what makes the
    /// image 600 pixels to the inch: with others it would be another size, elsewhere on the sheet, and
    /// still the same dots, so comparing pixels does not notice.
    static let constants: [PCLXLOperator: [PCLXLAttribute: PCLXLValue]] = [
        .beginSession: [.measure: .integer(0), .unitsPerMeasure: .integers([600, 600])],
        .openDataSource: [.sourceType: .integer(0), .dataOrg: .integer(1)],
        .beginPage: [.orientation: .integer(0)],
        .beginImage: [.colorMapping: .integer(0), .pageCopies: .integer(0)],
        .endPage: [.pageCopies: .integer(0)],
    ]
}

private struct Scan {
    var findings: [PDLFinding] = []
    private var grayscale = false
    private var fine = false

    /// The operators that may come next.
    private var expected: Set<PCLXLOperator> = [.beginSession]
    private var pages = 0
    private var page: XL2HBPage?
    /// The first line each plane may still send: blocks go down the image.
    private var nextLine = [0, 0, 0, 0]
    /// Reported once a page: a systematic fault would otherwise be reported thousands of times.
    private var reported: Set<String> = []

    mutating func framing(_ bytes: [UInt8]) {
        if !bytes.starts(with: PJL.uel) {
            findings.append(.warning("framing", "the job does not open with a UEL", at: 0))
        }
        if !bytes.suffix(PJL.uel.count).elementsEqual(PJL.uel) {
            findings.append(
                .error("framing", "the job does not end with a UEL: the printer is left inside it", at: bytes.count))
        }
    }

    mutating func pjl(_ stream: PCLXLStream) {
        if stream.streamHeader != XL2HBJob.streamHeader {
            findings.append(.warning("stream-header", "the stream header is \(stream.streamHeader), not \(XL2HBJob.streamHeader)"))
        }
        if stream.pjlHeader.last != "@PJL ENTER LANGUAGE=XL2HB" {
            findings.append(.error("pjl-enter-language", "the PJL does not end with @PJL ENTER LANGUAGE=XL2HB"))
        }
        let prefix = "@PJL SET "
        var seen: Set<String> = []
        for line in stream.pjlHeader.dropLast() where line != "@PJL " && line != "@PJL" {
            guard line.hasPrefix(prefix), let equals = line.firstIndex(of: "=") else {
                findings.append(.warning("pjl", "Brother's filter does not send this line: \(line)"))
                continue
            }
            func trimmed(_ text: Substring) -> String { text.split(separator: " ").joined(separator: " ") }
            let name = trimmed(line[line.index(line.startIndex, offsetBy: prefix.count)..<equals])
            let value = trimmed(line[line.index(after: equals)...])
            if !seen.insert(name).inserted { findings.append(.warning("pjl", "\(name) is set twice")) }
            if name == "RENDERMODE" { grayscale = value == "GRAYSCALE" }
            if name == "APTMODE" { fine = value == "ON4" }
            if name == "JOBTIME" {
                if !value.hasPrefix("\"") || !value.hasSuffix("\"") || !value.dropFirst().dropLast().allSatisfy(\.isNumber) {
                    findings.append(.warning("pjl", "JOBTIME is \(value), not a quoted number"))
                }
            } else if XL2HBValidator.pjlValues[name]?.contains(value) != true {
                findings.append(.warning("pjl", "Brother's filter was not seen to send \(name)=\(value)"))
            }
        }
        if !seen.contains("RENDERMODE") {
            findings.append(.warning("pjl", "RENDERMODE is not set, so whether the job is in colour is not said"))
        }
    }

    mutating func visit(_ record: PCLXLOperatorRecord) {
        guard let op = PCLXLOperator(rawValue: record.tag), op == .beginPage || XL2HBValidator.attributes[op] != nil else {
            findings.append(.warning("operator", "Brother's filter does not use operator \(record.tag)", at: record.offset))
            return
        }
        if !expected.contains(op) {
            findings.append(.error("nesting", "\(op) where \(names(expected)) should be", at: record.offset))
        }
        if let allowed = XL2HBValidator.attributes[op] { attributes(of: record, op, allowed) }
        for (attribute, value) in XL2HBValidator.constants[op] ?? [:] {
            guard let found = record[attribute] else {
                // Missing is already reported for the operators in `attributes`.
                if op == .beginPage { findings.append(.error("attribute", "\(op) has no \(attribute)", at: record.offset)) }
                continue
            }
            if found != value {
                findings.append(.warning("constant", "\(op) sends \(attribute) as \(found), not \(value)", at: record.offset))
            }
        }

        switch op {
        case .beginSession: expected = [.openDataSource]
        case .openDataSource, .endPage:
            expected = [.beginPage, .closeDataSource]
            page = nil
        case .beginPage:
            beginPage(record)
            expected = [.setPageOrigin]
        case .setPageOrigin:
            if record[.pageOrigin]?.intArray != [XL2HBPaper.origin, XL2HBPaper.origin] {
                findings.append(.warning("page-origin", "the page origin is not 100, 100", at: record.offset))
            }
            expected = [.beginImage]
        case .beginImage:
            beginImage(record)
            expected = [.readImage, .endImage]
        case .readImage:
            readImage(record)
        case .endImage: expected = [.endPage]
        case .closeDataSource: expected = [.endSession]
        case .endSession: expected = []
        default: break
        }
    }

    mutating func finish() {
        if !expected.isEmpty {
            findings.append(.error("nesting", "the job stops where \(names(expected)) should be"))
        }
        if pages == 0 { findings.append(.error("nesting", "the job has no pages")) }
    }

    private func names(_ operators: Set<PCLXLOperator>) -> String {
        operators.isEmpty ? "nothing" : operators.map { "\($0)" }.sorted().joined(separator: " or ")
    }

    private mutating func attributes(
        of record: PCLXLOperatorRecord, _ op: PCLXLOperator, _ allowed: [PCLXLAttribute: PCLXLDataTag]
    ) {
        for (attribute, tag) in allowed {
            guard let found = record.record(attribute) else {
                findings.append(.error("attribute", "\(op) has no \(attribute)", at: record.offset))
                continue
            }
            if found.tag != tag {
                findings.append(.warning("attribute", "\(op) sends \(attribute) as \(found.tag), not \(tag)", at: found.offset))
            }
        }
        for extra in record.attributes where !allowed.keys.contains(where: { $0.rawValue == extra.id }) {
            findings.append(.warning("attribute", "\(op) carries attribute \(extra.id)", at: extra.offset))
        }
    }

    private mutating func pageAttributes(of record: PCLXLOperatorRecord) {
        for found in record.attributes {
            let tags = PCLXLAttribute(rawValue: found.id).flatMap { XL2HBValidator.pageAttributes[$0] }
            if tags?.contains(found.tag) != true {
                findings.append(
                    .warning("attribute", "beginPage carries attribute \(found.id) as \(found.tag)", at: found.offset))
            }
        }
        // Reading the page takes a custom size as tenths of a millimetre, which only this says it is.
        let units = record[.customMediaSizeUnits]
        let expected: PCLXLValue? = record[.customMediaSize] == nil
            ? nil : .integer(Int(PCLXLMeasure.tenthsOfAMillimeter.rawValue))
        if units != expected {
            findings.append(
                .warning(
                    "media-units", "CustomMediaSizeUnits is \(units.map { "\($0)" } ?? "missing"), not "
                        + "\(expected.map { "\($0)" } ?? "left out")", at: record.offset))
        }
    }

    private mutating func beginPage(_ record: PCLXLOperatorRecord) {
        pageAttributes(of: record)
        pages += 1
        nextLine = [0, 0, 0, 0]
        reported = []
        do {
            let described = try XL2HBJob.page(record)
            page = described
            if !JobOptions.MediaType.allCases.contains(where: { $0.xl2hbName == described.mediaType }) {
                findings.append(.warning("media-type", "unknown media type \(described.mediaType)", at: record.offset))
            }
            // Which side is turned round follows from the binding and nothing else.
            if described.bottomUp != (described.duplex == .longEdge && pages.isMultiple(of: 2)) {
                findings.append(
                    .warning(
                        "back-side", "page \(pages) is \(described.bottomUp ? "" : "not ")sent bottom up, with duplex \(described.duplex)",
                        at: record.offset))
            }
        } catch {
            page = nil
            findings.append(.error("page", "page \(pages): \(error)", at: record.offset))
        }
    }

    private mutating func beginImage(_ record: PCLXLOperatorRecord) {
        do {
            let size = try XL2HBJob.imageSize(record)
            if record[.destinationSize]?.intArray != [size.width, size.height] {
                findings.append(.warning("image-size", "the image is scaled", at: record.offset))
            }
            if size.fine != fine {
                findings.append(
                    .warning(
                        "color-depth", "a \(size.fine ? "fine" : "600 dpi") image in a job whose APTMODE is \(fine ? "ON4" : "OFF")",
                        at: record.offset))
            }
            if record[.commentData]?.intArray != XL2HBJob.imageComment(mono: grayscale, fine: size.fine) {
                findings.append(
                    .warning(
                        "image-comment", "BeginImage's CommentData is not the one for a \(grayscale ? "grayscale" : "colour") job",
                        at: record.offset))
            }
            guard var described = page else { return }
            let paper = described.paper.size
            described.fine = size.fine
            described.paper = XL2HBJob.paper(paper, image: size)
            let known = XL2HBPaper.byName.values.first { $0.size == paper }
            if let known, known != described.paper {
                findings.append(
                    .warning(
                        "image-size", "the image is \(size.width) x \(size.height); for this paper Brother sends "
                            + "\(XL2HBPage.pixelsPerRow(known.width, fine: size.fine)) x \(known.declaredHeight)", at: record.offset))
            } else if known == nil {
                findings.append(
                    .coverage(
                        "image-size", "paper \(paper) is not in the table, so the image size is unchecked",
                        at: record.offset))
            }
            page = described
        } catch {
            page = nil
            findings.append(.error("image-size", "\(error)", at: record.offset))
        }
    }

    private mutating func readImage(_ record: PCLXLOperatorRecord) {
        guard let page else { return }
        let bytesPerRow = page.bytesPerRow
        do {
            let block = try XL2HBJob.block(record, of: page)
            if record[.compressMode]?.intValue != 1 {
                report("compress-mode", "a block's CompressMode is not 1", at: record.offset)
            }
            if block.start < nextLine[block.plane] {
                findings.append(
                    .error(
                        "block-order", "page \(pages) plane \(block.plane): a block at line \(block.start) follows one that "
                            + "reached line \(nextLine[block.plane])", at: record.offset))
            }
            nextLine[block.plane] = block.start + block.rows.count
            if grayscale && block.plane != 0 {
                report("gray-plane", "a grayscale job sends plane \(block.plane)", at: record.offset)
            }
            for row in block.rows {
                let pixels = try block.codec.decode(row[...], bytesPerRow: bytesPerRow)
                if pixels.allSatisfy({ $0 == 0 }) { report("blank-row", "a row without ink is sent", at: record.offset) }
                let edge = page.paper.width
                let bits = page.fine ? 4 : 1
                let first = edge * bits / 8
                let spill = pixels.indices.dropFirst(first).contains { index in
                    pixels[index] & (index == first ? 0xFF >> UInt8(edge * bits % 8) : 0xFF) != 0
                }
                if spill { report("padding", "there is ink in the padding right of pixel \(edge)", at: record.offset) }
            }
        } catch {
            findings.append(.error("block", "page \(pages): \(error)", at: record.offset))
        }
    }

    private mutating func report(_ rule: String, _ message: String, at offset: Int) {
        guard reported.insert(rule).inserted else { return }
        findings.append(.warning(rule, "page \(pages): \(message)", at: offset))
    }
}
