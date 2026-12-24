/// A printer this driver ships a PPD for.
public struct PrinterModel: Sendable, Equatable {
    public enum Backend: String, Sendable {
        /// Colour PCL XL (PCL 6) raster, 8-bit gray or RGB.
        case pclxl
        /// Brother's host-based mono format, 1-bit black.
        case mono
        /// Brother's host-based colour format, four 1-bit planes halftoned here.
        case xl2hb

        /// The media types the PPD offers. For XL2HB they are the ones in Brother's own PPD, for mono
        /// brlaser's. What a PCL XL printer accepts is not known (bherila/brother-mac-driver#18), so
        /// that list is XL2HB's too, tucked away among the advanced options.
        public var mediaTypes: [JobOptions.MediaType] {
            switch self {
            case .xl2hb, .pclxl: JobOptions.MediaType.allCases.filter { $0 != .transparency }
            case .mono: JobOptions.MediaType.allCases.filter { $0.brlaserName != nil }
            }
        }
    }

    /// Unprintable border in points.
    public struct Margins: Sendable, Equatable {
        public var left: Double, bottom: Double, right: Double, top: Double

        public init(left: Double, bottom: Double, right: Double, top: Double) {
            self.left = left
            self.bottom = bottom
            self.right = right
            self.top = top
        }
    }

    /// Model name exactly as the printer reports it in its IEEE-1284 device ID (`MDL:`), e.g. `MFC-9330CDW`.
    public let name: String
    public let backend: Backend
    public let duplex: Bool
    /// Input slots offered in the print dialog, by PPD keyword. `Auto` is always first.
    public let inputSlots: [(keyword: String, displayName: String)]
    /// Page-size keywords this model takes, or nil for everything in `MediaSize.all`.
    public let mediaNames: [String]?
    /// Model-wide margins, or nil to use each `MediaSize`'s own.
    public let margins: Margins?
    /// Pages per minute, for the PPD's informational `*Throughput`.
    public let pagesPerMinute: Int
    /// Whether output has been checked on a real unit of this model.
    public let verified: Bool

    public var color: Bool { backend != .mono }
    public var makeAndModel: String { "Brother \(name)" }

    /// File name for the generated PPD, without extension.
    public var ppdBaseName: String { "Brother-\(name.map { $0 == " " ? "-" : $0 }.map(String.init).joined())" }

    public var mediaSizes: [MediaSize] {
        guard let mediaNames else { return MediaSize.all }
        return mediaNames.compactMap(MediaSize.named)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.name == rhs.name }
}

extension PrinterModel {
    private static let traySlots = [("Auto", "Auto Select"), ("Tray1", "Tray 1"), ("Manual", "Manual Feed")]

    public static let all: [PrinterModel] = [
        PrinterModel(
            name: "MFC-9330CDW", backend: .pclxl, duplex: true, inputSlots: traySlots,
            mediaNames: nil, margins: nil, pagesPerMinute: 22, verified: false),
        // Siblings that Brother lists with the same PCL 6 emulation and print engine. The names are
        // what each is expected to report as MDL: Brother's HL models append " series", its MFC
        // models do not. Neither has been seen on the wire.
        PrinterModel(
            name: "MFC-9340CDW", backend: .pclxl, duplex: true, inputSlots: traySlots,
            mediaNames: nil, margins: nil, pagesPerMinute: 22, verified: false),
        PrinterModel(
            name: "HL-3170CDW series", backend: .pclxl, duplex: true, inputSlots: traySlots,
            mediaNames: nil, margins: nil, pagesPerMinute: 22, verified: false),
        // Host-based colour: these take XL2HB and nothing else (bherila/brother-mac-driver#21). Brother's
        // Linux packages for all three carry the very same filter binary and tables, which is the
        // evidence that one encoder serves them. Names follow the same expectation as above.
        PrinterModel(
            name: "HL-3140CW series", backend: .xl2hb, duplex: false, inputSlots: traySlots,
            mediaNames: nil, margins: nil, pagesPerMinute: 18, verified: false),
        PrinterModel(
            name: "HL-3150CDW series", backend: .xl2hb, duplex: true, inputSlots: traySlots,
            mediaNames: nil, margins: nil, pagesPerMinute: 18, verified: false),
        PrinterModel(
            name: "MFC-9130CW", backend: .xl2hb, duplex: false, inputSlots: traySlots,
            mediaNames: nil, margins: nil, pagesPerMinute: 18, verified: false),
        // Sizes and margins as used by the brlaser project for this family.
        PrinterModel(
            name: "HL-2140 series", backend: .mono, duplex: false, inputSlots: traySlots,
            mediaNames: ["A4", "Letter", "Legal", "Executive", "A5", "A6", "B5", "B6", "EnvDL", "EnvC5", "EnvMonarch"],
            margins: Margins(left: 8, bottom: 8, right: 8, top: 16), pagesPerMinute: 22, verified: false),
    ]

    /// The unprintable margins this driver assumes for `size` on this model: the model's own if it
    /// has them, otherwise the size's. The PPD's ImageableArea and the calibration page's frame both
    /// come from here, so the frame is drawn exactly where the driver thinks the printable area ends.
    public func margins(for size: MediaSize) -> Margins {
        let uniform = size.marginPoints
        return margins ?? Margins(left: uniform, bottom: uniform, right: uniform, top: uniform)
    }

    /// Looks a model up by its name, ignoring case and a trailing " series".
    public static func named(_ name: String) -> PrinterModel? {
        func key(_ text: String) -> String {
            let lowered = text.lowercased()
            return lowered.hasSuffix(" series") ? String(lowered.dropLast(7)) : lowered
        }
        return all.first { key($0.name) == key(name) }
    }
}
