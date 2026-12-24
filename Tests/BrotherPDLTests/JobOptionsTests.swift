import Testing

@testable import BrotherPDL

@Suite struct JobOptionsTests {
    private func options(_ choices: [String: String]) -> JobOptions {
        JobOptions(jobTitle: "t") { choices[$0] }
    }

    /// The PPD generator writes the keywords and `JobOptions` reads them; nothing but this holds the
    /// two together. Every choice of every option a model offers, other than the ones CUPS turns
    /// into the raster, has to make a difference, and the PPD's defaults have to make none.
    @Test func everyChoiceInEveryPPDIsRead() {
        let inTheRaster: Set<String> = ["PageSize", "PageRegion", "Resolution", "Duplex"]
        for model in PrinterModel.all {
            let lines = PPDGenerator.ppd(for: model).split(separator: "\n").map(String.init)
            var defaults: [String: String] = [:]
            for line in lines where line.hasPrefix("*Default") {
                let parts = line.dropFirst(8).split(separator: ":", maxSplits: 1).map(String.init)
                defaults[parts[0]] = String(parts[1].dropFirst())
            }
            let untouched = options([:])
            #expect(options(defaults) == untouched, "\(model.name)")
            for keyword in lines.compactMap({ $0.hasPrefix("*OpenUI *") ? $0.dropFirst(9).split(separator: "/").first.map(String.init) : nil })
            where !inTheRaster.contains(keyword) {
                let choices = lines.filter { $0.hasPrefix("*\(keyword) ") }
                    .map { String($0.dropFirst(keyword.count + 2).prefix { $0 != "/" }) }
                #expect(choices.count > 1 && choices.contains(defaults[keyword] ?? ""), "\(keyword)")
                for choice in choices where choice != defaults[keyword] {
                    #expect(options([keyword: choice]) != untouched, "\(model.name): \(keyword)=\(choice)")
                }
            }
        }
    }

    @Test func numbersAreReadAndKeptInRange() {
        let read = options(["BRBrightness": "-15", "BRContrast": "500", "BRSaturation": "much"])
        #expect((read.brightness, read.contrast, read.saturation) == (-15, 20, 0))
    }
}
