import AppKit
import PDFKit
import Testing
@testable import AppCore
@testable import PreviewCore

/// Prints to files, as `PrintingTests` does.
@MainActor @Suite(.serialized) struct PageNumberTests {
    private static let long = "# Start\n\n" + (0..<250).map { "Paragraph \($0) says something.\n\n" }.joined()

    /// Every page ends with its number, once, in the middle of the margin at the foot.
    private func check(_ pdf: PDFDocument, from first: Int = 1, of total: Int? = nil) throws {
        for i in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: i)), text = try #require(page.string)
            let number = "\(first + i) of \(total ?? pdf.pageCount)"
            #expect(text.split(separator: "\n").last.map(String.init) == number, "page \(i)")
            #expect(text.components(separatedBy: " of ").count == 2, "page \(i)")
            let found = try #require(pdf.findString(number, withOptions: .literal).first { $0.pages.first == page })
            let place = found.bounds(for: page), paper = page.bounds(for: .mediaBox)
            #expect(abs(place.midX - paper.midX) < 1.5, "page \(i)")
            #expect(place.minY > 18 && place.maxY < PrintPage.margin - 9, "page \(i)")
            #expect((5...13).contains(place.height), "page \(i)")
        }
    }

    @Test func everyPageOfALongDocumentHasItsNumber() async throws {
        let h = try await Harness((0..<4000).map { "Paragraph \($0) says something.\n\n" }.joined())
        defer { h.close() }
        let pdf = try await h.document.pdf(settings: [:])
        #expect(pdf.pageCount > 100)
        for i in 0..<pdf.pageCount {
            #expect(pdf.page(at: i)?.string?.split(separator: "\n").last.map(String.init) == "\(i + 1) of \(pdf.pageCount)")
        }
    }

    @Test func aSinglePageHasNone() async throws {
        let h = try await Harness("Only this")
        defer { h.close() }
        let pdf = try await h.document.pdf(settings: [:])
        #expect(pdf.pageCount == 1)
        #expect(pdf.string?.trimmingCharacters(in: .whitespacesAndNewlines) == "Only this")
    }

    @Test func theChoiceIsRememberedAndChangesNothingElse() async throws {
        let h = try await Harness("[web](https://example.com/a) [jump](#far)\n\n" + Self.long + "## Far\n\nend")
        defer { h.close(); Preference.pageNumbers.isOn = true }
        let with = try await h.document.pdf(settings: [:])
        try check(with)
        Preference.pageNumbers.isOn = false
        let without = try await h.document.pdf(settings: [:])
        #expect(with.pageCount == without.pageCount)
        for i in 0..<with.pageCount {
            let lines = with.page(at: i)!.string!.split(separator: "\n"), plain = without.page(at: i)!.string!.split(separator: "\n")
            #expect(Array(lines.dropLast()) == plain, "page \(i)")
        }
        let links = with.page(at: 0)!.annotations
        #expect(links.count == 2 && links.count == without.page(at: 0)!.annotations.count)
        #expect(links.first?.url?.absoluteString == "https://example.com/a")
        #expect(links.last?.destination?.page == with.page(at: with.pageCount - 1))
    }

    @Test func aRangeKeepsTheNumbersOfTheWhole() async throws {
        let h = try await Harness(Self.long)
        defer { h.close() }
        let total = try await h.document.pdf(settings: [:]).pageCount
        let pdf = try await h.document.pdf(settings: [.allPages: false, .firstPage: 3, .lastPage: 5])
        #expect(pdf.pageCount == 3)
        try check(pdf, from: 3, of: total)
        let one = try await h.document.pdf(settings: [.allPages: false, .firstPage: 2, .lastPage: 2])
        #expect(one.pageCount == 1)
        try check(one, from: 2, of: total)
    }

    @Test(arguments: [(NSSize(width: 612, height: 792), true, 1.0), (NSSize(width: 842, height: 1191), false, 1), (NSSize(width: 420, height: 595), false, 1),
                      (NSSize(width: 595, height: 842), false, 0.5), (NSSize(width: 595, height: 842), true, 1.6)])
    func papersAndScales(paper: NSSize, landscape: Bool, scale: Double) async throws {
        let h = try await Harness(Self.long)
        defer { h.close() }
        let info = h.document.printInfo.copy() as! NSPrintInfo
        info.paperSize = paper
        info.orientation = landscape ? .landscape : .portrait
        info.scalingFactor = scale
        _ = h.document.shouldChangePrintInfo(info)
        let pdf = try await h.document.pdf(settings: [:]), size = pdf.page(at: 0)!.bounds(for: .mediaBox).size
        #expect(pdf.pageCount > 1)
        #expect((size.width > size.height) == landscape)
        try check(pdf)
    }

    /// The print panel says that its context is flipped, but draws it like any other.
    @Test func numbersAreUprightInThePrintPanel() throws {
        func picture(flipped: Bool) throws -> Data {
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: flipped)
            PageNumbers.draw("7 of 7", on: NSSize(width: 200, height: 60), scale: 1)
            context.flush()
            return try #require(bitmap.tiffRepresentation)
        }
        let upright = try picture(flipped: false), drawn = try #require(NSBitmapImageRep(data: upright))
        #expect((0..<60).contains { y in (0..<200).contains { drawn.colorAt(x: $0, y: y)!.alphaComponent > 0.5 } })
        #expect(try picture(flipped: true) == upright)
    }

    /// The checkbox changes what is printed now and what the next panel starts with.
    @Test func theCheckbox() throws {
        useOwnSettings()
        defer { Preference.pageNumbers.isOn = true }
        let info = NSPrintInfo(), option = PageNumberOption()
        info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] = true
        option.loadView()
        option.representedObject = info
        #expect(option.button.state == .on)
        option.button.performClick(nil)
        #expect(info.dictionary()[NSPrintInfo.AttributeKey.headerAndFooter] as? Bool == false)
        #expect(!Preference.pageNumbers.isOn && option.localizedSummaryItems().first?[.itemDescription] == "Off")
        let next = PageNumberOption()
        next.loadView()
        #expect(next.button.state == .off)
        next.button.performClick(nil) // without a print job, as in the panel of Export as PDF
        #expect(Preference.pageNumbers.isOn)
    }
}
