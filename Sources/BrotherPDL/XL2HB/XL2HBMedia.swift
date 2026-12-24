/// How an XL2HB page names its paper, and how much of it Brother's filter draws on.
///
/// Every value is what Brother's HL-3140CW Linux filter wrote for that paper
/// (`scripts/xl2hb-corpus.py`, `docs/protocol-notes.md`). None has been shown to a printer.
public struct XL2HBPaper: Sendable, Equatable {
    /// The three ways the paper is named in `BeginPage`.
    public enum Size: Sendable, Equatable {
        /// PCL XL's `MediaSize` enumeration.
        case code(UInt8)
        /// `MediaSize` as a string, for sizes PCL XL has no number for.
        case name(String)
        /// `CustomMediaSize` in tenths of a millimetre.
        case custom(width: Int, height: Int)
    }

    public var size: Size
    /// Pixels across at 600 dpi. The image is wider: rows are padded to a multiple of 4 bytes.
    public var width: Int
    /// Lines the page is drawn on, and turned round within when it is sent bottom up.
    public var height: Int
    /// The height `BeginImage` declares, which for some papers is up to 8 lines less. Brother's
    /// filter sends ink past it all the same; this driver does not.
    public var declaredHeight: Int

    public init(size: Size, width: Int, height: Int, declaredHeight: Int? = nil) {
        self.size = size
        self.width = width
        self.height = height
        self.declaredHeight = declaredHeight ?? height
    }

    /// The image's top-left corner on the sheet, both ways: 12 pt at 600 dpi, on every paper.
    public static let origin = 100

    public static let letter = XL2HBPaper(size: .code(0), width: 4900, height: 6400)

    /// By this driver's PPD keyword. Widths and heights are the ones Brother's `paperinfij2` asks
    /// the rasteriser for; declared heights are what its filter then writes.
    static let byName: [String: XL2HBPaper] = [
        "A4": .init(size: .code(2), width: 4760, height: 6812, declaredHeight: 6808),
        "Letter": .letter,
        "Legal": .init(size: .code(1), width: 4900, height: 8200),
        "Executive": .init(size: .code(3), width: 4148, height: 6100),
        "A5": .init(size: .code(16), width: 3296, height: 4760, declaredHeight: 4758),
        "A6": .init(size: .code(17), width: 2272, height: 3300),
        "ISOB5": .init(size: .code(12), width: 3956, height: 5708, declaredHeight: 5700),
        "B5": .init(size: .code(11), width: 4100, height: 5872, declaredHeight: 5866),
        "B6": .init(size: .custom(width: 1276, height: 1820), width: 2824, height: 4100),
        "EnvDL": .init(size: .code(9), width: 2400, height: 4996, declaredHeight: 4991),
        "EnvC5": .init(size: .code(8), width: 3624, height: 5208, declaredHeight: 5200),
        "Env10": .init(size: .code(6), width: 2272, height: 5500),
        "EnvMonarch": .init(size: .code(7), width: 2124, height: 4300),
        "3x5": .init(size: .name("3x5"), width: 1600, height: 2800),
        "FanFoldGermanLegal": .init(size: .name("Folio"), width: 4900, height: 7600),
        "EnvDLRotated": .init(size: .name("DL Long Edge"), width: 5000, height: 2400),
        "Postcard": .init(size: .code(14), width: 2164, height: 3288, declaredHeight: 3283),
        "EnvYou4": .init(size: .name("Envelope #4"), width: 2280, height: 5348, declaredHeight: 5341),
        "EnvChou3": .init(size: .name("Envelope MAX"), width: 2632, height: 5348, declaredHeight: 5341),
        "210x270mm": .init(size: .name("A4Short"), width: 4760, height: 6175),
        "195x270mm": .init(size: .name("ROC16K"), width: 4408, height: 6175),
        "184x260mm": .init(size: .name("16K 184X260MM"), width: 4152, height: 5942, declaredHeight: 5941),
        // The name says 195 x 270; it is what the filter sends for its 197 x 273 mm paper.
        "197x273mm": .init(size: .name("16K 195X270MM"), width: 4452, height: 6250),
    ]

    /// The paper for a sheet: Brother's own entry where there is one, else the sheet's dimensions
    /// sent the way the filter sends JIS B6, the one size it neither numbers nor names.
    public static func matching(_ media: MediaSize?, sheet: PageGeometry.Size) -> XL2HBPaper {
        let known = media ?? MediaSize.matching(
            widthPoints: sheet.width, heightPoints: sheet.height, allowingRotation: false)
        if let known, let paper = byName[known.ppdName] { return paper }
        func pixels(_ points: Double) -> Int { max(1, Int((points * 600 / 72).rounded()) - 2 * origin) }
        func tenths(_ points: Double) -> Int { Int((points * 254 / 72).rounded()) }
        return XL2HBPaper(
            size: .custom(width: tenths(sheet.width), height: tenths(sheet.height)),
            width: pixels(sheet.width), height: pixels(sheet.height))
    }
}

extension JobOptions.MediaType {
    /// The string Brother's filter puts in `BeginPage`'s `MediaType`.
    public var xl2hbName: String {
        switch self {
        case .plain: "dRegular"
        case .thin: "dThin"
        case .thick: "dThick"
        case .thicker: "dThick2"
        // Not a slip: the filter contains `dBond` and sends `dTransparency` when asked for bond.
        case .bond: "dTransparency"
        case .recycled: "dRecycled"
        case .envelope: "dEnvelopes"
        case .envelopeThin: "dEnvthin"
        case .envelopeThick: "dEnvthick"
        case .glossy: "dGlossy"
        case .postcard: "dPostcard"
        case .label: "dLabel"
        // Not offered (`PrinterModel.Backend.mediaTypes`), because Brother's driver does not.
        case .transparency: "dTransparency"
        }
    }
}
