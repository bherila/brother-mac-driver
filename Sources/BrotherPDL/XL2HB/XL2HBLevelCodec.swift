/// Row compression of XL2HB's "Fine" images, where a pixel is one of nine amounts of toner instead of a
/// dot or none.
///
/// Worked out by running Brother's Linux filter on synthetic pages with `BRResolution=Fine`
/// (`docs/protocol-notes.md`). Pixels sent one at a time showed what each means, and rows of all of
/// them together then decoded to the same thing: 1500 rows, every token below. No printer has been
/// shown one of these jobs.
///
/// A row here is two pixels to a byte, left one high, each 0 (paper) to 8 (solid). It is sent as
/// one-byte tokens, each for a whole number of those bytes: up to four of all paper or all solid, then
/// one that is neither. So `C8` is solid, solid, solid, paper. Amounts are 3-bit codes, `code`.
///
/// Six smaller values repeat what follows them. After one comes a count, with 255 continued in the next
/// byte as elsewhere in XL2HB; then that many groups, each starting with the same `fixed` tokens,
/// which are sent once, and ending with `free` ones of its own.
enum XL2HBLevelCodec {
    static let solid: UInt8 = 8

    /// The code of amounts 1 to 8. The order is the one a pixel goes through in Brother's screens as a
    /// gray gets darker. That the steps between are equal is an assumption.
    static let code: [UInt8] = [3, 1, 5, 0, 4, 2, 6, 7]

    private struct Repeat {
        var prefix: UInt8
        var fixed: Int
        var free: Int
        /// The number of groups a count of 0 stands for.
        var base: Int
        /// The fewest groups this driver uses it for.
        var least: Int
    }

    private static let repeats = [
        // Brother's filter was not seen to use this one for fewer than 12, so neither does this.
        Repeat(prefix: 0x03, fixed: 1, free: 0, base: 6, least: 12),
        Repeat(prefix: 0x07, fixed: 2, free: 0, base: 5, least: 5),
        Repeat(prefix: 0x0F, fixed: 3, free: 0, base: 3, least: 3),
        Repeat(prefix: 0x09, fixed: 1, free: 1, base: 4, least: 4),
        Repeat(prefix: 0x0B, fixed: 1, free: 2, base: 4, least: 4),
        Repeat(prefix: 0x0D, fixed: 2, free: 1, base: 3, least: 3),
    ]

    // MARK: Writing

    /// Appends the compressed form of `row`, in the fewest bytes the tokens and repeats allow. Brother's
    /// filter often takes more, so unlike 600 dpi rows these are not byte-identical to its own; they
    /// decode to the same pixels.
    static func encode(row: UnsafeRawBufferPointer, into output: inout [UInt8]) {
        let tokens = tokens(for: row)
        let plan = tokens.withUnsafeBufferPointer { shortest($0) }
        var at = 0
        while at < tokens.count {
            guard plan[at].groups > 0 else {
                output.append(tokens[at])
                at += 1
                continue
            }
            let kind = repeats[plan[at].kind]
            output.append(kind.prefix)
            var more = plan[at].groups - kind.base
            while more >= 255 {
                output.append(255)
                more -= 255
            }
            output.append(UInt8(more))
            output += tokens[at..<at + kind.fixed]
            for _ in 0..<plan[at].groups {
                output += tokens[at + kind.fixed..<at + kind.fixed + kind.free]
                at += kind.fixed + kind.free
            }
        }
    }

    /// For each token, the repeat to start there if the row is sent from there on, or 0 groups for none.
    private static func shortest(_ tokens: UnsafeBufferPointer<UInt8>) -> [(kind: Int, groups: Int)] {
        let count = tokens.count
        var plan = [(kind: Int, groups: Int)](repeating: (0, 0), count: count)
        // Worked out from the end of the row back: the bytes the tokens from each one on take.
        var cost = [Int](repeating: 0, count: count + 1)
        // For each kind, if a group starts at a token: how many alike follow, itself included, and, for a
        // repeat already under way, the bytes from there on and how many more groups it should have.
        // The three extra are the longest group's worth of nothing, past the end.
        var alike = [[Int]](repeating: [Int](repeating: 0, count: count + 3), count: repeats.count)
        var onward = alike
        var further = alike

        for at in stride(from: count - 1, through: 0, by: -1) {
            var best = cost[at + 1] + 1
            for number in repeats.indices {
                let kind = repeats[number]
                let next = at + kind.fixed + kind.free
                guard next <= count else { continue }
                var continues = next + kind.fixed + kind.free <= count
                var token = 0
                while continues && token < kind.fixed {
                    continues = tokens[at + token] == tokens[next + token]
                    token += 1
                }
                alike[number][at] = continues ? alike[number][next] + 1 : 1
                if continues && onward[number][next] <= cost[next] {
                    onward[number][at] = onward[number][next] + kind.free
                    further[number][at] = further[number][next] + 1
                } else {
                    onward[number][at] = cost[next] + kind.free
                    further[number][at] = 1
                }
                guard alike[number][at] >= kind.least else { continue }
                let least = kind.least - 1
                let last = at + least * (kind.fixed + kind.free)
                let groups = least + further[number][last]
                let start = 2 + (groups - kind.base) / 255 + kind.fixed
                let total = start + least * kind.free + onward[number][last]
                if total < best {
                    best = total
                    plan[at] = (number, groups)
                }
            }
            cost[at] = best
        }
        return plan
    }

    private static func tokens(for row: UnsafeRawBufferPointer) -> [UInt8] {
        let codes: [UInt8] = [0xFF] + code
        return [UInt8](unsafeUninitializedCapacity: row.count) { tokens, count in
            var at = 0
            func put(_ token: UInt8) {
                tokens.initializeElement(at: count, to: token)
                count += 1
            }
            func put(run: Int, _ base: UInt8) {
                var left = run
                while left > 0 {
                    put(base + UInt8(min(left, 8) - 1))
                    left -= 8
                }
            }
            while at < row.count {
                let first = row[at]
                var run = 0
                if first == 0 || first == 0x88 {
                    while at + run < row.count, row[at + run] == first { run += 1 }
                }
                at += run
                // The token that ends a run could take the first byte of a longer one of the other kind.
                // That would only spoil the longer one's own repeats.
                let another = at + 1 < row.count && row[at] == row[at + 1] && (row[at] == 0 || row[at] == 0x88)
                guard at < row.count, run == 0 || !another else {
                    put(run: run, first == 0 ? 0x10 : 0x18)
                    continue
                }
                let left = row[at] >> 4, right = row[at] & 15
                at += 1
                let l = codes[Int(left)], r = codes[Int(right)]
                // The most of the run that one token can carry in front of this byte, and the token
                // for that byte after `taken` of them.
                let most: Int, token: (UInt8) -> UInt8
                if run == 0 || first == 0 {
                    if right == 0 {
                        // Paper, then toner on the left only. After no run, solid has a code of its own.
                        (most, token) = (3, { $0 == 0 && left == solid ? 0xC0 : 0xA0 + $0 << 3 + l })
                    } else if left == 0 {
                        (most, token) = (2, { $0 == 0 ? 0x40 + r : 0x28 + $0 << 3 + r })
                    } else if run > 0, right == solid {
                        (most, token) = (2, { 0x18 + $0 << 3 + l })
                    } else if left == solid {
                        (most, token) = (0, { _ in 0xC1 + r })
                    } else {
                        (most, token) = (0, { _ in 0x48 + l << 3 + r })
                    }
                } else if left == solid {
                    (most, token) = (3, { 0xC0 + $0 << 3 + (right == 0 ? 0 : r + 1) })
                } else if right == 0 {
                    (most, token) = (4, { 0x78 + $0 << 3 + (left == 0 ? 0 : l + 1) })
                } else if right == solid {
                    (most, token) = (4, { 0xD8 + $0 << 3 + (left == 0 ? 0 : l + 1) })
                } else {
                    (most, token) = (0, { _ in left == 0 ? 0x40 + r : 0x48 + l << 3 + r })
                }
                let taken = min(run, most)
                put(run: run - taken, first == 0 ? 0x10 : 0x18)
                put(token(UInt8(taken)))
            }
        }
    }

    // MARK: Reading

    /// What each token stands for; empty for the values below 0x10, which are not tokens.
    private static let meaning: [[UInt8]] = {
        var amounts = [UInt8](repeating: 0, count: 8)
        for (index, code) in code.enumerated() { amounts[Int(code)] = UInt8(index + 1) }
        return (0..<256).map { value in
            let low = value & 7, run = value >> 3 & 3
            let amount = amounts[low], other = low == 0 ? 0 : amounts[low - 1]
            func after(_ count: Int, _ byte: UInt8, _ left: UInt8, _ right: UInt8) -> [UInt8] {
                [UInt8](repeating: byte, count: count) + [left << 4 | right]
            }
            switch value {
            case ..<0x10: return []
            case ..<0x18: return [UInt8](repeating: 0, count: low + 1)
            case ..<0x20: return [UInt8](repeating: 0x88, count: low + 1)
            case ..<0x30: return after(1 + run & 1, 0, amount, solid)
            case ..<0x40: return after(1 + run & 1, 0, 0, amount)
            case ..<0x48: return after(0, 0, 0, amount)
            case ..<0x80: return after(0, 0, amounts[value >> 3 - 9], amount)
            case ..<0xA0: return after(run + 1, 0x88, other, 0)
            case ..<0xC0: return after(run, 0, amount, 0)
            case ..<0xE0: return after(run, 0x88, solid, other)
            default: return after(run + 1, 0x88, other, solid)
            }
        }
    }()

    static func decode(_ code: ArraySlice<UInt8>, bytesPerRow: Int) throws -> [UInt8] {
        var row: [UInt8] = []
        row.reserveCapacity(bytesPerRow)
        var at = code.startIndex
        func next() throws -> UInt8 {
            guard at < code.endIndex else { throw PCLXLError.truncated(offset: at) }
            defer { at += 1 }
            return code[at]
        }
        func write(_ token: UInt8) throws {
            let bytes = meaning[Int(token)]
            guard !bytes.isEmpty else { throw PCLXLError.malformed("XL2HB fine row: \(token) is not a token") }
            guard row.count + bytes.count <= bytesPerRow else {
                throw PCLXLError.malformed("XL2HB fine row runs past \(bytesPerRow) bytes")
            }
            row += bytes
        }
        while at < code.endIndex {
            let value = try next()
            guard let kind = repeats.first(where: { $0.prefix == value }) else {
                try write(value)
                continue
            }
            var groups = kind.base
            var more: UInt8
            repeat {
                more = try next()
                groups += Int(more)
            } while more == 255
            let fixed = try (0..<kind.fixed).map { _ in try next() }
            for _ in 0..<groups {
                for token in fixed { try write(token) }
                for _ in 0..<kind.free { try write(try next()) }
            }
        }
        guard row.count == bytesPerRow else {
            throw PCLXLError.malformed("XL2HB fine row has \(row.count) bytes, not \(bytesPerRow)")
        }
        return row
    }
}

/// How the rows of one plane are written: what a block's first two words say.
public enum XL2HBRowFormat: Sendable, Equatable {
    /// One bit to a pixel.
    case dots(XL2HBPlaneCodec)
    /// "Fine": four bits to a pixel, 0 to 8. The same on every plane.
    case levels

    public static let narrow = XL2HBRowFormat.dots(.narrow)
    public static let wide = XL2HBRowFormat.dots(.wide)

    public static func forPlane(_ plane: Int, fine: Bool) -> XL2HBRowFormat {
        fine ? .levels : .dots(XL2HBPlaneCodec.forPlane[plane])
    }

    var method: Int { self == .levels ? 12 : 4 }

    var codecWord: Int {
        switch self {
        case .dots(let codec): codec.headerWord
        case .levels: 0
        }
    }

    init?(method: Int, codecWord: Int) {
        switch (method, codecWord) {
        case (12, 0): self = .levels
        case (4, _):
            guard let codec = XL2HBPlaneCodec(headerWord: codecWord) else { return nil }
            self = .dots(codec)
        default: return nil
        }
    }

    func encode(row: UnsafeRawBufferPointer, into output: inout [UInt8]) {
        switch self {
        case .dots(let codec): codec.encode(row: row, into: &output)
        case .levels: XL2HBLevelCodec.encode(row: row, into: &output)
        }
    }

    func decode(_ code: ArraySlice<UInt8>, bytesPerRow: Int) throws -> [UInt8] {
        switch self {
        case .dots(let codec): try codec.decode(code, bytesPerRow: bytesPerRow)
        case .levels: try XL2HBLevelCodec.decode(code, bytesPerRow: bytesPerRow)
        }
    }
}
