import Foundation
import Testing

@testable import BrotherPDL

// The XL2HB format code (bherila/brother-mac-driver#21) against what Brother's own HL-3140CW Linux filter
// wrote for the same pixels. The byte strings below are rows and envelopes that filter produced
// from synthetic pages, run as `scripts/xl2hb-corpus.py` describes; `docs/protocol-notes.md`
// says what was run. Matching them is evidence about Brother's encoder, not about a printer.

private let letterBytesPerRow = 616

private func hex(_ text: String) -> [UInt8] {
    let digits = text.filter { !$0.isWhitespace }
    return stride(from: 0, to: digits.count, by: 2).map {
        let start = digits.index(digits.startIndex, offsetBy: $0)
        return UInt8(digits[start..<digits.index(start, offsetBy: 2)], radix: 16)!
    }
}

/// A Letter row with ink on pixels `ranges`.
private func row(_ ranges: Range<Int>...) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: letterBytesPerRow)
    for range in ranges {
        for x in range { bytes[x >> 3] |= 0x80 >> UInt8(x & 7) }
    }
    return bytes
}

private func encode(_ row: [UInt8], _ codec: XL2HBPlaneCodec) -> [UInt8] {
    var out: [UInt8] = []
    row.withUnsafeBytes { codec.encode(row: $0, into: &out) }
    return out
}

@Suite struct XL2HBRowCodecTests {
    // (pixels with ink, what Brother's filter sent for that row on a K or Y plane)
    static let narrowRows: [(Range<Int>, String)] = [
        (0..<4900, "ff ff ff cb 88 00"),  // 490 symbols of ones, then 3 of zeros
        (1000..<1100, "fc 00 44 a7 ff fc 00 ff 60"),  // runs with one- and two-byte counts
        (0..<8, "83 fc 02 fc 00 ff ca"),  // a run of one, then a copy from before the row
        (0..<16, "40 ff ff 00 01 fc 00 ff ca"),  // a literal of two, padded to a byte
        (0..<24, "87 ff 83 c0 fc 00 ff cb"),
        (0..<3200, "ff ff ff 21 fc 00 8d"),  // a count extended by 255 and then 33
        (800..<808, "fc 00 30 83 fc 02 fc 00 ff 7a"),
        (4892..<4900, "fc 00 ff ca 80 ff 02"),
    ]

    @Test(arguments: narrowRows)
    func narrowRowsMatchBrothersFilter(ink: Range<Int>, expected: String) throws {
        let input = row(ink)
        #expect(encode(input, .narrow) == hex(expected))
        #expect(try XL2HBPlaneCodec.narrow.decode(hex(expected)[...], bytesPerRow: letterBytesPerRow) == input)
    }

    // The same for a C or M plane, where symbols are 20 bits and copies reach 2 back.
    static let wideRows: [(Range<Int>, String)] = [
        (0..<4900, "ff ff ff ed 90 00 00"),
        (1000..<1100, "f0 00 00 2a cf ff ff f0 00 00 b8"),
        (0..<8, "8f f0 00 f0 00 00 ee"),
        (0..<64, "af ff ff 8f 00 00 f0 00 00 eb"),
    ]

    @Test(arguments: wideRows)
    func wideRowsMatchBrothersFilter(ink: Range<Int>, expected: String) throws {
        let input = row(ink)
        #expect(encode(input, .wide) == hex(expected))
        #expect(try XL2HBPlaneCodec.wide.decode(hex(expected)[...], bytesPerRow: letterBytesPerRow) == input)
    }

    // Rows built to tell the token choices apart (10-bit symbols, written out as row bytes), and
    // what Brother sent. A copy of two after a run of two (a); a run of two preferred to a copy of
    // three straight after another run (b); a copy straight after a literal (g).
    static let choiceRows: [(String, String)] = [
        ("b48f0fffffb48f048fc3", "40 b4 8f 00 87 ff 01 40 48 fc 30 fc 00 ff c6"),
        ("555552a8aa555552a923", "85 55 84 aa 85 55 40 2a 92 30 fc 00 ff c6"),
        ("b48f0f0d23b48f0554aa", "42 b4 8f 0f 0d 23 01 40 55 4a a0 fc 00 ff c6"),
    ]

    @Test(arguments: choiceRows)
    func tokenChoicesMatchBrothersFilter(prefix: String, expected: String) throws {
        var input = [UInt8](repeating: 0, count: letterBytesPerRow)
        input.replaceSubrange(0..<10, with: hex(prefix))
        #expect(encode(input, .narrow) == hex(expected))
        #expect(try XL2HBPlaneCodec.narrow.decode(hex(expected)[...], bytesPerRow: letterBytesPerRow) == input)
    }

    @Test func aLongLiteralCarriesAnExtendedCount() throws {
        // 490 symbols with no repeats and nothing matching 4 back, as on a halftoned row. Brother
        // sends `7f ff aa` — the field at 63, then 255 and 170, for 63 + 255 + 170 + 2 — then the
        // symbols, then a run of the three zero symbols that pad the row. Symbol k is 7k + 1, never
        // equal to the one before it or the one 4 before it.
        let symbols = (0..<490).map { ($0 * 7 + 1) & 0x3FF } + [0, 0, 0]
        let input = XL2HBPlaneCodec.bytes(of: symbols, bits: 10, byteCount: letterBytesPerRow)
        let code = encode(input, .narrow)
        #expect(Array(code.prefix(3)) == [0x7F, 0xFF, 0xAA])
        #expect(Array(code.suffix(2)) == [0x88, 0x00])
        #expect(try XL2HBPlaneCodec.narrow.decode(code[...], bytesPerRow: letterBytesPerRow) == input)
    }

    @Test(arguments: [XL2HBPlaneCodec.narrow, .wide], [1, 2, 3, 77, 616])
    func randomRowsRoundTrip(codec: XL2HBPlaneCodec, bytesPerRow: Int) throws {
        // A fixed generator, so a failure reproduces.
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for threshold in [3, 77, 128, 250] as [UInt64] {
            var input = [UInt8](repeating: 0, count: bytesPerRow)
            for bit in 0..<bytesPerRow * 8 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                if state >> 56 < threshold { input[bit >> 3] |= 0x80 >> UInt8(bit & 7) }
            }
            let code = encode(input, codec)
            #expect(try codec.decode(code[...], bytesPerRow: bytesPerRow) == input)
        }
    }

    @Test func aRowThatRunsOutIsReportedRatherThanTrapping() throws {
        #expect(throws: PCLXLError.self) { try XL2HBPlaneCodec.narrow.decode(hex("fc 00")[...], bytesPerRow: 616) }
        // A run of 16 symbols in a row of 2.
        #expect(throws: PCLXLError.self) { try XL2HBPlaneCodec.narrow.decode(hex("bf ff")[...], bytesPerRow: 2) }
        // A complete row — a run of both symbols — followed by a stray byte.
        #expect(try XL2HBPlaneCodec.narrow.decode(hex("87 ff")[...], bytesPerRow: 2) == [0xFF, 0xFF])
        #expect(throws: PCLXLError.self) { try XL2HBPlaneCodec.narrow.decode(hex("87 ff 00")[...], bytesPerRow: 2) }
    }

    @Test func theCodecWordsAreTheOnesInTheStream() {
        #expect(XL2HBPlaneCodec.narrow.headerWord == 1034)
        #expect(XL2HBPlaneCodec.wide.headerWord == 532)
        #expect(XL2HBPlaneCodec(headerWord: 1034) == .narrow)
        #expect(XL2HBPlaneCodec(headerWord: 999) == nil)
    }
}

@Suite struct XL2HBBlockTests {
    @Test func aFullBlockOfBlackRowsIsFramedAsBrothersIs() throws {
        // A solid black Letter page: Brother's first block is 2249 of these rows, 27005 bytes,
        // ending `00 00 91`.
        let rows = [[UInt8]](repeating: hex("ff ff ff cb 88 00"), count: 2249)
        let block = XL2HBBlock.encode(codec: .narrow, bytesPerRow: 616, rows: rows)
        #expect(block.count == 27005)
        #expect(Array(block.prefix(16)) == hex("0004 040a 0268 08c9 0000697d 0000 0006"))
        #expect(Array(block.suffix(3)) == [0x00, 0x00, 0x91])
        let decoded = try XL2HBBlock.decode(block)
        #expect(decoded.rows == rows && decoded.codec == .narrow && decoded.bytesPerRow == 616)
    }

    @Test func aDamagedBlockIsReported() {
        var block = XL2HBBlock.encode(codec: .wide, bytesPerRow: 616, rows: [hex("ff ff ff ed 90 00 00")])
        block[20] ^= 1
        #expect(throws: PCLXLError.self) { try XL2HBBlock.decode(block) }
    }

    @Test func aSolidPageSplitsWhereBrothersDoes() throws {
        var sink = ByteBuffer()
        var encoder = XL2HBImageEncoder(bytesPerRow: 616)
        let black = row(0..<4900)
        let blank = [UInt8](repeating: 0, count: 616)
        for _ in 0..<6400 {
            try black.withUnsafeBytes { k in
                try blank.withUnsafeBytes { none in try encoder.writeLine([k, none, none, none], to: &sink) }
            }
        }
        try encoder.finish(to: &sink)
        let stream = try PCLXLReader.parse(Array(") HP-PCL XL;2;0\n".utf8) + sink.bytes)
        let blocks = stream.operators.filter { PCLXLOperator(rawValue: $0.tag) == .readImage }
            .map { [$0[.startLine]?.intValue, $0[.blockHeight]?.intValue, $0.data?.count] }
        #expect(blocks == [[0, 2249, 27005], [2249, 2249, 27005], [4498, 1902, 22841]])
    }

    @Test func planesAreSentInBrothersOrderAndBlankLinesCloseBlocks() throws {
        var sink = ByteBuffer()
        var encoder = XL2HBImageEncoder(bytesPerRow: 616)
        let ink = row(100..<200)
        let blank = [UInt8](repeating: 0, count: 616)
        for y in 0..<4 {
            let line = y == 2 ? blank : ink
            try line.withUnsafeBytes { row in try encoder.writeLine([row, row, row, row], to: &sink) }
        }
        try encoder.finish(to: &sink)
        let stream = try PCLXLReader.parse(Array(") HP-PCL XL;2;0\n".utf8) + sink.bytes)
        let order = stream.operators.filter { PCLXLOperator(rawValue: $0.tag) == .readImage }
            .map { [$0[.commentData]?.intValue, $0[.startLine]?.intValue, $0[.blockHeight]?.intValue] }
        #expect(order == [[1, 0, 2], [2, 0, 2], [3, 0, 2], [0, 0, 2], [1, 3, 1], [2, 3, 1], [3, 3, 1], [0, 3, 1]])
    }
}

@Suite struct XL2HBJobTests {
    // Brother's filter, default settings, a white Letter page (JOBTIME blanked to "0"): the
    // whole envelope and no image data.
    static let whiteLetterPage = hex(
        """
        1b252d31323334355840504a4c200a40504a4c20534554204a4f4254494d45203d202230220a40504a4c205345542045434f4e4f
        4d4f44453d4f46460a40504a4c205345542052454e4445524d4f44453d434f4c4f520a40504a4c2053455420434f4c4f52414441
        50543d4f4e0a40504a4c20534554204c45535350415045524355524c3d4f46460a40504a4c2053455420464958494e54454e5349
        545955503d4f46460a40504a4c20534554204150544d4f44453d4f46460a40504a4c2053455420494d50524f5645475241593d4f
        46460a40504a4c2053455420554352474352464f52494d4147453d4f46460a40504a4c20534554205245534f4c5554494f4e3d36
        30300a40504a4c20454e544552204c414e47554147453d584c3248420a292042524f5448455220584c3248423b313b300ac000f8
        86d158025802f88941c000f888c001f88248c000f828c001f826c000f825c8c00864526567756c6172f827c000f83443d3640064
        00f82a75c000f864c000f862c14013f86cc10019f86bd140130019f867c9c1170000000300010001000500000004000a04010005
        000100040014020100050002000400140201000500030004000a04f881c10000f831b0b2c10000f8314449421b252d3132333435
        581b252d313233343558
        """)

    private func blankPlanes(_ page: XL2HBPage) -> [[[UInt8]]] {
        let rows = [[UInt8]](repeating: [UInt8](repeating: 0, count: page.bytesPerRow), count: page.height)
        return [rows, rows, rows, rows]
    }

    private func job(_ pages: [XL2HBJob.PlanarPage], colorMode: JobOptions.ColorMode = .auto) throws -> [UInt8] {
        var sink = ByteBuffer()
        try XL2HBJob.write(pages, settings: XL2HBSettings(colorMode: colorMode, jobTime: "0"), to: &sink)
        return sink.bytes
    }

    @Test func aWhitePageIsBrothersEnvelopeByteForByte() throws {
        #expect(try job([.init(page: .letter, planes: blankPlanes(.letter))]) == Self.whiteLetterPage)
    }

    // `BeginPage`, up to and including its operator, for one setting changed at a time.
    static let pageHeaders: [(String, @Sendable (inout XL2HBPage) -> Void, String)] = [
        ("short edge", { $0.duplex = .shortEdge },
         "c000f828 c001f826 c000f825 c8c00864526567756c6172f827 c081f835 43"),
        ("long edge, back", { $0.duplex = .longEdge; $0.bottomUp = true },
         "c010f881 c000f828 c001f826 c000f825 c8c00864526567756c6172f827 c000f835 43"),
        ("tray 1", { $0.source = .tray1 },
         "c000f828 c1e903f826 c000f825 c8c00864526567756c6172f827 c000f834 43"),
        ("a size sent by name", { $0.paper = XL2HBPaper.byName["EnvYou4"]! },
         "c000f828 c001f826 c8c00b456e76656c6f7065202334f825 c8c00864526567756c6172f827 c000f834 43"),
        ("a size sent by its dimensions", { $0.paper = XL2HBPaper.byName["B6"]! },
         "c000f828 c001f826 d1fc041c07f82f c002f830 c8c00864526567756c6172f827 c000f834 43"),
    ]

    @Test func pageSettingsAreSpelledAsBrothersFilterSpellsThem() {
        for (name, change, expected) in Self.pageHeaders {
            var page = XL2HBPage.letter
            change(&page)
            let bytes = hex(expected)
            #expect(Array(XL2HBJob.pageHeader(page, mono: false).prefix(bytes.count)) == bytes, "\(name)")
        }
    }

    @Test func grayscaleJobsSayWhatBrothersSay() {
        let text = String(decoding: XL2HBJob.pjlHeader(XL2HBSettings(colorMode: .mono, jobTime: "0")), as: UTF8.self)
        #expect(
            text == "\u{1B}%-12345X@PJL \n@PJL SET JOBTIME = \"0\"\n@PJL SET ECONOMODE=OFF\n@PJL SET RENDERMODE=GRAYSCALE\n"
                + "@PJL SET COLORADAPT=OFF\n@PJL SET LESSPAPERCURL=OFF\n@PJL SET FIXINTENSITYUP=OFF\n"
                + "@PJL SET APTMODE=OFF\n@PJL SET RESOLUTION=600\n@PJL ENTER LANGUAGE=XL2HB\n) BROTHER XL2HB;1;0\n")
        #expect(XL2HBJob.imageComment(mono: true, fine: false).prefix(3) == [0, 3, 0])
        #expect(XL2HBJob.imageComment(mono: false, fine: false).prefix(3) == [0, 3, 1])
    }

    @Test func aJobDecodesBackToItsPagesAndSettings() throws {
        // Small made-up sheets, so that a page is quick; the second is a turned-round back.
        var front = XL2HBPage(paper: XL2HBPaper(size: .custom(width: 300, height: 400), width: 4928, height: 40))
        front.duplex = .longEdge
        front.mediaType = "dThick"
        front.source = .manual
        var back = front
        back.bottomUp = true
        var planes = blankPlanes(front)
        planes[0][10] = row(0..<4900)
        planes[1][10] = row(1000..<1100)
        planes[2][30] = row(4892..<4900)
        planes[3][39] = row(0..<8, 16..<24)
        let pages = [XL2HBJob.PlanarPage(page: front, planes: planes), .init(page: back, planes: planes)]
        let bytes = try job(pages, colorMode: .color)
        #expect(XL2HBJob.recognizes(bytes))
        let decoded = try XL2HBJob.decode(bytes)
        #expect(decoded.pages == pages)
        #expect(decoded.settings == XL2HBSettings(colorMode: .color, jobTime: "0"))

        // The back goes out last line first: its first block is the front's last.
        let starts = try PCLXLReader.parse(bytes).operators.filter { PCLXLOperator(rawValue: $0.tag) == .readImage }
            .map { [$0[.commentData]?.intValue, $0[.startLine]?.intValue] }
        #expect(starts == [[1, 10], [0, 10], [2, 30], [3, 39], [3, 0], [2, 9], [1, 29], [0, 29]])
    }

    /// A one-line job, then the same job with `StartLine` rewritten as a signed -1 or the image's
    /// size as a signed negative: each must be refused, not trap (found by review of #36).
    @Test func damagedGeometryIsReportedRatherThanTrapping() throws {
        let page = XL2HBPage(paper: XL2HBPaper(size: .custom(width: 300, height: 400), width: 64, height: 4))
        var planes = blankPlanes(page)
        planes[0][1] = [UInt8](repeating: 0xFF, count: page.bytesPerRow)
        let job = try job([.init(page: page, planes: planes)])
        #expect(try XL2HBJob.decode(job).pages.first?.planes == planes)

        func replacing(_ old: [UInt8], with new: [UInt8]) throws -> [UInt8] {
            let range = try #require(job.firstRange(of: old))
            var copy = job
            copy.replaceSubrange(range, with: new)
            return copy
        }
        // uint16 1 for StartLine (attribute 109) becomes sint16 -1.
        let negativeStart = try replacing([0xC1, 0x01, 0x00, 0xF8, 109], with: [0xC3, 0xFF, 0xFF, 0xF8, 109])
        // uint16 4 for SourceHeight (attribute 107) becomes sint16 -4.
        let negativeHeight = try replacing([0xC1, 0x04, 0x00, 0xF8, 107], with: [0xC3, 0xFC, 0xFF, 0xF8, 107])
        // uint16 64 for SourceWidth (attribute 108) becomes uint32 4 GB.
        let hugeWidth = try replacing([0xC1, 0x40, 0x00, 0xF8, 108], with: [0xC2, 0xF8, 0xFF, 0xFF, 0xFF, 0xF8, 108])
        for damaged in [negativeStart, negativeHeight, hugeWidth] {
            #expect(throws: PCLXLError.self) { try XL2HBJob.decode(damaged) }
            #expect(XL2HBValidator.check(job: damaged).hasErrors)
        }
    }
}

/// Brother's own jobs, decoded to settings and planes and written again here, must come back byte
/// for byte, and our preflight must have nothing against them.
///
/// Opt-in: it needs jobs from Brother's filter, which only runs on Linux x86 and is not kept in
/// this repository. `scripts/xl2hb-corpus.py` makes them; point `XL2HB_REFERENCE_DIR` at its output.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["XL2HB_REFERENCE_DIR"] != nil))
struct XL2HBReferenceTests {
    static let directory = ProcessInfo.processInfo.environment["XL2HB_REFERENCE_DIR"] ?? "."
    static let jobs = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [])
        .filter { $0.hasSuffix(".xl2hb") }.sorted()

    /// Solid ink is the same page at either resolution, which ties what amount 8 means, and which pixel
    /// a half byte is, to the 600 dpi format.
    @Test func solidInkIsInTheSamePlaceAtBothResolutions() throws {
        func page(_ name: String) throws -> XL2HBJob.PlanarPage {
            let job = try #require(FileManager.default.contents(atPath: "\(Self.directory)/\(name).xl2hb"))
            return try XL2HBJob.decode([UInt8](job)).pages[0]
        }
        let normal = try page("edges"), fine = try page("fine-edges")
        for plane in 0..<4 {
            for y in 0..<normal.page.height where normal.planes[plane][y].contains(where: { $0 != 0 }) {
                let dots = fine.planes[plane][y].flatMap { [$0 >> 4, $0 & 15] }
                let same = (0..<4900).allSatisfy { x in
                    dots[x] == (normal.planes[plane][y][x / 8] & 0x80 >> UInt8(x % 8) != 0 ? 8 : 0)
                }
                #expect(same, "plane \(plane), line \(y)")
            }
        }
    }

    @Test func theCorpusIsThere() {
        // What scripts/xl2hb-corpus.py writes. An empty directory must not pass for a clean run.
        #expect(Self.jobs.count == 62, "\(Self.jobs.count) jobs in \(Self.directory)")
    }

    @Test(arguments: jobs)
    func aReferenceJobIsWrittenBackByteForByte(name: String) throws {
        let job = try #require(FileManager.default.contents(atPath: "\(Self.directory)/\(name)").map { [UInt8]($0) })
        let decoded = try XL2HBJob.decode(job)
        var sink = ByteBuffer()
        try XL2HBJob.write(decoded.pages, settings: decoded.settings, to: &sink)
        if decoded.settings.fine {
            // This driver packs the rows its own way, so the pixels are compared, and everything around them.
            #expect(try XL2HBJob.decode(sink.bytes) == decoded, "\(name)")
            func envelope(_ job: [UInt8]) throws -> [[PCLXLValue?]] {
                try PCLXLReader.parse(job).operators.filter { $0.tag != PCLXLOperator.readImage.rawValue }
                    .map { record in [.integer(Int(record.tag))] + record.attributes.map(\.value) }
            }
            #expect(try envelope(sink.bytes) == envelope(job), "\(name)")
            #expect(try PCLXLReader.parse(sink.bytes).pjlHeader == PCLXLReader.parse(job).pjlHeader, "\(name)")
            #expect(sink.bytes.count <= job.count * 104 / 100, "\(name): \(job.count), \(sink.bytes.count) here")
        } else {
            let matched = sink.bytes == job
            #expect(matched, "\(name): \(job.count) bytes from Brother, \(sink.bytes.count) written here")
        }
        // Coverage notes are allowed: the corpus has one paper this driver does not offer.
        let findings = XL2HBValidator.check(job: job)
        #expect(!findings.hasPolicyViolations, "\(name): \(findings)")
    }
}
