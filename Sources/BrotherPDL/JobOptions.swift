/// Everything about a job that the print dialog can change. Backends read what applies to them.
public struct JobOptions: Sendable, Equatable {
    public enum ColorMode: Sendable, Equatable {
        /// Colour, but pages whose pixels are all neutral are sent as grayscale so they print with black toner only.
        case auto
        case color
        case mono
    }

    public enum Duplex: Sendable, Equatable {
        case none
        /// Flip on the long edge (book style).
        case longEdge
        /// Flip on the short edge (notepad style).
        case shortEdge
    }

    public enum InputSlot: Sendable, Equatable {
        case auto, tray1, tray2, manual
    }

    /// What the paper is, for the fuser. Raw values are the PPD's `MediaType` keywords, as in
    /// Brother's own PPD, which has no transparencies; brlaser does. Each language has its own names
    /// for them and its own selection (`PrinterModel.Backend.mediaTypes`).
    public enum MediaType: String, Sendable, Equatable, CaseIterable {
        case plain = "Plain", thin = "Thin", thick = "Thick", thicker = "Thicker", bond = "BOND"
        case recycled = "Recycled", envelope = "Env", envelopeThin = "EnvThin", envelopeThick = "EnvThick"
        case glossy = "Glossy", postcard = "PostCard", label = "Label", transparency = "Transparency"

        public var displayName: String {
            switch self {
            case .plain: "Plain Paper"
            case .thin: "Thin Paper"
            case .thick: "Thick Paper"
            case .thicker: "Thicker Paper"
            case .bond: "Bond Paper"
            case .recycled: "Recycled Paper"
            case .envelope: "Envelopes"
            case .envelopeThin: "Thin Envelopes"
            case .envelopeThick: "Thick Envelopes"
            case .glossy: "Glossy Paper"
            case .postcard: "Postcard"
            case .label: "Labels"
            case .transparency: "Transparencies"
            }
        }
    }

    public enum Compression: Sendable, Equatable {
        /// Protocol class 2.0; understood by every PCL XL device.
        case rle
        /// Protocol class 2.1; smaller output, enabled once proven on hardware.
        case deltaRow
    }

    /// Help for paper that comes out curled or toner that rubs off; Brother's driver offers the two
    /// as alternatives. What the printer does about it is its own business.
    public enum ImproveOutput: String, Sendable, Equatable, CaseIterable {
        case off = "OFF", lessPaperCurl = "BRLessPaperCurl", fixIntensity = "BRFixIntensity"
    }

    /// How colours are turned into toner, where the driver does it (XL2HB).
    public enum ColorMatching: String, Sendable, Equatable, CaseIterable {
        case normal = "Normal"
        /// As `normal`, with the colours made stronger first.
        case vivid = "Vivid"
        /// Each toner is simply what its component leaves out: no model of ink or paper.
        case none = "None"
    }

    /// Brightness, contrast and saturation run from -20 to 20, as in Brother's driver.
    public static let adjustmentRange = -20...20

    public var colorMode: ColorMode = .auto
    public var duplex: Duplex = .none
    public var inputSlot: InputSlot = .auto
    public var media: MediaSize?
    public var mediaType: MediaType = .plain
    public var tonerSave = false
    /// XL2HB's nine amounts of toner to a pixel, in place of a dot or none.
    public var fine = false
    public var improveOutput: ImproveOutput = .off
    /// Pages with nothing on them are left out of the job.
    public var skipBlankPages = false
    public var colorMatching: ColorMatching = .normal
    public var brightness = 0
    public var contrast = 0
    public var saturation = 0
    /// Solid black gets some of the other three toners underneath.
    public var enhanceBlack = false
    public var compression: Compression = .rle
    /// Brother-specific PJL variables were observed ahead of the vendor's host-based language, not
    /// PCL XL, so they can be switched off as a group if a device rejects them.
    public var brotherPJL = true
    /// Ask the printer to print a sheet describing any PCL XL error. For bring-up; wastes paper otherwise.
    public var errorPage = false
    public var jobName: String?
    /// When the job was sent, as `YYYYMMDDhhmmss`. Only XL2HB carries it.
    public var jobTime: String?

    public init() {}

    /// The options as chosen in a PPD: `choice` gives the marked choice of an option keyword, or nil.
    /// The keywords are `PPDGenerator`'s. Page-level facts (size, duplex) come from the raster instead.
    public init(jobTitle: String?, choice: (String) -> String?) {
        self.init()
        jobName = jobTitle
        func number(_ option: String) -> Int {
            let range = Self.adjustmentRange
            return choice(option).flatMap { Int($0) }.map { min(max($0, range.lowerBound), range.upperBound) } ?? 0
        }

        switch choice("ColorModel") {
        case "RGB": colorMode = .color
        case "Gray": colorMode = .mono
        default: colorMode = .auto
        }
        switch choice("InputSlot") {
        case "Tray1": inputSlot = .tray1
        case "Tray2": inputSlot = .tray2
        case "Manual": inputSlot = .manual
        default: inputSlot = .auto
        }
        mediaType = choice("MediaType").flatMap(MediaType.init) ?? .plain
        tonerSave = choice("BRTonerSaveMode") == "ON"
        fine = choice("BRResolution") == "Fine"
        improveOutput = choice("BRImproveOutput").flatMap(ImproveOutput.init) ?? .off
        skipBlankPages = choice("BRSkipBlank") == "ON"
        colorMatching = choice("BRColorMatching").flatMap(ColorMatching.init) ?? .normal
        brightness = number("BRBrightness")
        contrast = number("BRContrast")
        saturation = number("BRSaturation")
        enhanceBlack = choice("BREnhanceBlack") == "ON"
        compression = choice("BRCompression") == "DeltaRow" ? .deltaRow : .rle
        brotherPJL = choice("BRPJL") != "OFF"
        errorPage = choice("BRErrorPage") == "ON"
    }
}
