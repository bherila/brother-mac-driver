import Testing

@testable import BrotherPDL

/// Structural checks. Conformance to the PPD specification is checked by `cupstestppd` in scripts/e2e-test.sh.
@Suite struct PPDGeneratorTests {
    let model = PrinterModel.named("MFC-9330CDW")!
    var ppd: String { PPDGenerator.ppd(for: model) }
    var lines: [Substring] { ppd.split(separator: "\n", omittingEmptySubsequences: false) }

    /// Choice keywords of a `*Keyword choice/Text: "code"` option, in order.
    func choices(_ keyword: String) -> [String] {
        lines.filter { $0.hasPrefix("*\(keyword) ") }
            .compactMap { $0.dropFirst(keyword.count + 2).split(separator: "/").first.map(String.init) }
    }

    func value(_ keyword: String) -> String? {
        lines.first { $0.hasPrefix("*\(keyword): ") }.map { String($0.dropFirst(keyword.count + 3)) }
    }

    @Test func identifiesTheModelForAutomaticMatching() {
        #expect(value("1284DeviceID") == "\"MFG:Brother;MDL:MFC-9330CDW;\"")
        #expect(value("ModelName") == "\"Brother MFC-9330CDW\"")
        #expect(value("PCFileName") == "\"BR330CDW.PPD\"")
        #expect(value("BRBackend") == "\"pclxl\"")
    }

    @Test func routesRasterToTheInstalledFilter() {
        #expect(value("cupsFilter") == "\"application/vnd.cups-raster 50 /Library/Printers/BrotherOSS/filter/rastertobrother\"")
    }

    @Test func pcFileNameIsEightDotThree() {
        let name = PPDGenerator.pcFileName(model)
        #expect(name.count <= 12)
        #expect(name == name.uppercased())
        #expect(name.hasSuffix(".PPD"))
    }

    @Test func everyMediaSizeAppearsInAllFourSections() {
        let expected = MediaSize.all.map(\.ppdName)
        for keyword in ["PageSize", "PageRegion", "ImageableArea", "PaperDimension"] {
            #expect(choices(keyword) == expected, "\(keyword)")
        }
    }

    @Test func imageableAreaMatchesTheMediaTable() {
        #expect(lines.contains("*ImageableArea Letter/US Letter: \"12 12 600 780\""))
        #expect(lines.contains("*PaperDimension A4/A4: \"595 842\""))
    }

    /// The keywords the filter looks up (FilterSupport.swift) must exist with the choices it compares against.
    @Test func optionKeywordsMatchWhatTheFilterReads() {
        #expect(choices("ColorModel") == ["Auto", "RGB", "Gray"])
        #expect(choices("Duplex") == ["None", "DuplexNoTumble", "DuplexTumble"])
        #expect(choices("InputSlot") == ["Auto", "Tray1", "Manual"])
        #expect(choices("BRTonerSaveMode") == ["OFF", "ON"])
        #expect(choices("BRCompression") == ["RLE", "DeltaRow"])
        #expect(choices("BRPJL") == ["ON", "OFF"])
        #expect(choices("BRErrorPage") == ["OFF", "ON"])
    }

    @Test func everyDefaultNamesAnExistingChoice() {
        for line in lines where line.hasPrefix("*Default") {
            let parts = line.dropFirst("*Default".count).split(separator: ":", maxSplits: 1)
            let keyword = String(parts[0])
            let choice = parts[1].trimmingPrefix(" ")
            guard !["ColorSpace", "Font"].contains(keyword) else { continue }
            #expect(choices(keyword).contains(String(choice)), "*Default\(keyword): \(choice)")
        }
    }

    @Test func rasterIsRequestedAs8BitSRGBOrGrayAt600dpi() {
        func code(_ prefix: String) -> String {
            lines.first { $0.hasPrefix(prefix) }.map(String.init) ?? ""
        }
        #expect(code("*ColorModel Gray/").hasSuffix("\"<</cupsColorSpace 18/cupsColorOrder 0/cupsBitsPerColor 8>>setpagedevice\""))
        #expect(code("*ColorModel Auto/").hasSuffix("\"<</cupsColorSpace 19/cupsColorOrder 0/cupsBitsPerColor 8>>setpagedevice\""))
        #expect(code("*ColorModel RGB/").hasSuffix("\"<</cupsColorSpace 19/cupsColorOrder 0/cupsBitsPerColor 8>>setpagedevice\""))
        #expect(code("*Resolution 600dpi/").hasSuffix("\"<</HWResolution[600 600]>>setpagedevice\""))
    }

    @Test func isPlainASCIIWithBalancedUIBlocks() {
        let nonASCII = ppd.unicodeScalars.filter { !$0.isASCII }
        #expect(nonASCII.isEmpty)
        let opened = lines.filter { $0.hasPrefix("*OpenUI ") }.count
        let closed = lines.filter { $0.hasPrefix("*CloseUI: ") }.count
        #expect(opened == closed && opened > 5)
        #expect(ppd.hasPrefix("*PPD-Adobe: \"4.3\"\n"))
    }

    // MARK: Every model

    @Test func everyModelHasAUniqueFileNameShortNameAndDeviceID() {
        let models = PrinterModel.all
        #expect(Set(models.map(\.ppdBaseName)).count == models.count)
        #expect(Set(models.map(PPDGenerator.pcFileName)).count == models.count)
        #expect(Set(models.map(\.name)).count == models.count)
        for model in models {
            let name = PPDGenerator.pcFileName(model)
            #expect(name.count <= 12 && name == name.uppercased(), "\(name)")
            #expect(!model.ppdBaseName.contains(" "))
            #expect(PrinterModel.named(model.name) == model)
        }
    }

    @Test func colourSiblingsShareTheFlagshipsOptions() {
        func options(_ name: String) -> [Substring] {
            PPDGenerator.ppd(for: PrinterModel.named(name)!).split(separator: "\n")
                .filter { $0.hasPrefix("*OpenUI ") || $0.hasPrefix("*Default") || $0.hasPrefix("*cupsFilter") || $0.hasPrefix("*BRBackend") }
        }
        #expect(options("MFC-9340CDW") == options("MFC-9330CDW"))
        #expect(options("HL-3170CDW") == options("MFC-9330CDW"))
    }

    // MARK: Host-based colour models

    @Test func hostBasedModelsOfferMediaTypesAndNoPCLXLOptions() {
        for name in ["HL-3140CW", "HL-3150CDW", "MFC-9130CW"] {
            let model = PrinterModel.named(name)!
            let lines = PPDGenerator.ppd(for: model).split(separator: "\n").map(String.init)
            #expect(model.backend == .xl2hb && model.color)
            #expect(lines.contains("*BRBackend: \"xl2hb\"") && lines.contains("*ColorDevice: True"))
            let types = lines.filter { $0.hasPrefix("*MediaType ") }.map { String($0.dropFirst(11).prefix { $0 != "/" }) }
            #expect(types == JobOptions.MediaType.allCases.map(\.rawValue).filter { $0 != "Transparency" })
            #expect(lines.contains("*UIConstraints: *MediaType Label *InputSlot Tray1"))
            #expect(lines.filter { $0.hasPrefix("*OpenGroup") } == ["*OpenGroup: Color/Color Settings"])
            #expect(lines.contains("*BRBrightness -20/-20: \"\"") && lines.contains("*BRBrightness 5/+5: \"\""))
            #expect(lines.contains("*DefaultMediaType: Plain"))
            for keyword in ["BRCompression", "BRPJL", "BRErrorPage"] {
                let offered = lines.contains { $0.hasPrefix("*OpenUI *\(keyword)/") }
                #expect(!offered, "\(keyword)")
            }
            #expect(lines.contains { $0.hasPrefix("*OpenUI *Duplex/") } == (name == "HL-3150CDW"))
        }
    }

    /// What a PCL XL printer makes of a media type is unknown, so it is not among the everyday options.
    @Test func mediaTypeIsAnAdvancedOptionOnPCLXLModels() throws {
        let ppd = PPDGenerator.ppd(for: PrinterModel.named("MFC-9330CDW")!)
        let group = try #require(ppd.components(separatedBy: "*OpenGroup: Advanced/Advanced").last)
        #expect(ppd.components(separatedBy: "*OpenUI *MediaType/").count == 2 && group.contains("*OpenUI *MediaType/"))
        for keyword in ["BRResolution", "BRImproveOutput", "BRColorMatching", "BRBrightness", "BREnhanceBlack"] {
            #expect(!ppd.contains("*OpenUI *\(keyword)/"), "\(keyword)")
        }
    }

    // MARK: Mono models

    @Test func monoMediaTypesAreTheOnesBrlaserNames() {
        let types = monoLines.filter { $0.hasPrefix("*MediaType ") }.map { String($0.dropFirst(11).prefix { $0 != "/" }) }
        #expect(types == ["Plain", "Thin", "Thick", "Thicker", "BOND", "Env", "EnvThin", "EnvThick", "Transparency"])
    }

    var monoLines: [Substring] {
        PPDGenerator.ppd(for: PrinterModel.named("HL-2140")!).split(separator: "\n", omittingEmptySubsequences: false)
    }

    @Test func monoModelIsFoundWithOrWithoutSeries() {
        #expect(PrinterModel.named("HL-2140 series")?.backend == .mono)
        #expect(PrinterModel.named("hl-2140")?.name == "HL-2140 series")
    }

    @Test func monoPPDIdentityAndFileNames() {
        let model = PrinterModel.named("HL-2140")!
        #expect(model.ppdBaseName == "Brother-HL-2140-series")
        #expect(PPDGenerator.pcFileName(model) == "BRHL2140.PPD")
        #expect(monoLines.contains("*1284DeviceID: \"MFG:Brother;MDL:HL-2140 series;\""))
        #expect(monoLines.contains("*BRBackend: \"mono\""))
        #expect(monoLines.contains("*ColorDevice: False"))
    }

    @Test func monoPPDRequestsOneBitBlackAndOffersNoColourOrPCLXLOptions() {
        let resolution = monoLines.first { $0.hasPrefix("*Resolution 600dpi/") }.map(String.init) ?? ""
        #expect(resolution.hasSuffix("\"<</HWResolution[600 600]/cupsColorSpace 3/cupsColorOrder 0/cupsBitsPerColor 1>>setpagedevice\""))
        for keyword in ["ColorModel", "Duplex", "BRCompression", "BRPJL", "BRErrorPage"] {
            let offered = monoLines.contains { $0.hasPrefix("*OpenUI *\(keyword)/") }
            #expect(!offered, "\(keyword)")
        }
    }

    @Test func monoPPDUsesItsOwnMarginsAndSizeList() {
        #expect(monoLines.contains("*ImageableArea Letter/US Letter: \"8 8 604 776\""))
        let sizes = monoLines.filter { $0.hasPrefix("*PageSize ") }.compactMap { $0.dropFirst(10).split(separator: "/").first.map(String.init) }
        #expect(sizes == ["A4", "Letter", "Legal", "Executive", "A5", "A6", "B5", "B6", "EnvDL", "EnvC5", "EnvMonarch"])
    }
}

/// The PPD's ImageableArea and the calibration page's frame (`pxltool testpdf --model`) share one
/// rule. The HL-2140 page once carried a 12 pt frame while its PPD said 8 pt and 16 pt, so a sheet
/// measured against it could not say whether the printer agreed with this driver.
@Suite struct PrinterModelMarginTests {
    @Test func aModelWithItsOwnMarginsUsesThemForEverySize() throws {
        let model = try #require(PrinterModel.named("HL-2140"))
        for size in model.mediaSizes {
            #expect(model.margins(for: size) == PrinterModel.Margins(left: 8, bottom: 8, right: 8, top: 16))
        }
    }

    @Test func aModelWithoutUsesEachSizesOwn() throws {
        let model = try #require(PrinterModel.named("MFC-9330CDW"))
        let letter = try #require(MediaSize.named("Letter"))
        #expect(model.margins(for: letter) == PrinterModel.Margins(left: 12, bottom: 12, right: 12, top: 12))
    }

    @Test func thePPDsImageableAreaIsTheSameRule() throws {
        let model = try #require(PrinterModel.named("HL-2140"))
        let ppd = PPDGenerator.ppd(for: model)
        // Letter is 612 x 792 pt: 8 pt in from the left and bottom, 8 from the right, 16 from the top.
        #expect(ppd.contains("*ImageableArea Letter/US Letter: \"8 8 604 776\""))
    }
}
