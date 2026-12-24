import Testing

@testable import BrotherPDL

// The half of XL2HB that is this project's own: toner separation, screens, and the backend that
// joins them to the format. There is no reference for these; the tests hold them to what they are
// meant to be. What the result looks like on paper is not something a test here can know.

@Suite struct XL2HBSeparationTests {
    private func toner(_ separation: XL2HBSeparation, _ r: Int, _ g: Int, _ b: Int) -> [Int] {
        let packed = separation.toner(r: r, g: g, b: b)
        return (0..<4).map { Int(packed >> UInt32($0 * 8) & 0xFF) }
    }

    @Test func purePrimariesAreSolidAndPaperIsEmpty() {
        let separation = XL2HBSeparation(mono: false, tonerSave: false)
        // C, M, Y, K
        #expect(toner(separation, 255, 255, 255) == [0, 0, 0, 0])
        #expect(toner(separation, 0, 0, 0) == [0, 0, 0, 255])
        #expect(toner(separation, 0, 255, 255) == [255, 0, 0, 0])
        #expect(toner(separation, 255, 0, 255) == [0, 255, 0, 0])
        #expect(toner(separation, 255, 255, 0) == [0, 0, 255, 0])
        #expect(toner(separation, 255, 0, 0) == [0, 255, 255, 0])
        #expect(toner(separation, 0, 0, 255) == [255, 255, 0, 0])
    }

    @Test func grayIsBlackTonerOnlyAndDarkensSteadily() {
        let separation = XL2HBSeparation(mono: false, tonerSave: false)
        var previous = 256
        for level in 0...255 {
            let ink = toner(separation, level, level, level)
            #expect(ink[0..<3] == [0, 0, 0])
            #expect(ink[3] == Int(separation.black[level]) && ink[3] < previous + 1)
            previous = ink[3]
        }
    }

    /// A photograph crosses these boundaries in every shadow and every near-gray patch; a step
    /// there would show as a contour line.
    @Test func neighbouringColoursGetNeighbouringToner() {
        let separation = XL2HBSeparation(mono: false, tonerSave: false)
        var worst = 0
        for start in [(0, 0, 0), (128, 128, 128), (250, 250, 250), (0, 60, 120), (240, 200, 180)] {
            for direction in [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0), (0, 1, 1), (1, 1, 1)] {
                var last: [Int]?
                for step in 0..<256 {
                    let r = start.0 + step * direction.0, g = start.1 + step * direction.1, b = start.2 + step * direction.2
                    guard max(r, g, b) <= 255 else { break }
                    let ink = toner(separation, r, g, b)
                    if let last { worst = max(worst, zip(ink, last).map { abs($0 - $1) }.max()!) }
                    last = ink
                }
            }
        }
        #expect(worst <= 24, "largest step between neighbours is \(worst) of 255")
    }

    private func adjusted(_ change: (inout JobOptions) -> Void) -> XL2HBSeparation {
        var options = JobOptions()
        change(&options)
        return XL2HBSeparation(options)
    }

    /// Whatever is adjusted, paper stays clean, black stays solid and gray stays free of colour.
    @Test func adjustmentsMoveTheMiddleAndLeaveTheEnds() {
        let normal = adjusted { _ in }
        for amount in [-20, -5, 5, 20] {
            let brightness = adjusted { $0.brightness = amount }, contrast = adjusted { $0.contrast = amount }
            let saturation = adjusted { $0.saturation = amount }
            for separation in [brightness, contrast, saturation] {
                #expect(toner(separation, 255, 255, 255) == [0, 0, 0, 0])
                #expect(toner(separation, 0, 0, 0) == [0, 0, 0, 255])
                #expect(zip(separation.black, separation.black.dropFirst()).allSatisfy { $0 >= $1 })
                #expect(toner(separation, 100, 100, 100)[0..<3] == [0, 0, 0])
            }
            #expect((brightness.black[128] < normal.black[128]) == (amount > 0))
            #expect((contrast.black[64] > normal.black[64]) == (amount > 0))
            #expect((contrast.black[192] < normal.black[192]) == (amount > 0))
            #expect(saturation.black == normal.black)
            // Cyan is what a dull red has least of, so stronger colours have less of it.
            #expect((toner(saturation, 200, 120, 120)[1] > toner(normal, 200, 120, 120)[1]) == (amount > 0))
        }
        // 20 steps of brightness are a square root or a square: 180 and 64 for middle gray.
        #expect(abs(Int(adjusted { $0.brightness = 20 }.black[128]) - Int(normal.black[180])) <= 1)
        #expect(abs(Int(adjusted { $0.brightness = -20 }.black[128]) - Int(normal.black[64])) <= 1)
    }

    @Test func colourMatchingChangesColoursAsItSays() {
        let normal = adjusted { _ in }, vivid = adjusted { $0.colorMatching = .vivid }, none = adjusted { $0.colorMatching = .none }
        #expect(vivid.black == normal.black)
        #expect(toner(vivid, 200, 120, 120)[1] > toner(normal, 200, 120, 120)[1])
        for level in 0...255 { #expect(Int(none.black[level]) == 255 - level) }
        #expect(toner(none, 0, 255, 255) == [255, 0, 0, 0] && toner(none, 255, 255, 255) == [0, 0, 0, 0])
    }

    @Test func enhancedBlackPutsColourUnderSolidBlackOnly() {
        let enhanced = adjusted { $0.enhanceBlack = true }
        #expect(toner(enhanced, 0, 0, 0) == [85, 85, 85, 255])
        #expect(toner(enhanced, 1, 1, 1)[0..<3] == [0, 0, 0])
        let mono = adjusted { $0.enhanceBlack = true; $0.colorMode = .mono }
        #expect(toner(mono, 0, 0, 0) == [0, 0, 0, 255])
    }

    @Test func tonerIsLimitedAndTonerSaveIsLighter() {
        let normal = XL2HBSeparation(mono: false, tonerSave: false)
        let saving = XL2HBSeparation(mono: false, tonerSave: true)
        for r in stride(from: 0, through: 255, by: 15) {
            for g in stride(from: 0, through: 255, by: 15) {
                for b in stride(from: 0, through: 255, by: 15) {
                    let ink = toner(normal, r, g, b), saved = toner(saving, r, g, b)
                    // Rounding and interpolation may each add a little to the limit itself.
                    #expect(ink.reduce(0, +) <= Int(XL2HBSeparation.toneLimit * 255) + 4)
                    let lighter = zip(saved, ink).allSatisfy { $0 <= $1 }
                    #expect(lighter)
                }
            }
        }
        #expect(saving.black[0] == 191)
    }

    @Test func monoUsesOnlyBlack() {
        let separation = XL2HBSeparation(mono: true, tonerSave: false)
        #expect(toner(separation, 255, 0, 0)[0..<3] == [0, 0, 0])
        #expect(toner(separation, 255, 0, 0)[3] == Int(separation.black[XL2HBSeparation.luma(255, 0, 0)]))
    }
}

@Suite struct XL2HBScreenTests {
    @Test func aTintCoversAsMuchAsItAsksFor() {
        for screen in XL2HBScreen.forPlane {
            #expect(screen.thresholds.count == 1600 && screen.thresholds.max()! < 255)
            for level in 0...255 {
                let printed = screen.thresholds.count { level > Int($0) }
                #expect(abs(printed - level * 1600 / 255) <= 7)
            }
        }
    }

    /// Light tints are made of fewer dots, never of ones too small: every printed pixel belongs to
    /// a clump of at least three (the last dot begun may be a pixel or so short of its four).
    @Test func lightTintsHaveNoStrayPixels() {
        let size = XL2HBScreen.tile
        for (plane, screen) in XL2HBScreen.forPlane.enumerated() {
            for level in [8, 16, 32] {
                let on = screen.thresholds.map { level > Int($0) }
                var alone = 0
                for y in 0..<size {
                    for x in 0..<size where on[y * size + x] {
                        var neighbours = 0
                        for (dx, dy) in [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]
                        where on[(y + dy + size) % size * size + (x + dx + size) % size] { neighbours += 1 }
                        if neighbours < 2 { alone += 1 }
                    }
                }
                #expect(alone <= 2, "plane \(plane) at \(level): \(alone) pixels with under two neighbours")
            }
        }
    }

    /// The point of a 40-pixel tile: an even tint is one stretch of pattern and one copy to the end.
    @Test func anEvenTintIsCheapToSend() {
        let separation = XL2HBSeparation(mono: false, tonerSave: false)
        var composer = XL2HBComposer(
            geometry: PageGeometry(width: 4900, height: 6400, dpi: 600, format: .rgb8, origin: .init(x: 100, y: 100)),
            paper: .letter, separation: separation)
        let row = [UInt8]((0..<4900).flatMap { _ in [200, 120, 40] as [UInt8] })
        for line in 0..<40 {
            row.withUnsafeBytes { bytes in
                composer.withPlanes(of: bytes, line: line) { planes in
                    for (plane, pixels) in (planes ?? []).enumerated() {
                        var code: [UInt8] = []
                        XL2HBPlaneCodec.forPlane[plane].encode(row: pixels, into: &code)
                        #expect(code.count <= 24, "plane \(plane) line \(line): \(code.count) bytes")
                    }
                }
            }
        }
    }
}

@Suite struct XL2HBBackendTests {
    /// A page whose raster is `width` x `height` at `origin` on Letter unless told otherwise.
    private func geometry(
        _ width: Int, _ height: Int, _ format: PixelFormat = .rgb8, origin: PageGeometry.Origin = .init(x: 100, y: 100),
        sheet: PageGeometry.Size = .init(width: 612, height: 792), dpi: Int = 600
    ) -> PageGeometry {
        PageGeometry(width: width, height: height, dpi: dpi, format: format, mediaPoints: sheet, origin: origin)
    }

    /// Prints pages given as closures from (x, y) to a pixel.
    private func print(
        _ pages: [(PageGeometry, (Int, Int) -> [UInt8])], options: JobOptions = JobOptions()
    ) throws -> [UInt8] {
        var backend = XL2HBBackend(options: options)
        var sink = ByteBuffer()
        try backend.beginJob(to: &sink)
        for (geometry, pixel) in pages {
            try backend.beginPage(geometry, to: &sink)
            for y in 0..<geometry.height {
                try (0..<geometry.width).flatMap { pixel($0, y) }.withUnsafeBytes { try backend.writeRow($0, to: &sink) }
            }
            try backend.endPage(to: &sink)
        }
        try backend.endJob(to: &sink)
        return sink.bytes
    }

    private func isSet(_ planes: [[[UInt8]]], _ plane: Int, x: Int, y: Int) -> Bool {
        planes[plane][y][x >> 3] & 0x80 >> UInt8(x & 7) != 0
    }

    @Test func pixelsLandWhereTheRasterPutsThem() throws {
        // A raster that starts 50 px right of and 30 px below the printable corner, and one that
        // starts 20 px outside it both ways. The black pixel is at (5, 7) of each raster.
        for (origin, x, y) in [(PageGeometry.Origin(x: 150, y: 130), 55, 37), (.init(x: 95, y: 97), 0, 4)] {
            let job = try print([(geometry(64, 20, origin: origin), { $0 == 5 && $1 == 7 ? [0, 0, 0] : [255, 255, 255] })])
            let page = try #require(try XL2HBJob.decode(job).pages.first)
            #expect(page.page.paper == .letter)
            let inked = page.planes[0].enumerated().filter { $0.element.contains { $0 != 0 } }.map(\.offset)
            #expect(inked == [y])
            #expect(isSet(page.planes, 0, x: x, y: y) && page.planes[0][y].reduce(0) { $0 + $1.nonzeroBitCount } == 1)
            #expect(XL2HBValidator.check(job: job) == [])
        }
    }

    @Test func aRasterLargerThanTheImageIsCropped() throws {
        // A whole 1 x 1 inch sheet, solid black: 400 of its 600 pixels are printable each way, and
        // the 16 that pad a row to 416 stay white.
        let sheet = geometry(600, 600, .gray8, origin: .zero, sheet: .init(width: 72, height: 72))
        let job = try print([(sheet, { _, _ in [0] })])
        let page = try #require(try XL2HBJob.decode(job).pages.first)
        let solid = page.planes[0].allSatisfy { $0.reduce(0) { $0 + $1.nonzeroBitCount } == 400 }
        #expect(solid && page.planes[0].count == 400 && page.page.bytesPerRow == 52)
        #expect(!XL2HBValidator.check(job: job).hasPolicyViolations)
    }

    /// A4 is drawn on 6812 lines and declared as 6808. The back is turned round within 6812, as
    /// Brother's filter does it, and neither side sends ink past what it declares.
    @Test func aBackPageIsTurnedRoundWithinTheDrawnHeight() throws {
        var options = JobOptions()
        options.duplex = .longEdge
        let sheet = geometry(16, 6812, .gray8, sheet: .init(width: 595, height: 842))
        let job = try print([(sheet, { _, _ in [0] }), (sheet, { _, y in [y == 10 || y == 2 ? 0 : 255] })], options: options)
        let blocks = try PCLXLReader.parse(job).operators.filter { PCLXLOperator(rawValue: $0.tag) == .readImage }
            .map { [$0[.startLine]!.intValue!, $0[.blockHeight]!.intValue!] }
        #expect(blocks.last == [6812 - 1 - 10, 1])
        #expect(blocks.dropLast().reduce(0) { $0 + $1[1] } == 6808)
        #expect(XL2HBValidator.check(job: job) == [])
    }

    @Test func settingsReachThePage() throws {
        var options = JobOptions()
        options.mediaType = .thick
        options.inputSlot = .tray1
        options.duplex = .longEdge
        options.jobTime = "20260102030405"
        let ink: (Int, Int) -> [UInt8] = { x, y in y == 8 && x < 8 ? [0, 0, 0] : [255, 255, 255] }
        let a4 = PageGeometry.Size(width: 595, height: 842)
        let job = try print([(geometry(40, 10, sheet: a4), ink), (geometry(40, 10, sheet: a4), ink)], options: options)
        let decoded = try XL2HBJob.decode(job)
        #expect(decoded.settings.jobTime == "20260102030405")
        #expect(decoded.pages.map(\.page.bottomUp) == [false, true])
        #expect(decoded.pages.allSatisfy {
            $0.page.duplex == .longEdge && $0.page.mediaType == "dThick" && $0.page.source == .tray1
                && $0.page.paper == XL2HBPaper.byName["A4"]
        })
        // Reading order is the same on both sides; only the sending order differs.
        let same = decoded.pages[0].planes == decoded.pages[1].planes
        #expect(same)
        #expect(XL2HBValidator.check(job: job) == [])
    }

    @Test func aJobIsComparedWithTheRasterItCameFrom() throws {
        var options = JobOptions()
        options.duplex = .longEdge
        let sheet = geometry(300, 90, sheet: .init(width: 36, height: 36))
        let pixel: (Int, Int) -> [UInt8] = { x, y in [UInt8(x % 256), UInt8(y * 2), 90] }
        let job = try print([(sheet, pixel), (sheet, pixel)], options: options)
        var pixels = (0..<90).flatMap { y in (0..<300).flatMap { x in pixel(x, y) } }
        let pages = try XL2HBJob.decode(job).pages
        let normal = XL2HBSeparation(mono: false, tonerSave: false)
        for page in pages {
            #expect(page.firstDifference(from: pixels, geometry: sheet, separation: normal) == nil)
            #expect(page.firstDifference(from: pixels, geometry: sheet, separation: .init(mono: false, tonerSave: true)) != nil)
        }
        // One pixel of the last line, blackened after the fact. Half of it is off the image, which
        // is 100 pixels square, so it has to be one of the first hundred.
        pixels.replaceSubrange((89 * 300 + 50) * 3..<(89 * 300 + 51) * 3, with: [0, 0, 0])
        #expect(pages[0].firstDifference(from: pixels, geometry: sheet, separation: normal)?.contains("line 89") == true)
    }

    @Test func thePreviewShowsEachTonerAsWhatItTakesAway() {
        var planes = [[[UInt8]]](repeating: [[0, 0, 0, 0]], count: 4)
        for plane in 0..<4 { planes[plane][0][0] = 0x80 >> UInt8(plane) }
        let page = XL2HBPage(paper: XL2HBPaper(size: .code(0), width: 32, height: 1))
        let pixels = XL2HBJob.PlanarPage(page: page, planes: planes).preview()
        #expect(Array(pixels.prefix(15)) == [0, 0, 0, 0, 255, 255, 255, 0, 255, 255, 255, 0, 255, 255, 255])
        #expect(pixels.count == 96)
    }

    @Test func outputSettingsAreSentAndReadBack() throws {
        let sheet = geometry(16, 2)
        for (improve, black, mono) in [
            (JobOptions.ImproveOutput.off, false, false), (.lessPaperCurl, true, false), (.fixIntensity, true, true),
        ] {
            var options = JobOptions()
            options.improveOutput = improve
            options.enhanceBlack = black
            options.colorMode = mono ? .mono : .auto
            let job = try print([(sheet, { _, _ in [0, 0, 0] })], options: options)
            let decoded = try XL2HBJob.decode(job)
            #expect(decoded.settings.improveOutput == improve)
            #expect(decoded.settings.enhanceBlack == (black && !mono))
            let coloured = decoded.pages[0].planes[1...].contains { $0.contains { $0.contains { $0 != 0 } } }
            #expect(coloured == (black && !mono))
            #expect(XL2HBValidator.check(job: job) == [])
        }
    }

    @Test func labelsComeFromTheManualSlot() throws {
        var options = JobOptions()
        options.mediaType = .label
        options.inputSlot = .tray1
        let job = try print([(geometry(8, 1), { _, _ in [255, 255, 255] })], options: options)
        #expect(try XL2HBJob.decode(job).pages.first?.page.source == .manual)
    }

    @Test func aGrayscaleJobSendsOnlyBlack() throws {
        var options = JobOptions()
        options.colorMode = .mono
        let job = try print([(geometry(400, 60), { x, _ in x < 200 ? [255, 0, 0] : [0, 0, 255] })], options: options)
        let decoded = try XL2HBJob.decode(job)
        #expect(decoded.settings.colorMode == .mono)
        let inked = try #require(decoded.pages.first).planes.map { $0.contains { $0.contains { $0 != 0 } } }
        #expect(inked == [true, false, false, false])
        #expect(XL2HBValidator.check(job: job) == [])
    }

    @Test func everyOfferedPaperIsOneBrotherNames() {
        for size in MediaSize.all {
            let paper = XL2HBPaper.matching(nil, sheet: .init(width: size.widthPoints, height: size.heightPoints))
            #expect(paper == XL2HBPaper.byName[size.ppdName], "\(size.ppdName)")
            // The raster covers the sheet less 12 pt all round. Brother's image may stop short of
            // that by a sliver, or reach past it by one, but no more.
            let raster = (size.widthPoints * 600 / 72 - 200, size.heightPoints * 600 / 72 - 200)
            #expect(abs(Double(paper.width) - raster.0) <= 25, "\(size.ppdName) width \(paper.width) for \(raster.0)")
            #expect(abs(Double(paper.height) - raster.1) <= 25, "\(size.ppdName) height \(paper.height) for \(raster.1)")
        }
        #expect(XL2HBPaper.byName.count == MediaSize.all.count)
    }

    @Test func anUnlistedSheetIsSentByItsDimensions() {
        let paper = XL2HBPaper.matching(nil, sheet: .init(width: 360, height: 360))
        #expect(paper == XL2HBPaper(size: .custom(width: 1270, height: 1270), width: 2800, height: 2800))
    }

    @Test func unusableRasterIsRefused() throws {
        for bad in [geometry(8, 8, .black1), geometry(8, 8, dpi: 300)] {
            var backend = XL2HBBackend(options: JobOptions())
            var sink = ByteBuffer()
            try backend.beginJob(to: &sink)
            #expect(throws: PCLXLError.self) { try backend.beginPage(bad, to: &sink) }
            // Refused before anything of the page went out, so the job closes as a whole one.
            try backend.endJob(to: &sink)
            #expect(sink.bytes.suffix(20).elementsEqual(XL2HBJob.trailer))
        }
    }

    @Test func aJobCutShortEndsWithAUELAndFailsPreflight() throws {
        var backend = XL2HBBackend(options: JobOptions())
        var sink = ByteBuffer()
        try backend.beginJob(to: &sink)
        try backend.beginPage(geometry(8, 8), to: &sink)
        try backend.endJob(to: &sink)
        try backend.endJob(to: &sink)
        #expect(sink.bytes.suffix(PJL.uel.count).elementsEqual(PJL.uel))
        let findings = XL2HBValidator.check(job: sink.bytes)
        #expect(findings.map(\.rule) == ["nesting"] && findings.hasErrors)
    }
}

@Suite struct XL2HBValidatorTests {
    /// A small two-sided job with ink on every plane, altered before it is checked.
    private func findings(sheet: PageGeometry.Size = .init(width: 612, height: 792), altering change: (inout [UInt8]) throws -> Void) throws -> [PDLFinding] {
        var options = JobOptions()
        options.duplex = .longEdge
        var backend = XL2HBBackend(options: options)
        var sink = ByteBuffer()
        try backend.beginJob(to: &sink)
        let geometry = PageGeometry(
            width: 400, height: 4, dpi: 600, format: .rgb8, mediaPoints: sheet,
            origin: .init(x: 100, y: 100))
        for _ in 0..<2 {
            try backend.beginPage(geometry, to: &sink)
            let row = (0..<400).flatMap { $0 < 200 ? [0, 0, 0] : [90, 40, 10] as [UInt8] }
            for _ in 0..<4 { try row.withUnsafeBytes { try backend.writeRow($0, to: &sink) } }
            try backend.endPage(to: &sink)
        }
        try backend.endJob(to: &sink)
        var job = sink.bytes
        try change(&job)
        return XL2HBValidator.check(job: job)
    }

    private func replace(_ old: [UInt8], _ new: [UInt8], in job: inout [UInt8]) throws {
        job.replaceSubrange(try #require(job.firstRange(of: old)), with: new)
    }

    @Test func aGoodJobIsClean() throws {
        #expect(try findings { _ in } == [])
    }

    @Test func damageIsAnError() throws {
        // One bit of one block's data.
        let flipped = try findings { job in
            let block = try #require(job.firstRange(of: [0x00, 0x04, 0x02, 0x14]))
            job[block.lowerBound + 16] ^= 1
        }
        #expect(flipped.map(\.rule) == ["block"] && flipped.hasErrors)
        let cut = try findings { $0.removeLast(60) }
        #expect(cut.hasErrors)
        // The first EndPage left out.
        let unnested = try findings { try replace([0xB2, 0xC1, 0, 0, 0xF8, 49, 0x44], [0xB2], in: &$0) }
        #expect(unnested.contains { $0.rule == "nesting" } && unnested.hasErrors)
    }

    @Test func whatBrothersFilterNeverSendsIsAPolicyWarning() throws {
        let cases: [(String, (inout [UInt8]) throws -> Void)] = [
            ("pjl", { try replace(Array("ECONOMODE=OFF".utf8), Array("ECONOMODE=ON".utf8), in: &$0) }),
            ("media-type", { try replace(Array("dRegular".utf8), Array("dUnknown".utf8), in: &$0) }),
            // The back page's CommentData of 16 left out.
            ("back-side", { try replace([0xC0, 16, 0xF8, 129], [], in: &$0) }),
            // Letter's code swapped for Legal's under a Letter image.
            ("image-size", { try replace([0xC0, 0, 0xF8, 37], [0xC0, 1, 0xF8, 37], in: &$0) }),
            ("page-origin", { try replace([0xD3, 100, 0, 100, 0], [0xD3, 0, 0, 0, 0], in: &$0) }),
            ("attribute", { try replace([0xC0, 1, 0xF8, 101], [0xC1, 1, 0, 0xF8, 101], in: &$0) }),
        ]
        for (rule, change) in cases {
            let found = try findings(altering: change)
            #expect(Set(found.map(\.rule)) == [rule], "\(rule): \(found)")
            #expect(!found.hasErrors && found.hasPolicyViolations)
        }
    }

    /// The page's dots are the same whatever its size is counted in, so nothing else would notice.
    @Test func whatAPageSaysOfItselfIsCheckedToTheUnits() throws {
        let b6 = try #require(MediaSize.all.first { $0.ppdName == "B6" })
        let sheet = PageGeometry.Size(width: b6.widthPoints, height: b6.heightPoints)
        #expect(try findings(sheet: sheet) { _ in } == [])
        let units: [UInt8] = [0xC0, 2, 0xF8, PCLXLAttribute.customMediaSizeUnits.rawValue]
        for new in [[0xC0, 0] + units[2...], []] {
            let found = try findings(sheet: sheet) { try replace(units, new, in: &$0) }
            #expect(found.map(\.rule) == ["media-units"] && found.hasPolicyViolations, "\(found)")
        }
        // Units on a paper that has a code, an attribute that does not belong, and a wrong type.
        let orientation: [UInt8] = [0xC0, 0, 0xF8, PCLXLAttribute.orientation.rawValue]
        let cases: [(rule: String, new: [UInt8])] = [
            ("media-units", orientation + units),
            ("attribute", orientation + [0xC0, 0, 0xF8, PCLXLAttribute.colorDepth.rawValue]),
            ("attribute", [0xC1, 0, 0] + orientation[2...]),
        ]
        for (rule, new) in cases {
            let found = try findings { try replace(orientation, new, in: &$0) }
            #expect(found.map(\.rule) == [rule] && found.hasPolicyViolations, "\(found)")
        }
    }

    /// A session at 300 units to the inch has the same dots at twice the size.
    @Test func everyFixedValueIsHeldToWhatBrotherSends() throws {
        let cases: [(attribute: PCLXLAttribute, old: [UInt8], new: [UInt8])] = [
            (.measure, [0xC0, 0], [0xC0, 1]),
            (.unitsPerMeasure, [0xD1, 0x58, 2, 0x58, 2], [0xD1, 0x2C, 1, 0x2C, 1]),
            (.sourceType, [0xC0, 0], [0xC0, 1]),
            (.dataOrg, [0xC0, 1], [0xC0, 0]),
            (.orientation, [0xC0, 0], [0xC0, 1]),
            (.colorMapping, [0xC0, 0], [0xC0, 1]),
            (.pageCopies, [0xC1, 0, 0], [0xC1, 2, 0]),
        ]
        for (attribute, old, new) in cases {
            let tail: [UInt8] = [0xF8, attribute.rawValue]
            let found = try findings { try replace(old + tail, new + tail, in: &$0) }
            #expect(found.map(\.rule) == ["constant"], "\(attribute): \(found)")
            #expect(!found.hasErrors && found.hasPolicyViolations)
        }
    }

    @Test func aGrayscaleJobMustNotCarryColour() throws {
        let found = try findings { try replace(Array("RENDERMODE=COLOR".utf8), Array("RENDERMODE=GRAYSCALE".utf8), in: &$0) }
        #expect(Set(found.map(\.rule)) == ["gray-plane", "image-comment"])
    }
}
