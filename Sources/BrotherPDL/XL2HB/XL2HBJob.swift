/// A one-page XL2HB job around four 1-bit planes, laid out the way Brother's filter lays out its own.
///
/// PROTOTYPE (bherila/brother-mac-driver#21). The envelope is the one Brother's HL-3140CW filter writes
/// with its default settings (US Letter, plain paper, colour, 600 dpi), byte for byte; only that
/// configuration has been compared. Other paper sizes, media types, options and multi-page jobs
/// have not been looked at, and no printer has been sent one of these jobs. The colour path —
/// RGB to CMYK and halftoning against Brother's tables — is not here: the caller supplies planes.
public struct XL2HBPage: Sendable {
    /// Pixels across and down, as Brother's `paperinfij2` gives them: US Letter is 4900 x 6400.
    public var width: Int
    public var height: Int
    /// PCL XL MediaSize code; 0 is Letter, the only one compared.
    public var mediaSize: UInt8 = 0
    public var mediaType = "dRegular"

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public static let letter = XL2HBPage(width: 4900, height: 6400)

    /// Rows are padded to a multiple of 4 bytes; 4900 pixels become 616 bytes and a SourceWidth of 4928.
    public var bytesPerRow: Int { (width + 31) / 32 * 4 }
}

public enum XL2HBJob {
    /// The PJL Brother's filter sends with its default settings. `JOBTIME` is the wall clock there;
    /// it is a parameter here so that a job can be compared with one of Brother's.
    public static func pjlHeader(jobTime: String) -> [UInt8] {
        let lines = [
            "@PJL ", "@PJL SET JOBTIME = \"\(jobTime)\"", "@PJL SET ECONOMODE=OFF", "@PJL SET RENDERMODE=COLOR",
            "@PJL SET COLORADAPT=ON", "@PJL SET LESSPAPERCURL=OFF", "@PJL SET FIXINTENSITYUP=OFF",
            "@PJL SET APTMODE=OFF", "@PJL SET IMPROVEGRAY=OFF", "@PJL SET UCRGCRFORIMAGE=OFF",
            "@PJL SET RESOLUTION=600", "@PJL ENTER LANGUAGE=XL2HB",
        ]
        return PJL.uel + Array((lines.joined(separator: "\n") + "\n) BROTHER XL2HB;1;0\n").utf8)
    }

    /// `BeginImage`'s `CommentData`: `0, 3, 1`, then per plane `1, 5, plane, 4, codec`. Constant
    /// across every page tried, whatever planes carried ink; what the fields mean beyond the codec
    /// word and the block method 4 is not established.
    static var imageComment: [Int] {
        [0, 3, 1] + (0..<4).flatMap { [1, 5, $0, XL2HBBlock.method, XL2HBPlaneCodec.forPlane[$0].headerWord] }
    }

    /// Everything from `BeginSession` to `BeginImage`.
    public static func pageHeader(_ page: XL2HBPage) -> [UInt8] {
        var out = Tags()
        out.ubyte(0, .measure)
        out.uint16XY(600, 600, .unitsPerMeasure)
        out.op(.beginSession)
        out.ubyte(0, .sourceType)
        out.ubyte(1, .dataOrg)
        out.op(.openDataSource)
        out.ubyte(0, .orientation)
        out.ubyte(1, .mediaSource)
        out.ubyte(page.mediaSize, .mediaSize)
        out.ubyteArray(Array(page.mediaType.utf8), .mediaType)
        out.ubyte(0, .simplexPageMode)
        out.op(.beginPage)
        // 100 units at 600 per inch is the 12 pt margin Brother's driver uses on every edge.
        out.sint16XY(100, 100, .pageOrigin)
        out.op(.setPageOrigin)
        out.ubyte(0, .colorMapping)
        out.ubyte(0, .colorDepth)
        out.uint16(page.bytesPerRow * 8, .sourceWidth)
        out.uint16(page.height, .sourceHeight)
        out.uint16XY(page.bytesPerRow * 8, page.height, .destinationSize)
        out.uint16Array(imageComment, .commentData)
        out.uint16(0, .pageCopies)
        out.op(.beginImage)
        return out.bytes
    }

    /// `EndImage` to the end of the job.
    public static var trailer: [UInt8] {
        var out = Tags()
        out.op(.endImage)
        out.uint16(0, .pageCopies)
        out.op(.endPage)
        out.op(.closeDataSource)
        out.op(.endSession)
        return out.bytes + PJL.uel + PJL.uel
    }

    /// A whole job. `planes[n][y]` is plane n's row y, `page.bytesPerRow` bytes each.
    public static func write(
        page: XL2HBPage, planes: [[[UInt8]]], jobTime: String, to sink: inout some ByteSink
    ) throws {
        precondition(planes.count == 4 && planes.allSatisfy { $0.count == page.height })
        try sink.write(pjlHeader(jobTime: jobTime))
        try sink.write(pageHeader(page))
        var image = XL2HBImageEncoder(bytesPerRow: page.bytesPerRow)
        for y in 0..<page.height {
            try planes[0][y].withUnsafeBytes { k in
                try planes[1][y].withUnsafeBytes { c in
                    try planes[2][y].withUnsafeBytes { m in
                        try planes[3][y].withUnsafeBytes { yellow in
                            try image.writeLine([k, c, m, yellow], to: &sink)
                        }
                    }
                }
            }
        }
        try image.finish(to: &sink)
        try sink.write(trailer)
    }

    /// The planes of a one-page job, decoded. Each is `height` rows of `bytesPerRow` bytes.
    public struct Decoded: Equatable, Sendable {
        public var width: Int
        public var height: Int
        public var bytesPerRow: Int
        public var planes: [[[UInt8]]]
    }

    public static func decode(_ job: [UInt8]) throws -> Decoded {
        let stream = try PCLXLReader.parse(job)
        guard stream.streamHeader.hasPrefix(") BROTHER XL2HB") else {
            throw PCLXLError.malformed("not an XL2HB stream: \(stream.streamHeader)")
        }
        var decoded: Decoded?
        for record in stream.operators {
            switch PCLXLOperator(rawValue: record.tag) {
            case .beginImage:
                guard decoded == nil else {
                    throw PCLXLError.malformed("more than one XL2HB image; only one page is modelled")
                }
                // Brother writes both as uint16; anything outside that, or signed and negative, is a
                // damaged job, and must be refused before it sizes an allocation.
                guard let width = record[.sourceWidth]?.intValue, let height = record[.sourceHeight]?.intValue,
                    (8...65535).contains(width), width % 8 == 0, (1...65535).contains(height)
                else { throw PCLXLError.malformed("BeginImage without a usable SourceWidth/SourceHeight") }
                let empty = [[UInt8]](repeating: [UInt8](repeating: 0, count: width / 8), count: height)
                decoded = Decoded(
                    width: width, height: height, bytesPerRow: width / 8, planes: [empty, empty, empty, empty])
            case .readImage:
                guard let page = decoded, let data = record.data, let plane = record[.commentData]?.intValue,
                    (0..<4).contains(plane), let start = record[.startLine]?.intValue,
                    let blockHeight = record[.blockHeight]?.intValue
                else { throw PCLXLError.malformed("ReadImage outside an XL2HB image or without its attributes") }
                let block = try XL2HBBlock.decode(data)
                // Both ends checked: a signed StartLine can be negative in a damaged job.
                guard block.codec == XL2HBPlaneCodec.forPlane[plane], block.bytesPerRow == page.bytesPerRow,
                    block.rows.count == blockHeight, start >= 0, start + blockHeight <= page.height
                else { throw PCLXLError.malformed("XL2HB block disagrees with its ReadImage or the image") }
                for (index, row) in block.rows.enumerated() {
                    // In place: copying the page out and back would copy every plane for each block.
                    let pixels = try block.codec.decode(row[...], bytesPerRow: page.bytesPerRow)
                    decoded?.planes[plane][start + index] = pixels
                }
            default:
                break
            }
        }
        guard let page = decoded else { throw PCLXLError.malformed("XL2HB job without an image") }
        return page
    }
}

/// The few PCL XL shapes the XL2HB envelope needs beyond `PCLXLWriter`'s.
private struct Tags {
    var bytes: [UInt8] = []

    mutating func op(_ op: PCLXLOperator) { bytes.append(op.rawValue) }

    mutating func ubyte(_ value: UInt8, _ attribute: PCLXLAttribute) {
        bytes += [PCLXLDataTag.ubyte.rawValue, value]
        attr(attribute)
    }

    mutating func uint16(_ value: Int, _ attribute: PCLXLAttribute) {
        bytes.append(PCLXLDataTag.uint16.rawValue)
        le16(value)
        attr(attribute)
    }

    mutating func uint16XY(_ x: Int, _ y: Int, _ attribute: PCLXLAttribute) {
        bytes.append(PCLXLDataTag.uint16XY.rawValue)
        le16(x)
        le16(y)
        attr(attribute)
    }

    mutating func sint16XY(_ x: Int, _ y: Int, _ attribute: PCLXLAttribute) {
        bytes.append(PCLXLDataTag.sint16XY.rawValue)
        le16(x)
        le16(y)
        attr(attribute)
    }

    /// A ubyte array with a ubyte count, as Brother writes `MediaType`.
    mutating func ubyteArray(_ values: [UInt8], _ attribute: PCLXLAttribute) {
        bytes += [PCLXLDataTag.ubyteArray.rawValue, PCLXLDataTag.ubyte.rawValue, UInt8(values.count)] + values
        attr(attribute)
    }

    /// A uint16 array with a uint16 count, as Brother writes `BeginImage`'s `CommentData`.
    mutating func uint16Array(_ values: [Int], _ attribute: PCLXLAttribute) {
        bytes += [PCLXLDataTag.uint16Array.rawValue, PCLXLDataTag.uint16.rawValue]
        le16(values.count)
        for value in values { le16(value) }
        attr(attribute)
    }

    private mutating func attr(_ attribute: PCLXLAttribute) {
        bytes += [PCLXLStructureTag.attributeUByte, attribute.rawValue]
    }

    private mutating func le16(_ value: Int) {
        bytes += [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
    }
}
