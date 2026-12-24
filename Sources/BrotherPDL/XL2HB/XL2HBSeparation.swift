import Foundation

/// How much of each toner a pixel asks for: RGB or gray in, four coverages out, 0 to 255 each.
///
/// This is this project's own conversion, not Brother's: their colour matching is compiled into
/// their filter and nothing of it is copied or imitated here. It is a model with two assumed
/// constants and has **not been calibrated against a print** — the shape is meant to be sensible,
/// the exact colours are not a claim. `inkReflectance`, `dotSpread` and the ramps in `separate` are
/// what to adjust once there is a printed page to measure.
///
/// Neutral pixels use black toner alone, as PCL XL's grayscale pages do on this driver, so gray text
/// has no coloured fringes and a gray photograph no cast. Elsewhere black takes over from equal
/// parts of cyan, magenta and yellow as the pixel gets darker, or as it gets closer to neutral.
public struct XL2HBSeparation: Sendable {
    /// Light a solid patch still reflects, as a fraction of paper's. Assumed: a density of about 1.5.
    static let inkReflectance = 0.03
    /// Yule and Nielsen's n: how much a halftone dot prints darker than its area. Assumed: 2, the
    /// usual figure for screens of around 100 lines per inch on plain paper.
    static let dotSpread = 2.0
    /// The most toner on one spot, of the 4 that four solid layers would be. Too much does not
    /// fuse. Brother's filter reaches 2 on its solid red; this leaves some room for black.
    static let toneLimit = 2.4
    /// Toner save prints everything at this share of its coverage. Brother's filter puts 0.76 of
    /// its dots down on solid black and about 0.8 on mid grays.
    static let tonerSaveShare = 0.75

    /// Each of C, M and Y under solid black when it is enhanced. Brother's filter puts 0.38, 0.33 and
    /// 0.33 there, and like this one leaves dark grays alone.
    static let richBlackShare = 1.0 / 3
    /// How much further from gray `vivid` takes a colour. A judgement, like the ramps below.
    static let vividSaturation = 1.3

    /// Lattice points along each side of the colour cube.
    private static let steps = 33

    /// Black coverage for each gray level, for gray raster and for neutral RGB pixels.
    let black: [UInt8]
    /// C, M, Y, K at every lattice point, red varying slowest; empty when the job is grayscale.
    private let lattice: [UInt8]
    /// For each level, the lattice step below it and how far past it, in 256ths.
    private let position: [(step: Int, fraction: Int)]
    let mono: Bool
    /// Toner for a black pixel of a colour job.
    private let richBlack: UInt32

    public init(mono: Bool, tonerSave: Bool) {
        var options = JobOptions()
        options.colorMode = mono ? .mono : .auto
        options.tonerSave = tonerSave
        self.init(options)
    }

    public init(_ options: JobOptions) {
        mono = options.colorMode == .mono
        let share = options.tonerSave ? Self.tonerSaveShare : 1
        let adjustment = Adjustment(options)
        let straight = options.colorMatching == .none
        func level(_ coverage: Double) -> UInt8 { UInt8((min(max(coverage, 0), 1) * share * 255).rounded()) }
        black = (0...255).map {
            let value = adjustment.tone(Double($0) / 255)
            return level(straight ? 1 - value : Self.coverage(reflecting: Self.linear(value)))
        }
        let under = options.enhanceBlack && !mono ? UInt32(level(Self.richBlackShare)) : 0
        richBlack = UInt32(black[0]) << 24 | under << 16 | under << 8 | under
        position = (0...255).map { value in
            // The top level is written as the last step plus a whole one, so that step + 1 exists.
            let scaled = value * (Self.steps - 1)
            let step = min(scaled / 255, Self.steps - 2)
            return (step, ((scaled - step * 255) * 256 + 127) / 255)
        }
        guard !mono else {
            lattice = []
            return
        }
        var lattice: [UInt8] = []
        lattice.reserveCapacity(Self.steps * Self.steps * Self.steps * 4)
        let last = Double(Self.steps - 1)
        for r in 0..<Self.steps {
            for g in 0..<Self.steps {
                for b in 0..<Self.steps {
                    let colour = adjustment.apply((Double(r) / last, Double(g) / last, Double(b) / last))
                    let ink = Self.separate(r: colour.r, g: colour.g, b: colour.b, straight: straight)
                    lattice += [level(ink.c), level(ink.m), level(ink.y), level(ink.k)]
                }
            }
        }
        self.lattice = lattice
    }

    // MARK: Adjustments

    /// Brightness, contrast and saturation, done to the RGB values before anything else looks at them.
    ///
    /// The steps are sized after what Brother's filter does with its settings of the same names: 20 of
    /// brightness moves a middle gray by about 60 levels (here 52 up or 64 down), and contrast
    /// changes the slope there by a fiftieth a step. The curves are not Brother's: theirs shift and clip,
    /// these are bent so that black stays black and paper stays paper at every setting.
    private struct Adjustment {
        let gamma: Double
        let slope: Double
        let chroma: Double

        init(_ options: JobOptions) {
            gamma = pow(2, -Double(options.brightness) / 20)
            slope = 1 + Double(options.contrast) / 50
            chroma = (1 + Double(options.saturation) / 50) * (options.colorMatching == .vivid ? vividSaturation : 1)
        }

        func tone(_ value: Double) -> Double {
            let lit = gamma == 1 ? value : pow(value, gamma)
            guard slope != 1 else { return lit }
            return lit < 0.5 ? pow(2 * lit, slope) / 2 : 1 - pow(2 * (1 - lit), slope) / 2
        }

        func apply(_ colour: (r: Double, g: Double, b: Double)) -> (r: Double, g: Double, b: Double) {
            var (r, g, b) = colour
            if chroma != 1 {
                // The same weights as `luma`.
                let gray = (77 * r + 150 * g + 29 * b) / 256
                func stretch(_ value: Double) -> Double { min(max(gray + (value - gray) * chroma, 0), 1) }
                (r, g, b) = (stretch(r), stretch(g), stretch(b))
            }
            return (tone(r), tone(g), tone(b))
        }
    }

    // MARK: The model

    /// sRGB's transfer curve (IEC 61966-2-1).
    static func linear(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// The dot area that reflects `reflectance` of paper's light, by Yule and Nielsen's formula, with
    /// the range stretched so that 0 is a solid patch: a screen's black is the printer's black.
    static func coverage(reflecting reflectance: Double) -> Double {
        func spread(_ value: Double) -> Double { pow(value, 1 / dotSpread) }
        let target = inkReflectance + (1 - inkReflectance) * reflectance
        return (1 - spread(target)) / (1 - spread(inkReflectance))
    }

    /// 1 up to `low`, 0 from `high`, smoothly in between.
    private static func falling(_ value: Double, from low: Double, to high: Double) -> Double {
        let t = min(max((value - low) / (high - low), 0), 1)
        return 1 - t * t * (3 - 2 * t)
    }

    /// Toner for a colour with components 0 to 1, before the levels are rounded.
    /// `straight` leaves the model out: a component's own value is what the paper is to reflect, and a
    /// toner covers just what is missing from it.
    static func separate(
        r: Double, g: Double, b: Double, straight: Bool = false
    ) -> (c: Double, m: Double, y: Double, k: Double) {
        func linear(_ value: Double) -> Double { straight ? value : Self.linear(value) }
        func coverage(reflecting value: Double) -> Double { straight ? 1 - value : Self.coverage(reflecting: value) }
        let brightest = max(r, g, b)
        guard brightest > 0 else { return (0, 0, 0, 1) }
        let saturation = (brightest - min(r, g, b)) / brightest
        let light = linear(brightest)
        let neutral = falling(saturation, from: 0, to: 0.15)
        let dark = falling(light, from: 0.02, to: 0.35)
        // Black darkens all three components alike, so it can take on any part of what the brightest
        // one still absorbs. The toners then only make up the rest.
        let throughBlack = pow(light, 1 - (1 - neutral) * (1 - dark))
        let k = coverage(reflecting: throughBlack)
        let c = coverage(reflecting: linear(r) / throughBlack)
        let m = coverage(reflecting: linear(g) / throughBlack)
        let y = coverage(reflecting: linear(b) / throughBlack)
        // Under nearly solid black no colour shows, so it is faded out: otherwise a pixel one step
        // off black would ask for full layers of colour that the black beside it does not have.
        var scale = 1 - falling(throughBlack, from: 0, to: 0.04)
        if (c + m + y) * scale + k > toneLimit { scale = (toneLimit - k) / (c + m + y) }
        return (c * scale, m * scale, y * scale, k)
    }

    // MARK: Pixels

    /// Rec. 601 luma, the weights this driver's PCL XL backend uses.
    static func luma(_ r: Int, _ g: Int, _ b: Int) -> Int { (77 * r + 150 * g + 29 * b + 128) >> 8 }

    /// C, M, Y and K coverage of one pixel, C in the low byte.
    ///
    /// Between lattice points the cube is cut into six tetrahedra around its gray diagonal, so a
    /// nearly neutral pixel is mixed mostly from neutral points.
    @inline(__always)
    func toner(r: Int, g: Int, b: Int) -> UInt32 {
        if r == g && g == b { return r == 0 ? richBlack : UInt32(black[r]) << 24 }
        if mono { return UInt32(black[Self.luma(r, g, b)]) << 24 }
        let (r0, rf) = position[r], (g0, gf) = position[g], (b0, bf) = position[b]
        let rs = Self.steps * Self.steps * 4, gs = Self.steps * 4, bs = 4
        let base = r0 * rs + g0 * gs + b0 * bs
        let first: Int, second: Int, high: Int, middle: Int, low: Int
        if rf >= gf {
            if gf >= bf {
                (first, second, high, middle, low) = (rs, rs + gs, rf, gf, bf)
            } else if rf >= bf {
                (first, second, high, middle, low) = (rs, rs + bs, rf, bf, gf)
            } else {
                (first, second, high, middle, low) = (bs, bs + rs, bf, rf, gf)
            }
        } else if bf >= gf {
            (first, second, high, middle, low) = (bs, bs + gs, bf, gf, rf)
        } else if bf >= rf {
            (first, second, high, middle, low) = (gs, gs + bs, gf, bf, rf)
        } else {
            (first, second, high, middle, low) = (gs, gs + rs, gf, rf, bf)
        }
        return lattice.withUnsafeBufferPointer { points in
            var result: UInt32 = 0
            for channel in 0..<4 {
                let at = base + channel
                let sum = Int(points[at]) * (256 - high) + Int(points[at + first]) * (high - middle)
                    + Int(points[at + second]) * (middle - low) + Int(points[at + rs + gs + bs]) * low
                result |= UInt32((sum + 128) >> 8) << UInt32(channel * 8)
            }
            return result
        }
    }
}
