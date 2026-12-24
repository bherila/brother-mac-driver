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
    /// Brother's own PPD. Only the XL2HB backend sends one: what the others accept is not known
    /// (bherila/brother-mac-driver#18).
    public enum MediaType: String, Sendable, Equatable, CaseIterable {
        case plain = "Plain", thin = "Thin", thick = "Thick", thicker = "Thicker", bond = "BOND"
        case recycled = "Recycled", envelope = "Env", envelopeThin = "EnvThin", envelopeThick = "EnvThick"
        case glossy = "Glossy", postcard = "PostCard", label = "Label"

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
            }
        }
    }

    public enum Compression: Sendable, Equatable {
        /// Protocol class 2.0; understood by every PCL XL device.
        case rle
        /// Protocol class 2.1; smaller output, enabled once proven on hardware.
        case deltaRow
    }

    public var colorMode: ColorMode = .auto
    public var duplex: Duplex = .none
    public var inputSlot: InputSlot = .auto
    public var media: MediaSize?
    public var mediaType: MediaType = .plain
    public var tonerSave = false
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
}
