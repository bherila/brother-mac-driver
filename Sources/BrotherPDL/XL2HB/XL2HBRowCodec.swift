/// One plane's row compression in Brother's XL2HB (`CompressMode=1` inside a Brother XL2HB stream).
///
/// Everything here (bherila/brother-mac-driver#21) was worked out by running Brother's own
/// Linux filter on synthetic pages and reading what it wrote (`scripts/xl2hb-reference.sh`,
/// `scripts/xl2hb-corpus.py`); `docs/protocol-notes.md` records how. It agrees byte for byte with
/// that filter on every row tried. No printer has been shown one of these jobs.
///
/// Despite the `CompressMode` value, this is not PCL XL's RLE. A row of 1-bit pixels is read as a
/// string of fixed-width symbols — 10 bits for K and Y, 20 bits for C and M, the last one padded
/// with zero bits — and the symbols are sent as three kinds of token:
///
/// - run, `1` + count field + one symbol: that symbol `count` times. The token fills whole bytes
///   (16 bits for 10-bit symbols, 24 for 20-bit), so the count field is 5 or 3 bits.
/// - literal, `01` + 6-bit field: `count` symbols follow verbatim, then zero bits to a byte boundary.
/// - copy, `00` + 6-bit field: each of `count` symbols repeats the one `copyDistance` symbols
///   before it (4 for 10-bit symbols, 2 for 20-bit); before the start of the row, that is zero.
///
/// A field at its maximum is followed by extension bytes that are added to it, continuing while a
/// byte is 255 — the same scheme as brlaser's mono format. Runs and copies carry `count - 1`,
/// literals `count - 2`. Every token, and so every extension byte, starts on a byte boundary.
public struct XL2HBPlaneCodec: Sendable, Equatable {
    public let symbolBits: Int
    public let copyDistance: Int

    /// K and Y. The block header and `BeginImage`'s `CommentData` carry it as 1034 (0x040A).
    public static let narrow = XL2HBPlaneCodec(symbolBits: 10, copyDistance: 4)
    /// C and M, carried as 532 (0x0214).
    public static let wide = XL2HBPlaneCodec(symbolBits: 20, copyDistance: 2)

    /// The codec Brother's filter used for each plane, indexed by plane number (0 K, 1 C, 2 M, 3 Y).
    public static let forPlane: [XL2HBPlaneCodec] = [.narrow, .wide, .wide, .narrow]

    public init(symbolBits: Int, copyDistance: Int) {
        precondition((1...24).contains(symbolBits) && copyDistance >= 1)
        self.symbolBits = symbolBits
        self.copyDistance = copyDistance
    }

    /// The 16-bit word that names this codec in the stream: copy distance, then symbol width.
    /// Reading it that way is an interpretation; that the two observed values select these two
    /// behaviours is not.
    public var headerWord: Int { copyDistance << 8 | symbolBits }

    public init?(headerWord: Int) {
        guard let codec = [Self.narrow, .wide].first(where: { $0.headerWord == headerWord }) else { return nil }
        self = codec
    }

    var runFieldBits: Int { (1 + symbolBits + 7) / 8 * 8 - 1 - symbolBits }

    public func symbolCount(bytesPerRow: Int) -> Int { (bytesPerRow * 8 + symbolBits - 1) / symbolBits }

    /// Appends the compressed form of `row` (1 bit per pixel, MSB first, 1 = toner) to `output`,
    /// choosing tokens the way Brother's filter does, so the result is byte-identical to its own.
    ///
    /// The choice, inferred from every token in the reference corpus and then from rows built to
    /// separate the candidates: copies and runs are only taken when they cover at least two
    /// symbols, and each takes everything it can. Which is tried first depends on what came
    /// before. After a literal symbol — including one sent alone as a run of one — a copy wins over
    /// a run, even a longer run. At the start of a row and after a run of two or more, a run wins
    /// over a copy, even a longer copy. A symbol that starts neither joins a literal.
    public func encode(row: UnsafeRawBufferPointer, into output: inout [UInt8]) {
        let symbols = Self.symbols(of: row, bits: symbolBits)
        let count = symbols.count
        var writer = BitWriter()
        var literalStart = -1

        func flushLiteral(upTo end: Int) {
            guard literalStart >= 0 else { return }
            let length = end - literalStart
            if length == 1 {
                writeRun(symbols[literalStart], count: 1, &writer)
            } else {
                writer.bits(0b01, 2)
                writeCount(length - 2, fieldBits: 6, &writer)
                for index in literalStart..<end { writer.bits(symbols[index], symbolBits) }
                writer.align()
            }
            literalStart = -1
        }

        var position = 0
        while position < count {
            var copy = 0
            while position + copy < count {
                let source = position + copy - copyDistance
                guard symbols[position + copy] == (source >= 0 ? symbols[source] : 0) else { break }
                copy += 1
            }
            var run = 1
            while position + run < count, symbols[position + run] == symbols[position] { run += 1 }
            let copyFirst = literalStart >= 0
            if copy >= 2 && (copyFirst || run < 2) {
                flushLiteral(upTo: position)
                writer.bits(0b00, 2)
                writeCount(copy - 1, fieldBits: 6, &writer)
                position += copy
            } else if run >= 2 {
                flushLiteral(upTo: position)
                writeRun(symbols[position], count: run, &writer)
                position += run
            } else {
                if literalStart < 0 { literalStart = position }
                position += 1
            }
        }
        flushLiteral(upTo: count)
        writer.align()
        output.append(contentsOf: writer.bytes)
    }

    /// Decodes one compressed row back to `bytesPerRow` bytes of 1-bit pixels.
    public func decode(_ code: ArraySlice<UInt8>, bytesPerRow: Int) throws -> [UInt8] {
        let count = symbolCount(bytesPerRow: bytesPerRow)
        var reader = BitReader(code)
        var symbols: [Int] = []
        symbols.reserveCapacity(count)
        while symbols.count < count {
            let token: Int
            if try reader.bits(1) == 1 {
                let field = try reader.bits(runFieldBits)
                let symbol = try reader.bits(symbolBits)
                token = try reader.extend(field, fieldBits: runFieldBits) + 1
                guard symbols.count + token <= count else { throw overrun(reader) }
                symbols.append(contentsOf: repeatElement(symbol, count: token))
            } else if try reader.bits(1) == 1 {
                token = try reader.extend(try reader.bits(6), fieldBits: 6) + 2
                guard symbols.count + token <= count else { throw overrun(reader) }
                for _ in 0..<token { symbols.append(try reader.bits(symbolBits)) }
                reader.align()
            } else {
                token = try reader.extend(try reader.bits(6), fieldBits: 6) + 1
                guard symbols.count + token <= count else { throw overrun(reader) }
                for _ in 0..<token {
                    symbols.append(symbols.count >= copyDistance ? symbols[symbols.count - copyDistance] : 0)
                }
            }
        }
        guard reader.byteOffset == code.count else {
            throw PCLXLError.malformed("\(code.count - reader.byteOffset) bytes left after a complete XL2HB row")
        }
        return Self.bytes(of: symbols, bits: symbolBits, byteCount: bytesPerRow)
    }

    private func overrun(_ reader: BitReader) -> PCLXLError {
        .malformed("XL2HB token runs past the end of the row at bit \(reader.bitOffset)")
    }

    private func writeRun(_ symbol: Int, count: Int, _ writer: inout BitWriter) {
        writer.bits(1, 1)
        let field = min(count - 1, (1 << runFieldBits) - 1)
        writer.bits(field, runFieldBits)
        writer.bits(symbol, symbolBits)
        if field == (1 << runFieldBits) - 1 { writer.extendCount(count - 1 - field) }
    }

    private func writeCount(_ value: Int, fieldBits: Int, _ writer: inout BitWriter) {
        let top = (1 << fieldBits) - 1
        writer.bits(min(value, top), fieldBits)
        if value >= top { writer.extendCount(value - top) }
    }

    static func symbols(of row: UnsafeRawBufferPointer, bits: Int) -> [Int] {
        let count = (row.count * 8 + bits - 1) / bits
        return [Int](unsafeUninitializedCapacity: count) { symbols, initialized in
            // Bits not yet handed out sit at the bottom of `window`; past the row's end it is fed zeros.
            var window: UInt64 = 0
            var available = 0
            var next = 0
            let mask = (UInt64(1) << UInt64(bits)) - 1
            for index in 0..<count {
                while available < bits {
                    window = window << 8 | (next < row.count ? UInt64(row[next]) : 0)
                    next += 1
                    available += 8
                }
                available -= bits
                symbols.initializeElement(at: index, to: Int(window >> UInt64(available) & mask))
            }
            initialized = count
        }
    }

    static func bytes(of symbols: [Int], bits: Int, byteCount: Int) -> [UInt8] {
        var row = [UInt8](repeating: 0, count: byteCount)
        for (index, symbol) in symbols.enumerated() {
            for offset in 0..<bits where symbol >> (bits - 1 - offset) & 1 == 1 {
                let bit = index * bits + offset
                // Bits past the row are the padding of the last symbol, not pixels.
                if bit >> 3 < byteCount { row[bit >> 3] |= 0x80 >> UInt8(bit & 7) }
            }
        }
        return row
    }
}

struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private var pending: UInt64 = 0
    private var pendingBits = 0

    mutating func bits(_ value: Int, _ count: Int) {
        pending = pending << UInt64(count) | UInt64(value) & ((1 << UInt64(count)) - 1)
        pendingBits += count
        while pendingBits >= 8 {
            pendingBits -= 8
            bytes.append(UInt8(truncatingIfNeeded: pending >> UInt64(pendingBits)))
        }
    }

    /// Fills the current byte with zero bits.
    mutating func align() {
        if pendingBits > 0 { bits(0, 8 - pendingBits) }
    }

    /// Extension bytes for a field that hit its maximum: each is added to it, 255 meaning another follows.
    mutating func extendCount(_ remainder: Int) {
        align()
        var rest = remainder
        while true {
            let part = min(rest, 255)
            bytes.append(UInt8(part))
            rest -= part
            if part != 255 { break }
        }
    }
}

struct BitReader {
    private let bytes: ArraySlice<UInt8>
    private(set) var bitOffset = 0

    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }

    var byteOffset: Int { (bitOffset + 7) >> 3 }

    /// Up to 24 bits, so they and the ones before them in the first byte fit one word.
    mutating func bits(_ count: Int) throws -> Int {
        let first = bitOffset >> 3
        let end = (bitOffset + count + 7) >> 3
        guard end <= bytes.count else { throw PCLXLError.truncated(offset: bytes.count) }
        var window = 0
        for index in first..<end { window = window << 8 | Int(bytes[bytes.startIndex + index]) }
        bitOffset += count
        return window >> (end * 8 - bitOffset) & ((1 << count) - 1)
    }

    mutating func align() { bitOffset = (bitOffset + 7) & ~7 }

    mutating func extend(_ field: Int, fieldBits: Int) throws -> Int {
        guard field == (1 << fieldBits) - 1 else { return field }
        align()
        var total = field
        while true {
            let part = try bits(8)
            total += part
            if part != 255 { return total }
        }
    }
}
