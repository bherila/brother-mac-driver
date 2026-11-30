import Testing

@testable import BrotherPDL

// A DeltaRow row carries its byte count in two bytes, so a row whose delta data passes 65535
// bytes cannot be described. Writing the count modulo 65536 produced a corrupt image with no
// error (found in the second review asked for in bherila/brother-mac-driver#24); the codec now
// refuses such a row and the backend sends that band as RLE instead.

/// Bytes from a fixed linear congruential generator, so a failure reproduces.
private func noise(count: Int, seed: UInt64) -> [UInt8] {
    var state = seed
    return (0..<count).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return UInt8(truncatingIfNeeded: state >> 33)
    }
}

@Suite struct PCLXLDeltaRowLimitTests {
    @Test func aRowWhoseDeltaFitsTheCountIsEncoded() throws {
        // Noise costs about 9/8 of its width: 50000 bytes is about 56250 bytes of delta.
        let row = noise(count: 50_000, seed: 1)
        var codec = PCLXLDeltaRow(bytesPerRow: row.count)
        var output: [UInt8] = []
        let fitted = row.withUnsafeBytes { codec.encode(row: $0, into: &output) }
        #expect(fitted)
        let length = Int(output[0]) | Int(output[1]) << 8
        #expect(length == output.count - 2)
        #expect(try PCLXLDeltaRow.decode(output, bytesPerRow: row.count, rowCount: 1) == row)
    }

    @Test func aRowWhoseDeltaOutgrowsTheCountIsRefusedAndLeavesTheOutputAlone() {
        // 60000 bytes of noise is about 67500 bytes of delta, which a 2-byte count cannot hold.
        let row = noise(count: 60_000, seed: 2)
        var codec = PCLXLDeltaRow(bytesPerRow: row.count)
        var output: [UInt8] = [0xAB, 0xCD]
        let fitted = row.withUnsafeBytes { codec.encode(row: $0, into: &output) }
        #expect(!fitted)
        #expect(output == [0xAB, 0xCD])
    }

    @Test func theBackendSendsABandTooWideForDeltaRowAsRLEAndTheRestAsDeltaRow() throws {
        // 20000 colour pixels is 60000 bytes a row. The first band is a row of colour noise
        // across the whole width, whose delta cannot be counted; the second is a small patch.
        let width = 20_000
        let height = 130
        let geometry = PageGeometry(width: width, height: height, dpi: 600, format: .rgb8)
        var pixels = [UInt8](repeating: 0xFF, count: geometry.bytesPerRow * height)
        pixels.replaceSubrange(0..<geometry.bytesPerRow, with: noise(count: geometry.bytesPerRow, seed: 3))
        for row in 128..<130 {
            for column in 10..<20 {
                let index = row * geometry.bytesPerRow + column * 3
                pixels.replaceSubrange(index..<index + 3, with: [0x10, 0x80, 0xF0])
            }
        }

        var options = JobOptions()
        options.compression = .deltaRow
        var sink = ByteBuffer()
        var backend = PCLXLBackend(options: options)
        try backend.beginJob(to: &sink)
        try backend.beginPage(geometry, to: &sink)
        try pixels.withUnsafeBytes { buffer in
            for row in 0..<height {
                let start = row * geometry.bytesPerRow
                try backend.writeRow(UnsafeRawBufferPointer(rebasing: buffer[start..<start + geometry.bytesPerRow]), to: &sink)
            }
        }
        try backend.endPage(to: &sink)
        try backend.endJob(to: &sink)

        let stream = try PCLXLReader.parse(sink.bytes)
        let modes = stream.operators
            .filter { PCLXLOperator(rawValue: $0.tag) == .readImage }
            .map { $0[.compressMode]?.intValue }
        #expect(modes == [Int(PCLXLCompressMode.rle.rawValue), Int(PCLXLCompressMode.deltaRow.rawValue)])

        let pages = try PCLXLRenderer.pages(of: stream)
        #expect(pages.count == 1)
        #expect(try pages[0].composite(width: width, height: height, format: .rgb8) == pixels)
        #expect(PCLXLValidator.check(stream).filter { $0.category == .protocolViolation }.isEmpty)
    }
}
