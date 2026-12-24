import Testing

@testable import BrotherPDL

@Suite struct BlankPageSkipperTests {
    /// Prints 64 x 5 pages; a page is the row its one black pixel is on, or nil for a blank one.
    private func print(
        _ pages: [Int?], format: PixelFormat, enabled: Bool, with backend: some PDLBackend
    ) throws -> (job: [UInt8], skipped: [Bool]) {
        var backend = BlankPageSkipper(backend, enabled: enabled)
        var sink = ByteBuffer()
        var skipped: [Bool] = []
        let geometry = PageGeometry(
            width: 64, height: 5, dpi: 600, format: format, mediaPoints: .init(width: 612, height: 792),
            origin: .init(x: 100, y: 100))
        try backend.beginJob(to: &sink)
        for page in pages {
            try backend.beginPage(geometry, to: &sink)
            for y in 0..<geometry.height {
                var row = [UInt8](repeating: format.paper, count: geometry.bytesPerRow)
                if y == page { row[1] = format == .black1 ? 0x10 : 0 }
                try row.withUnsafeBytes { try backend.writeRow($0, to: &sink) }
            }
            try backend.endPage(to: &sink)
            skipped.append(backend.skippedLastPage)
        }
        try backend.endJob(to: &sink)
        return (sink.bytes, skipped)
    }

    /// Leaving a page out has to give the job that would have been without it, in every language.
    private func check(_ format: PixelFormat, _ backend: some PDLBackend, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let without = try print([3, 0], format: format, enabled: false, with: backend)
        let with = try print([nil, 3, nil, 0, nil], format: format, enabled: true, with: backend)
        #expect(with.job == without.job, sourceLocation: sourceLocation)
        #expect(with.skipped == [true, false, true, false, true], sourceLocation: sourceLocation)
        #expect(without.skipped == [false, false], sourceLocation: sourceLocation)

        let kept = try print([nil, 3], format: format, enabled: false, with: backend)
        #expect(kept.skipped == [false, false] && kept.job.count > without.job.count / 2, sourceLocation: sourceLocation)
        #expect(kept.job != (try print([3], format: format, enabled: false, with: backend).job), sourceLocation: sourceLocation)
    }

    @Test func blankPagesLeaveNoTrace() throws {
        var options = JobOptions()
        options.duplex = .longEdge
        try check(.rgb8, PCLXLBackend(options: options))
        try check(.rgb8, XL2HBBackend(options: options))
        try check(.gray8, XL2HBBackend(options: options))
        try check(.black1, BrotherMonoBackend(options: options))
    }

    @Test func anEntirelyBlankJobSendsNothing() throws {
        let options = JobOptions()
        #expect(try print([nil, nil], format: .rgb8, enabled: true, with: XL2HBBackend(options: options)).job.isEmpty)
        #expect(try print([nil], format: .black1, enabled: true, with: BrotherMonoBackend(options: options)).job.isEmpty)
        #expect(try !print([nil], format: .rgb8, enabled: false, with: PCLXLBackend(options: options)).job.isEmpty)
    }
}
