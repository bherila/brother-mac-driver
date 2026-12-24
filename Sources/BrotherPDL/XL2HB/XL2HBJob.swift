/// One page of an XL2HB job as `BeginPage` and `BeginImage` describe it.
///
/// Laid out the way Brother's HL-3140CW Linux filter lays out its own: every setting here is one that
/// was changed on that filter to see what its output did (`docs/protocol-notes.md`), and
/// `XL2HBReferenceTests` holds this to its bytes. No printer has been sent one of these jobs.
public struct XL2HBPage: Sendable, Equatable {
    public enum Duplex: Sendable, Equatable {
        case none
        case longEdge
        case shortEdge
    }

    public enum Source: Int, Sendable {
        case auto = 1
        case manual = 2
        case tray1 = 1001
    }

    public var paper: XL2HBPaper
    public var source = Source.auto
    public var mediaType = "dRegular"
    public var duplex = Duplex.none
    /// The back of a long-edge duplex sheet. Its lines are sent last first, each still left to
    /// right, and `BeginPage` says so with a `CommentData` of 16. Turning the sheet's image round
    /// takes a mirror across as well, which the filter does not do: presumably 16 asks for it.
    public var bottomUp = false

    /// Brother's "Fine": nine amounts of toner to a pixel instead of two, at the same 600 dpi.
    public var fine = false

    public init(paper: XL2HBPaper) { self.paper = paper }

    public static let letter = XL2HBPage(paper: .letter)

    public var height: Int { paper.height }
    /// Pixels to a row as sent, which is always 4 bytes' worth: `SourceWidth`.
    public var pixelsPerRow: Int { Self.pixelsPerRow(paper.width, fine: fine) }
    public var bytesPerRow: Int { pixelsPerRow / (fine ? 2 : 8) }

    /// 4900 pixels become 4928 at one bit each, and 4904 at four.
    static func pixelsPerRow(_ width: Int, fine: Bool) -> Int {
        let unit = fine ? 8 : 32
        return (width + unit - 1) / unit * unit
    }
}

/// What holds for a whole XL2HB job.
public struct XL2HBSettings: Sendable, Equatable {
    public var colorMode = JobOptions.ColorMode.auto
    /// `YYYYMMDDhhmmss`. Brother's filter sends the wall clock; nil leaves the line out.
    public var jobTime: String?
    public var improveOutput = JobOptions.ImproveOutput.off
    /// Sent for a colour job only. The dots change as well: `XL2HBSeparation.richBlack`.
    public var enhanceBlack = false
    /// Goes with `XL2HBPage.fine`, on every page.
    public var fine = false

    public init(colorMode: JobOptions.ColorMode = .auto, jobTime: String? = nil) {
        self.colorMode = colorMode
        self.jobTime = jobTime
    }

    public init(_ options: JobOptions) {
        self.init(colorMode: options.colorMode, jobTime: options.jobTime)
        improveOutput = options.improveOutput
        enhanceBlack = options.enhanceBlack && options.colorMode != .mono
        fine = options.fine
    }
}

public enum XL2HBJob {
    static let streamHeader = ") BROTHER XL2HB;1;0"
    /// `CommentData` on the `BeginPage` of a bottom-up page.
    static let bottomUpComment: UInt8 = 16
    /// `DuplexPageMode` as Brother's filter sends it: 0 for long edge, 129 for short edge. In
    /// PCL XL 0 is short-edge binding and 129 does not exist, so this is Brother's own reading.
    static let longEdgeMode: UInt8 = 0
    static let shortEdgeMode: UInt8 = 129

    /// The PJL Brother's filter sends. The settings this driver does not offer keep its defaults;
    /// toner saving is among the constants because the filter does it by printing lighter and
    /// leaves ECONOMODE off.
    public static func pjlHeader(_ settings: XL2HBSettings) -> [UInt8] {
        let mono = settings.colorMode == .mono
        var lines = ["@PJL "]
        if let time = settings.jobTime { lines.append("@PJL SET JOBTIME = \"\(time)\"") }
        lines += [
            "@PJL SET ECONOMODE=OFF", "@PJL SET RENDERMODE=\(mono ? "GRAYSCALE" : "COLOR")",
            "@PJL SET COLORADAPT=\(settings.colorMode == .auto ? "ON" : "OFF")",
            "@PJL SET LESSPAPERCURL=\(settings.improveOutput == .lessPaperCurl ? "ON" : "OFF")",
            "@PJL SET FIXINTENSITYUP=\(settings.improveOutput == .fixIntensity ? "ON" : "OFF")",
            "@PJL SET APTMODE=\(settings.fine ? "ON4" : "OFF")",
        ]
        if !mono {
            lines += ["@PJL SET IMPROVEGRAY=OFF", "@PJL SET UCRGCRFORIMAGE=\(settings.enhanceBlack ? "ON" : "OFF")"]
        }
        lines += ["@PJL SET RESOLUTION=600", "@PJL ENTER LANGUAGE=XL2HB"]
        return PJL.uel + Array((lines.joined(separator: "\n") + "\n\(streamHeader)\n").utf8)
    }

    /// `BeginImage`'s `CommentData`: `0, 3`, then 1 for a colour job and 0 for a grayscale one, then
    /// per plane `1, 5, plane, method, codec`. The same whatever planes carry ink; what the fields mean
    /// beyond the block's method and codec words is not established.
    static func imageComment(mono: Bool, fine: Bool) -> [Int] {
        [0, 3, mono ? 0 : 1]
            + (0..<4).flatMap { plane in
                let format = XL2HBRowFormat.forPlane(plane, fine: fine)
                return [1, 5, plane, format.method, format.codecWord]
            }
    }

    public static var sessionHeader: [UInt8] {
        var out = Tags()
        out.ubyte(0, .measure)
        out.uint16XY(600, 600, .unitsPerMeasure)
        out.op(.beginSession)
        out.ubyte(0, .sourceType)
        out.ubyte(1, .dataOrg)
        out.op(.openDataSource)
        return out.bytes
    }

    /// `BeginPage` to `BeginImage`.
    public static func pageHeader(_ page: XL2HBPage, mono: Bool) -> [UInt8] {
        var out = Tags()
        if page.bottomUp { out.ubyte(bottomUpComment, .commentData) }
        out.ubyte(0, .orientation)
        if let source = UInt8(exactly: page.source.rawValue) {
            out.ubyte(source, .mediaSource)
        } else {
            out.uint16(page.source.rawValue, .mediaSource)
        }
        out.size(page.paper.size)
        out.ubyteArray(Array(page.mediaType.utf8), .mediaType)
        switch page.duplex {
        case .none: out.ubyte(0, .simplexPageMode)
        case .longEdge: out.ubyte(longEdgeMode, .duplexPageMode)
        case .shortEdge: out.ubyte(shortEdgeMode, .duplexPageMode)
        }
        out.op(.beginPage)
        out.sint16XY(XL2HBPaper.origin, XL2HBPaper.origin, .pageOrigin)
        out.op(.setPageOrigin)
        out.ubyte(0, .colorMapping)
        out.ubyte(page.fine ? 1 : 0, .colorDepth)
        out.uint16(page.pixelsPerRow, .sourceWidth)
        out.uint16(page.paper.declaredHeight, .sourceHeight)
        out.uint16XY(page.pixelsPerRow, page.paper.declaredHeight, .destinationSize)
        out.uint16Array(imageComment(mono: mono, fine: page.fine), .commentData)
        out.uint16(0, .pageCopies)
        out.op(.beginImage)
        return out.bytes
    }

    public static var pageTrailer: [UInt8] {
        var out = Tags()
        out.op(.endImage)
        out.uint16(0, .pageCopies)
        out.op(.endPage)
        return out.bytes
    }

    public static var trailer: [UInt8] {
        var out = Tags()
        out.op(.closeDataSource)
        out.op(.endSession)
        return out.bytes + PJL.uel + PJL.uel
    }

    /// A page and its ink. `planes[n][y]` is plane n's row y, `page.height` rows of
    /// `page.bytesPerRow` bytes, in reading order whichever way the page is sent: a bit to a pixel, or on a
    /// fine page four, holding 0 to 8.
    public struct PlanarPage: Equatable, Sendable {
        public var page: XL2HBPage
        public var planes: [[[UInt8]]]

        public init(page: XL2HBPage, planes: [[[UInt8]]]) {
            self.page = page
            self.planes = planes
        }
    }

    /// A whole job around planes already halftoned.
    public static func write(_ pages: [PlanarPage], settings: XL2HBSettings, to sink: inout some ByteSink) throws {
        try sink.write(pjlHeader(settings) + sessionHeader)
        for item in pages {
            let page = item.page
            let planes = item.planes
            precondition(planes.count == 4 && planes.allSatisfy { $0.count == page.height })
            try sink.write(pageHeader(page, mono: settings.colorMode == .mono))
            var image = XL2HBImageEncoder(bytesPerRow: page.bytesPerRow, bottomUp: page.bottomUp, fine: page.fine)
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
            try sink.write(pageTrailer)
        }
        try sink.write(trailer)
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

    mutating func size(_ size: XL2HBPaper.Size) {
        switch size {
        case .code(let code): ubyte(code, .mediaSize)
        case .name(let name): ubyteArray(Array(name.utf8), .mediaSize)
        case .custom(let width, let height):
            uint16XY(width, height, .customMediaSize)
            ubyte(PCLXLMeasure.tenthsOfAMillimeter.rawValue, .customMediaSizeUnits)
        }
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
