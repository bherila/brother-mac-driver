import Testing

@testable import BrotherPDL

/// `PCLXLBackendTests` has the rest of the backend; this is the one attribute that is a guess.
@Suite struct PCLXLMediaTypeTests {
    private func job(_ type: JobOptions.MediaType) throws -> [UInt8] {
        var options = JobOptions()
        options.mediaType = type
        var backend = PCLXLBackend(options: options)
        var sink = ByteBuffer()
        try backend.beginJob(to: &sink)
        try backend.beginPage(PageGeometry(width: 5100, height: 6600, dpi: 600, format: .gray8), to: &sink)
        try backend.endPage(to: &sink)
        try backend.endJob(to: &sink)
        return sink.bytes
    }

    @Test func plainPaperSaysNothingAndTheRestIsWellFormed() throws {
        for type in PrinterModel.Backend.pclxl.mediaTypes {
            let bytes = try job(type)
            let begin = try #require(try PCLXLReader.parse(bytes).operators.first { $0.tag == PCLXLOperator.beginPage.rawValue })
            #expect(begin[.mediaType] == (type == .plain ? nil : .bytes(Array(type.xl2hbName.utf8))), "\(type)")
            #expect(!PCLXLValidator.check(job: bytes).hasPolicyViolations, "\(type)")
        }
    }
}
