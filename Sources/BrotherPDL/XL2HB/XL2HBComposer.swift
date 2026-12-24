/// Turns the raster of one page into the lines of its four planes: where the pixels fall on the
/// image, how much toner each asks for, and which dots that becomes.
///
/// The backend sends what comes out of this, and `pxltool compare` checks a job against it.
public struct XL2HBComposer {
    public let paper: XL2HBPaper
    public let bytesPerRow: Int
    /// Raster lines that fall above the image and are dropped, or blank lines to put before them.
    public let firstLine: Int

    private let format: PixelFormat
    private let fine: Bool
    private let pixelsPerRow: Int
    private let separation: XL2HBSeparation
    /// Image columns that the raster covers.
    private let columns: Range<Int>
    /// Raster column under image column 0; negative when the raster starts to its right.
    private let shift: Int
    /// Toner for each image column, one plane after another, in plane order K, C, M, Y.
    private var toner: [UInt8]
    /// Each screen's 40 rows laid out over a whole line, so that the inner loop has no wrapping. Empty
    /// for a fine page, which looks its amounts up in `XL2HBScreen.fineForPlane`.
    private let screens: [UInt8]
    /// The four planes of the current line, one after another.
    private var planes: [UInt8]

    /// `separation` is passed in because building it takes a moment and it holds for the whole job.
    public init(geometry: PageGeometry, paper: XL2HBPaper, separation: XL2HBSeparation, fine: Bool = false) {
        self.paper = paper
        self.separation = separation
        format = geometry.format
        self.fine = fine
        pixelsPerRow = XL2HBPage.pixelsPerRow(paper.width, fine: fine)
        bytesPerRow = pixelsPerRow / (fine ? 2 : 8)
        shift = XL2HBPaper.origin - geometry.origin.x
        firstLine = geometry.origin.y - XL2HBPaper.origin
        let lower = min(max(0, -shift), paper.width)
        columns = lower..<max(lower, min(paper.width, geometry.width - shift))
        let width = pixelsPerRow
        toner = [UInt8](repeating: 0, count: width * 4)
        planes = [UInt8](repeating: 0, count: bytesPerRow * 4)
        var screens: [UInt8] = []
        if !fine { screens.reserveCapacity(width * XL2HBScreen.tile * 4) }
        for screen in fine ? [] : XL2HBScreen.forPlane {
            for y in 0..<XL2HBScreen.tile {
                for x in 0..<width { screens.append(screen.thresholds[y * XL2HBScreen.tile + x % XL2HBScreen.tile]) }
            }
        }
        self.screens = screens
    }

    /// The planes of image line `line` made from raster row `row`, or nil when it has no ink.
    /// The buffers are only good inside `body`.
    public mutating func withPlanes<Result>(
        of row: UnsafeRawBufferPointer, line: Int, _ body: ([UnsafeRawBufferPointer]?) throws -> Result
    ) rethrows -> Result {
        guard fillToner(from: row) else { return try body(nil) }
        if fine {
            fillFinePlanes(line: line)
        } else {
            fillPlanes(line: line)
        }
        return try planes.withUnsafeBytes { bytes in
            try body((0..<4).map { UnsafeRawBufferPointer(rebasing: bytes[$0 * bytesPerRow..<($0 + 1) * bytesPerRow]) })
        }
    }

    private mutating func fillPlanes(line: Int) {
        let width = pixelsPerRow
        let bytesPerRow = bytesPerRow
        // Bytes outside these have no raster over them and stay as they were made: blank.
        let covered = columns.lowerBound / 8..<(columns.upperBound + 7) / 8
        toner.withUnsafeBufferPointer { toner in
            screens.withUnsafeBufferPointer { screens in
                planes.withUnsafeMutableBufferPointer { planes in
                    for plane in 0..<4 {
                        let ink = toner.baseAddress! + plane * width
                        let screen = screens.baseAddress! + (plane * XL2HBScreen.tile + line % XL2HBScreen.tile) * width
                        let out = planes.baseAddress! + plane * bytesPerRow
                        for byte in covered {
                            var bits: UInt8 = 0
                            for bit in 0..<8 {
                                bits = bits << 1 | (ink[byte * 8 + bit] > screen[byte * 8 + bit] ? 1 : 0)
                            }
                            out[byte] = bits
                        }
                    }
                }
            }
        }
    }

    private mutating func fillFinePlanes(line: Int) {
        let width = pixelsPerRow
        let bytesPerRow = bytesPerRow
        let tile = XL2HBScreen.tile
        let covered = columns.lowerBound / 2..<(columns.upperBound + 1) / 2
        toner.withUnsafeBufferPointer { toner in
            planes.withUnsafeMutableBufferPointer { planes in
                for (plane, amounts) in XL2HBScreen.fineForPlane.enumerated() {
                    amounts.withUnsafeBufferPointer { amounts in
                        let ink = toner.baseAddress! + plane * width
                        let row = amounts.baseAddress! + line % tile * tile * 256
                        let out = planes.baseAddress! + plane * bytesPerRow
                        for byte in covered {
                            // Even, and so is the tile, so the pixel to its right is in the same one.
                            let x = byte * 2, column = x % tile * 256
                            out[byte] = row[column + Int(ink[x])] << 4 | row[column + 256 + Int(ink[x + 1])]
                        }
                    }
                }
            }
        }
    }

    /// Works out the toner for one raster row. False when the row is all paper.
    private mutating func fillToner(from row: UnsafeRawBufferPointer) -> Bool {
        let width = pixelsPerRow
        let bytesPerPixel = format == .rgb8 ? 3 : 1
        let source = UnsafeRawBufferPointer(
            rebasing: row[(columns.lowerBound + shift) * bytesPerPixel..<(columns.upperBound + shift) * bytesPerPixel])
        guard source.contains(where: { $0 != 0xFF }) else { return false }
        let first = columns.lowerBound
        let count = columns.count
        let separation = separation
        let gray = format == .gray8
        toner.withUnsafeMutableBufferPointer { toner in
            let k = toner.baseAddress! + first, c = k + width, m = c + width, y = m + width
            if gray {
                for x in 0..<count { k[x] = separation.black[Int(source[x])] }
                return
            }
            // Neighbouring pixels are usually equal, so the last answer is usually the next one too.
            var last: UInt32 = 0xFFFFFF
            var ink: UInt32 = 0
            for x in 0..<count {
                let r = source[x * 3], g = source[x * 3 + 1], b = source[x * 3 + 2]
                let pixel = UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
                if pixel != last {
                    last = pixel
                    ink = separation.toner(r: Int(r), g: Int(g), b: Int(b))
                }
                c[x] = UInt8(truncatingIfNeeded: ink)
                m[x] = UInt8(truncatingIfNeeded: ink >> 8)
                y[x] = UInt8(truncatingIfNeeded: ink >> 16)
                k[x] = UInt8(truncatingIfNeeded: ink >> 24)
            }
        }
        return true
    }
}
