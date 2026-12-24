import Testing

@testable import BrotherPDL

@Suite struct XL2HBLevelCodecTests {
    private func encode(_ row: [UInt8]) -> [UInt8] {
        var code: [UInt8] = []
        row.withUnsafeBytes { XL2HBLevelCodec.encode(row: $0, into: &code) }
        return code
    }

    /// Rows Brother's filter wrote at `BRResolution=Fine`, 4904 pixels each. The amounts of the first
    /// 96, the rest being paper, were not read off these rows: they come from printing every pixel in
    /// a row of its own.
    static let brother = [
        (
            "008880058888888888800000000000000000088888888800000000000000000008878000000008888888880088000888",
            "27c04419d8153f98153fc7c0103f9880478003ff271712"
        ),
        (
            "888888088888000000000000000000000000000008000080000000000888880000088888000000888888040088888888",
            "f08817123fb7113f8837882f1940279003ff271712"
        ),
        (
            "888888888888880000008103800006808780000888888888000000000888880880000000888000028818800000888888",
            "1e12c445c032c0c7c03798103fe8c012c831e4c02f8803ff271712"
        ),
        (
            "888888888000106388888000880000085888880000003888000408888888880080888888800080000000068800888088",
            "18d8ab5dd0273f6f882d80404798c0d8af103a80c88003ff271712"
        ),
    ]

    @Test(arguments: brother)
    func brothersRowsAreRead(pixels: String, code: String) throws {
        let digits = pixels.utf8.map { $0 - 48 } + [UInt8](repeating: 0, count: 4904 - 96)
        let row = stride(from: 0, to: 4904, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
        let bytes = Array(code.utf8).map { $0 < 58 ? $0 - 48 : $0 - 87 }
        let packed = stride(from: 0, to: bytes.count, by: 2).map { bytes[$0] << 4 | bytes[$0 + 1] }
        #expect(try XL2HBLevelCodec.decode(packed[...], bytesPerRow: 2452) == row)
        #expect(try XL2HBLevelCodec.decode(encode(row)[...], bytesPerRow: 2452) == row)
        #expect(encode(row).count <= packed.count + 2)
    }

    /// Every byte after every length of paper and of solid that is a case of its own, and at the end.
    @Test func everyByteAfterEveryRunComesBack() throws {
        for left in UInt8(0)...8 {
            for right in UInt8(0)...8 {
                for run in 0...10 {
                    for before: UInt8 in [0, 0x88] {
                        var row: [UInt8] = [0x35]
                        row += [UInt8](repeating: before, count: run)
                        row.append(left << 4 | right)
                        #expect(try XL2HBLevelCodec.decode(encode(row)[...], bytesPerRow: row.count) == row)
                        row.append(0x53)
                        #expect(try XL2HBLevelCodec.decode(encode(row)[...], bytesPerRow: row.count) == row)
                    }
                }
            }
        }
    }

    @Test func repeatsOfEveryKindAndLengthComeBack() throws {
        var random = SystemRandomNumberGenerator()
        for unit in [[0x12], [0x80], [0x12, 0x34], [0x12, 0x34, 0x56]] as [[UInt8]] {
            for count in Array(1...20) + Array(255...275) + Array(510...525) {
                var row: [UInt8] = []
                for _ in 0..<count { row += unit }
                row.append(0x77)
                let code = encode(row)
                #expect(try XL2HBLevelCodec.decode(code[...], bytesPerRow: row.count) == row, "\(unit) x \(count)")
                if count >= 12 { #expect(code.count <= 8 + unit.count) }
            }
        }
        for (fixed, free) in [(1, 1), (1, 2), (2, 1)] {
            var row: [UInt8] = []
            for _ in 0..<300 {
                row += ([0x12, 0x34] as [UInt8]).prefix(fixed)
                for _ in 0..<free { row.append(UInt8.random(in: 1...7, using: &random) << 4 | 1) }
            }
            let code = encode(row)
            #expect(try XL2HBLevelCodec.decode(code[...], bytesPerRow: row.count) == row)
            #expect(code.count < row.count * 3 / 4)
        }
    }

    @Test func damagedRowsAreRefused() {
        for code in [[0x10], [0x17, 0x17], [0x03], [0x03, 0xFF], [0x03, 0], [0x07, 0, 0xC0], [0x01, 0x10], [0x09, 0, 0xC0, 0x10]] as [[UInt8]] {
            #expect(throws: PCLXLError.self, "\(code)") { try XL2HBLevelCodec.decode(code[...], bytesPerRow: 9) }
        }
    }
}

@Suite struct XL2HBFineTests {
    @Test func dotsGrowSteadilyFromNothingToSolid() {
        let tile = XL2HBScreen.tile
        for (plane, amounts) in XL2HBScreen.fineForPlane.enumerated() {
            func amount(_ x: Int, _ y: Int, _ coverage: Int) -> Int { Int(amounts[(y * tile + x) * 256 + coverage]) }
            var before = -1
            var partial = 0
            for coverage in 0...255 {
                var total = 0
                for y in 0..<tile {
                    for x in 0..<tile {
                        let value = amount(x, y, coverage)
                        total += value
                        if coverage > 0 && value < amount(x, y, coverage - 1) { Issue.record("plane \(plane): a dot shrinks") }
                        guard value > 0 && value < 8 else { continue }
                        partial += 1
                        if amount((x + 1) % tile, y, coverage) != 8 { Issue.record("plane \(plane): a part pixel on its own") }
                    }
                }
                #expect(total > before, "plane \(plane), coverage \(coverage)")
                // As much toner as was asked for, to within the first and last dots, which come whole.
                #expect(abs(total * 255 - coverage * tile * tile * 8) <= 2 * tile * tile * 8, "plane \(plane), \(coverage)")
                before = total
            }
            #expect(before == tile * tile * 8 && amount(0, 0, 0) == 0)
            #expect(partial > 0)
        }
    }

    private func print(_ options: JobOptions, format: PixelFormat = .rgb8) throws -> (job: [UInt8], pixels: [UInt8], sheet: PageGeometry) {
        // An odd width at an odd place, so that the raster starts and stops inside a byte.
        let sheet = PageGeometry(
            width: 301, height: 90, dpi: 600, format: format, mediaPoints: .init(width: 612, height: 792),
            origin: .init(x: 411, y: 333))
        let bytes = format == .rgb8 ? 3 : 1
        var pixels: [UInt8] = []
        for y in 0..<sheet.height {
            for x in 0..<sheet.width {
                for c in 0..<bytes {
                    let value = x * (2 + c) + y * (5 - c)
                    pixels.append(UInt8(value & 0xFF))
                }
            }
        }
        var backend = XL2HBBackend(options: options)
        var sink = ByteBuffer()
        try backend.beginJob(to: &sink)
        for _ in 0..<2 {
            try backend.beginPage(sheet, to: &sink)
            for y in 0..<sheet.height {
                try pixels[y * sheet.bytesPerRow..<(y + 1) * sheet.bytesPerRow].withUnsafeBytes { try backend.writeRow($0, to: &sink) }
            }
            try backend.endPage(to: &sink)
        }
        try backend.endJob(to: &sink)
        return (sink.bytes, pixels, sheet)
    }

    @Test func aFineJobSaysSoAndCarriesTheGradedDots() throws {
        for (mode, duplex) in [(JobOptions.ColorMode.auto, JobOptions.Duplex.none), (.mono, .longEdge)] {
            var options = JobOptions()
            options.fine = true
            options.colorMode = mode
            options.duplex = duplex
            let (job, pixels, sheet) = try print(options, format: mode == .mono ? .gray8 : .rgb8)
            #expect(XL2HBValidator.check(job: job) == [])
            let decoded = try XL2HBJob.decode(job)
            #expect(decoded.settings.fine && decoded.pages.count == 2)
            for page in decoded.pages {
                #expect(page.page.fine && page.page.pixelsPerRow == 4904 && page.page.bytesPerRow == 2452)
                #expect(page.firstDifference(from: pixels, geometry: sheet, separation: XL2HBSeparation(options)) == nil)
                var black: Set<UInt8> = []
                for byte in Set(page.planes[0][233..<323].joined()) { black.formUnion([byte >> 4, byte & 15]) }
                #expect(black == Set(0...8))
                // Nothing outside the raster: it starts at pixel 311 and line 233.
                let line = page.planes[0][250]
                #expect(line[..<155].allSatisfy { $0 == 0 })
                #expect(line[306...].allSatisfy { $0 == 0 })
            }
            #expect(decoded.pages[1].page.bottomUp == (duplex == .longEdge))
        }
    }

    @Test func thePreviewShowsAmountsAsShades() {
        var page = XL2HBPage(paper: XL2HBPaper(size: .code(0), width: 8, height: 1))
        page.fine = true
        let planes: [[[UInt8]]] = [[[0x84, 0, 0, 0]], [[0, 0x80, 0, 0]], [[0, 0, 0, 0]], [[0x08, 0, 0, 0x02]]]
        let pixels = XL2HBJob.PlanarPage(page: page, planes: planes).preview()
        #expect(pixels == [0, 0, 0, 128, 128, 0, 0, 255, 255] + [UInt8](repeating: 255, count: 14) + [192])
    }

    @Test func fineAndNormalMustNotBeMixedInAJob() throws {
        var options = JobOptions()
        options.fine = true
        let text = "@PJL SET APTMODE=ON4"
        var job = try print(options).job
        let at = try #require(job.firstRange(of: Array(text.utf8)))
        job.replaceSubrange(at, with: Array("@PJL SET APTMODE=OFF".utf8))
        #expect(XL2HBValidator.check(job: job).contains { $0.rule == "color-depth" })
        options.fine = false
        #expect(try !XL2HBJob.decode(print(options).job).settings.fine)
    }
}
