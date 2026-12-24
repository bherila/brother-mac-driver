/// The dot patterns that turn toner coverage into the 1-bit planes XL2HB carries.
///
/// These are this project's own screens, computed below; Brother's are tables in its driver
/// package and are neither copied nor used. What they look like on paper has not been seen.
///
/// Each plane has clustered dots on a square grid: a dot is easier for a laser to repeat than
/// scattered single pixels. The grids are at different angles, so that planes printed slightly out
/// of register do not beat against each other:
///
/// | plane | grid step | lines per inch | angle |
/// |---|---|---|---|
/// | K | (4, 4) | 106 | 45° |
/// | C | (6, 2) | 95 | 18.4° |
/// | M | (2, 6) | 95 | 71.6° |
/// | Y | (5, 0) | 120 | 0° |
///
/// All four repeat every 40 pixels both ways. That keeps any beat between them too fine to see, and
/// 40 pixels is also exactly how far back a row's copy token reaches on every plane (4 symbols of 10
/// bits or 2 of 20), so the pattern of an even tint costs next to nothing to send.
struct XL2HBScreen: Sendable {
    static let tile = 40

    /// Indexed by plane number: K, C, M, Y.
    static let forPlane: [XL2HBScreen] = [
        XL2HBScreen(a: 4, b: 4), XL2HBScreen(a: 6, b: 2), XL2HBScreen(a: 2, b: 6), XL2HBScreen(a: 5, b: 0),
    ]

    /// Row by row, `tile` x `tile`: a pixel is printed when its coverage is above this. Never 255,
    /// so full coverage is solid; never below 0, so no coverage is blank.
    let thresholds: [UInt8]

    /// Pixels a dot starts with, and that the last hole in a dark tint ends with. A single 600 dpi
    /// pixel is smaller than the laser's own spot, so light tints get fewer dots of this size
    /// instead of many too small to print evenly. The figure is a judgement, not a measurement.
    static let smallestDot = 4

    /// Dots on the grid spanned by (a, b) and (-b, a). `tile` has to be a multiple of the grid's
    /// own period both ways.
    init(a: Int, b: Int) {
        let area = a * a + b * b
        precondition(area > 2 * Self.smallestDot && Self.tile * a % area == 0 && Self.tile * b % area == 0)

        struct Pixel {
            var index: Int
            var dot: Int
            /// Position from the dot's centre, along the grid, in units of 1/area.
            var u: Int
            var v: Int
            /// Where it comes in the growth of its dot, in no particular unit.
            var distance: Int
        }
        func wrap(_ value: Int) -> Int { ((value % Self.tile) + Self.tile) % Self.tile }
        func nearest(_ value: Int) -> Int { Int((Double(2 * value + area) / Double(2 * area)).rounded(.down)) }

        var centres: [(x: Int, y: Int)] = []
        var pixels: [Pixel] = []
        for y in 0..<Self.tile {
            for x in 0..<Self.tile {
                let along = a * x + b * y, across = a * y - b * x
                let i = nearest(along), j = nearest(across)
                let centre = (x: wrap(a * i - b * j), y: wrap(b * i + a * j))
                let dot = centres.firstIndex { $0 == centre } ?? centres.count
                if dot == centres.count { centres.append(centre) }
                let u = along - i * area, v = across - j * area
                // Round dots up to half coverage, round holes after it.
                let near = 2 * abs(u), far = 2 * abs(v)
                let distance = near + far <= area
                    ? near * near + far * far
                    : 2 * area * area - (area - near) * (area - near) - (area - far) * (area - far)
                pixels.append(Pixel(index: y * Self.tile + x, dot: dot, u: u, v: v, distance: distance))
            }
        }

        // Dots grow a pixel at a time in an order that spreads them out: each next one is the dot
        // furthest, around the tile's edges, from those before it.
        var order = [Int](repeating: 0, count: centres.count)
        var gap = [Int](repeating: .max, count: centres.count)
        var next = 0
        for turn in centres.indices {
            order[next] = turn
            gap[next] = -1
            for other in centres.indices where gap[other] >= 0 {
                let dx = wrap(centres[other].x - centres[next].x), dy = wrap(centres[other].y - centres[next].y)
                let x = min(dx, Self.tile - dx), y = min(dy, Self.tile - dy)
                gap[other] = min(gap[other], x * x + y * y)
            }
            next = gap.indices.max { (gap[$0], -$0) < (gap[$1], -$1) } ?? 0
        }

        // Rank within the dot, then across dots; the first and last few pixels of a dot go together.
        var keyed: [(stage: Int, turn: Int, rank: Int, index: Int)] = []
        for dot in centres.indices {
            let members = pixels.filter { $0.dot == dot }
                .sorted { ($0.distance, $0.v, $0.u) < ($1.distance, $1.v, $1.u) }
            for (rank, pixel) in members.enumerated() {
                let stage = rank < Self.smallestDot ? 0 : min(rank, area - Self.smallestDot)
                keyed.append((stage, order[dot], rank, pixel.index))
            }
        }
        keyed.sort { ($0.stage, $0.turn, $0.rank) < ($1.stage, $1.turn, $1.rank) }

        var thresholds = [UInt8](repeating: 0, count: Self.tile * Self.tile)
        for (place, entry) in keyed.enumerated() {
            thresholds[entry.index] = UInt8(place * 255 / keyed.count)
        }
        self.thresholds = thresholds
    }
}
