/// Leaves pages with nothing on them out of a job, whatever language it is in.
///
/// A page is only begun when its first ink arrives; the blank rows before it are made up again then,
/// so nothing has to be held. A two-sided job closes up around what is left out: the next page takes
/// the blank one's side of the sheet. Brother's Linux filter does the same with its `BRSkipBlank`.
/// If every page is blank, nothing is sent at all, rather than a job that opens and closes around no
/// pages, which is not something the languages say a printer has to take.
public struct BlankPageSkipper<Backend: PDLBackend>: PDLBackend {
    private var backend: Backend
    private let enabled: Bool
    private var jobBegun = false
    /// The page that has been asked for and not begun, and how many blank rows of it have come.
    private var pending: (geometry: PageGeometry, blankRows: Int)?

    /// Whether the page that `endPage` just closed was blank and left out.
    public private(set) var skippedLastPage = false

    public init(_ backend: Backend, enabled: Bool) {
        self.backend = backend
        self.enabled = enabled
    }

    public mutating func beginJob(to sink: inout some ByteSink) throws {
        if !enabled { try backend.beginJob(to: &sink) }
        jobBegun = !enabled
    }

    public mutating func beginPage(_ geometry: PageGeometry, to sink: inout some ByteSink) throws {
        if enabled {
            pending = (geometry, 0)
        } else {
            try backend.beginPage(geometry, to: &sink)
        }
    }

    public mutating func writeRow(_ row: UnsafeRawBufferPointer, to sink: inout some ByteSink) throws {
        if let (geometry, blankRows) = pending {
            let paper = geometry.format.paper
            if row.allSatisfy({ $0 == paper }) {
                pending?.blankRows += 1
                return
            }
            pending = nil
            if !jobBegun { try backend.beginJob(to: &sink) }
            jobBegun = true
            try backend.beginPage(geometry, to: &sink)
            let blank = [UInt8](repeating: paper, count: row.count)
            for _ in 0..<blankRows { try blank.withUnsafeBytes { try backend.writeRow($0, to: &sink) } }
        }
        try backend.writeRow(row, to: &sink)
    }

    public mutating func endPage(to sink: inout some ByteSink) throws {
        skippedLastPage = pending != nil
        pending = nil
        if !skippedLastPage { try backend.endPage(to: &sink) }
    }

    public mutating func endJob(to sink: inout some ByteSink) throws {
        pending = nil
        if jobBegun { try backend.endJob(to: &sink) }
    }
}
