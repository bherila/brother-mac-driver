/// The image data of an XL2HB page: per-plane blocks of compressed rows, in the order Brother's
/// filter sends them.
///
/// Observed from Brother's Linux filter for the HL-3140CW (bherila/brother-mac-driver#21); see
/// `XL2HBPlaneCodec` and `docs/protocol-notes.md`.
///
/// Each `ReadImage` carries `StartLine`, `BlockHeight`, `CompressMode=1` and `CommentData=<plane>`,
/// then one block:
///
/// ```
/// u16 method               4, or 12 in a "Fine" image; BeginImage's CommentData repeats it
/// u16 codec                XL2HBPlaneCodec.headerWord, 1034 or 532; 0 in a "Fine" image
/// u16 bytes per row
/// u16 rows
/// u32 block length         header to checksum inclusive
/// u16 0
/// per row: u16 n, n bytes of compressed row, zeros to a multiple of 4, u16 n again
/// u16 0                    end of rows
/// u8  checksum             makes the block's bytes sum to 0 modulo 256
/// ```
///
/// All big-endian, although the stream around it declares `binaryLowByteFirst`.
public enum XL2HBBlock {
    static let headerLength = 14

    /// A block is closed once its framed rows reach this many bytes. Every split for size in the
    /// reference corpus happened at a total between 26988 and 26988 + one row; a controlled run
    /// put rows totalling 26980 and 26984 in one block. Framed rows are multiples of 4 bytes, so
    /// "at least 26988" and "more than 26984" are the same rule.
    public static let closeAtFramedBytes = 26988

    static func framedLength(_ row: [UInt8]) -> Int { 4 + (row.count + 3) & ~3 }

    public static func encode(codec: XL2HBRowFormat, bytesPerRow: Int, rows: [[UInt8]]) -> [UInt8] {
        var block: [UInt8] = []
        block.reserveCapacity(headerLength + rows.reduce(0) { $0 + framedLength($1) } + 3)
        func be16(_ value: Int) { block += [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
        let length = headerLength + rows.reduce(0) { $0 + framedLength($1) } + 3
        be16(codec.method)
        be16(codec.codecWord)
        be16(bytesPerRow)
        be16(rows.count)
        be16(length >> 16)
        be16(length & 0xFFFF)
        be16(0)
        for row in rows {
            be16(row.count)
            block += row
            block += [UInt8](repeating: 0, count: (4 - row.count % 4) % 4)
            be16(row.count)
        }
        be16(0)
        block.append(UInt8(truncatingIfNeeded: 0 &- block.reduce(0) { $0 &+ Int($1) }))
        return block
    }

    public struct Decoded: Equatable, Sendable {
        public var codec: XL2HBRowFormat
        public var bytesPerRow: Int
        /// Compressed rows, as sent.
        public var rows: [[UInt8]]
    }

    public static func decode(_ block: [UInt8]) throws -> Decoded {
        func be16(_ at: Int) throws -> Int {
            guard at + 2 <= block.count else { throw PCLXLError.truncated(offset: at) }
            return Int(block[at]) << 8 | Int(block[at + 1])
        }
        guard block.count >= headerLength + 3 else { throw PCLXLError.truncated(offset: block.count) }
        guard let codec = XL2HBRowFormat(method: try be16(0), codecWord: try be16(2)) else {
            throw PCLXLError.malformed("XL2HB block names unknown method \(try be16(0)), codec \(try be16(2))")
        }
        let bytesPerRow = try be16(4)
        let rowCount = try be16(6)
        let length = try be16(8) << 16 | be16(10)
        guard length == block.count else {
            throw PCLXLError.malformed("XL2HB block says \(length) bytes and has \(block.count)")
        }
        guard block.reduce(0, { $0 &+ Int($1) }) & 0xFF == 0 else { throw PCLXLError.malformed("XL2HB block checksum") }
        var rows: [[UInt8]] = []
        var offset = headerLength
        while true {
            let count = try be16(offset)
            if count == 0 { break }
            let padded = (count + 3) & ~3
            guard try be16(offset + 2 + padded) == count else {
                throw PCLXLError.malformed("XL2HB row at \(offset) has mismatched lengths")
            }
            rows.append(Array(block[offset + 2..<offset + 2 + count]))
            offset += 4 + padded
        }
        guard offset + 3 == block.count, rows.count == rowCount else {
            throw PCLXLError.malformed("XL2HB block declares \(rowCount) rows and carries \(rows.count)")
        }
        return Decoded(codec: codec, bytesPerRow: bytesPerRow, rows: rows)
    }
}

/// Turns four planes, fed one line at a time, into the `ReadImage` operators of a page.
///
/// The order matches Brother's filter: lines top to bottom, and within a line planes 1, 2, 3, 0
/// (C, M, Y, K under the reading in `docs/protocol-notes.md`). A plane's open block is sent when a
/// line with nothing on that plane arrives, when it reaches `XL2HBBlock.closeAtFramedBytes`, or
/// at the end of the page. Lines with nothing on a plane are not sent for it at all.
///
/// With `bottomUp`, the last line fed is the first one sent, which is how the back of a long-edge
/// duplex sheet goes out. That needs the whole page before the first block, so its rows are held —
/// compressed, which is a few megabytes for a full page — until `finish`.
public struct XL2HBImageEncoder {
    public static let planeOrder = [1, 2, 3, 0]

    public let bytesPerRow: Int
    private let formats: [XL2HBRowFormat]
    private let bottomUp: Bool
    private var line = 0
    private var open: [(start: Int, rows: [[UInt8]], framed: Int)?] = [nil, nil, nil, nil]
    /// Compressed rows waiting for the end of a bottom-up page, four planes to a line.
    private var held: [[UInt8]] = []

    public init(bytesPerRow: Int, bottomUp: Bool = false, fine: Bool = false) {
        self.bytesPerRow = bytesPerRow
        formats = (0..<4).map { .forPlane($0, fine: fine) }
        self.bottomUp = bottomUp
    }

    /// `planes[n]` is plane n's row for this line, `bytesPerRow` bytes, laid out as its `XL2HBRowFormat` says.
    public mutating func writeLine(_ planes: [UnsafeRawBufferPointer], to sink: inout some ByteSink) throws {
        precondition(planes.count == 4 && planes.allSatisfy { $0.count == bytesPerRow })
        // An empty array stands for a row with no ink; a compressed row is never empty.
        var rows: [[UInt8]] = [[], [], [], []]
        for plane in 0..<4 where planes[plane].contains(where: { $0 != 0 }) {
            formats[plane].encode(row: planes[plane], into: &rows[plane])
        }
        if bottomUp {
            held += rows
        } else {
            try append(rows[...], to: &sink)
        }
    }

    /// A line with no ink on any plane.
    public mutating func writeBlankLine(to sink: inout some ByteSink) throws {
        if bottomUp {
            held += [[], [], [], []]
        } else {
            try append([[], [], [], []], to: &sink)
        }
    }

    /// Sends what is still open. A bottom-up page is sent here, and must have been fed every line.
    public mutating func finish(to sink: inout some ByteSink) throws {
        for start in stride(from: held.count - 4, through: 0, by: -4) {
            try append(held[start..<start + 4], to: &sink)
        }
        held = []
        for plane in Self.planeOrder { try flush(plane, to: &sink) }
    }

    private mutating func append(_ rows: ArraySlice<[UInt8]>, to sink: inout some ByteSink) throws {
        for plane in Self.planeOrder {
            let row = rows[rows.startIndex + plane]
            guard !row.isEmpty else {
                try flush(plane, to: &sink)
                continue
            }
            // Taken out while it is changed, so that its rows are appended to and not copied.
            var block = open[plane] ?? (start: line, rows: [], framed: 0)
            open[plane] = nil
            block.rows.append(row)
            block.framed += XL2HBBlock.framedLength(row)
            open[plane] = block
            if block.framed >= XL2HBBlock.closeAtFramedBytes { try flush(plane, to: &sink) }
        }
        line += 1
    }

    private mutating func flush(_ plane: Int, to sink: inout some ByteSink) throws {
        guard let block = open[plane] else { return }
        open[plane] = nil
        let data = XL2HBBlock.encode(codec: formats[plane], bytesPerRow: bytesPerRow, rows: block.rows)
        var writer = PCLXLWriter()
        writer.uint16(block.start, .startLine)
        writer.uint16(block.rows.count, .blockHeight)
        writer.ubyte(1, .compressMode)
        writer.uint16(plane, .commentData)
        writer.op(.readImage)
        writer.dataLength(data.count)
        try sink.write(writer.take())
        try sink.write(data)
    }
}
