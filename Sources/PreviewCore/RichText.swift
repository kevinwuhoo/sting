import AppKit
import ImageIO
import MarkdownCore
import UniformTypeIdentifiers
import WebKit

/// A document, or a part of one, as formatted text for the clipboard.
///
/// `HTMLExport` parses the blocks and `rich-text.js` writes them, so nothing comes out that is not on its lists. Other
/// apps parse the result, some of them in a browser, and none of them gets a script, a class, or a path on this Mac.
/// RTF is made from that HTML and from nothing else, and holds text, links and pictures only.
///
/// Every app takes the form it knows best. Browsers and WebKit take HTML. Apps built on Apple's text system take RTFD,
/// which can hold pictures. Office apps know RTF and its own kind of pictures.
@MainActor package enum RichText {
    package struct Copy: Sendable {
        package var html: Data
        /// Nil if the text is too long or too deeply nested for it.
        package var rtf: Data?
        /// Only if there are pictures. RTF does as well otherwise.
        package var rtfd: Data?
    }

    package struct Failure: LocalizedError {
        package init() {}
        package var errorDescription: String? { "The text couldn’t be copied as rich text." }
        package var recoverySuggestion: String? { "It may be too large or too complex. Try again, or select a part of it." }
    }

    /// In bytes, before they are encoded. Less than in an exported file, as the clipboard holds each picture up to three
    /// times, in memory. An image counts as often as it is used.
    nonisolated static let maxImageSize = 10_000_000, maxImagesSize = 40_000_000
    /// Beyond this many bytes of HTML there is no RTF, which takes far longer to make.
    nonisolated static let maxRTFSource = 4_000_000

    package static func copy(of text: TextSnapshot, as dialect: any Dialect, folder: URL?, allowsRemoteImages: Bool) async throws -> Copy {
        let blocks = await Renderer().render(text, as: dialect).blocks.map(\.html)
        return try await copy(of: blocks, folder: folder, allowsRemoteImages: allowsRemoteImages)
    }

    /// The blocks need not be ones that the parser would make.
    package static func copy(of blocks: [String], folder: URL?, allowsRemoteImages: Bool) async throws -> Copy {
        do {
            let (view, _) = try await HTMLExport.read(blocks, folder: folder, allowsRemoteImages: allowsRemoteImages)
            try await HTMLExport.draw(in: view, asRichText: true)
            let written = try await HTMLExport.call(view, "return exporter.writeRich();", [:])
            guard let body = written.first else { throw Failure() }
            let pieces = body.utf8.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }

            var images = await load(Array(written.dropFirst()), uses: uses(in: pieces))
            let drawn = images.filter { if case .svg = $0.value { true } else { false } }
            if !drawn.isEmpty {
                let order = drawn.keys.sorted()
                let addresses = order.compactMap { n in if case .svg(let data) = drawn[n]! { "data:image/svg+xml;base64," + data.base64EncodedString() } else { nil } }
                // Not worth failing for. The descriptions stay.
                let painted = (try? await HTMLExport.call(view, "return await exporter.paint(addresses);", ["addresses": addresses])) ?? []
                for (i, n) in order.enumerated() { images[n] = i < painted.count ? Picture(painted: painted[i]).map(Loaded.picture) : nil }
            }
            return await assemble(pieces, images.compactMapValues { if case .picture(let picture) = $0 { picture } else { nil } })
        } catch {
            throw Failure()
        }
    }

    // MARK: Pictures

    struct Picture: Sendable {
        var data: Data
        /// PNG, JPEG or GIF, which every app takes.
        var type: UTType
        /// In points.
        var size: NSSize
        /// It has more pixels than that, so the HTML has to say how large it is.
        var needsSize = false

        init(data: Data, type: UTType, size: NSSize) { (self.data, self.type, self.size) = (data, type, size) }

        /// What `paint` in the page gives.
        init?(painted: String) {
            let parts = painted.split(separator: " ")
            guard parts.count == 3, let width = Double(parts[0]), let height = Double(parts[1]), width > 0, height > 0, let data = Data(base64Encoded: String(parts[2])) else { return nil }
            self.init(data: data, type: .png, size: NSSize(width: width, height: height))
            needsSize = true
        }
    }
    private enum Loaded: Sendable { case picture(Picture), svg(Data) }

    /// After the text come the number of a picture, its size and its description, and then text again.
    private nonisolated static func uses(in pieces: [String]) -> [Int: Int] {
        var uses: [Int: Int] = [:]
        for i in stride(from: 1, to: pieces.count - 1, by: 4) { if let n = Int(pieces[i]) { uses[n, default: 0] += 1 } }
        return uses
    }

    /// Those that can go along, by number.
    @concurrent private static func load(_ addresses: [String], uses: [Int: Int]) async -> [Int: Loaded] {
        var loaded: [Int: Loaded] = [:], room = maxImagesSize
        for (n, address) in addresses.enumerated() {
            guard let count = uses[n] else { continue }
            let most = min(maxImageSize, room / count)
            let found: (data: Data, isSVG: Bool)?
            if address.hasPrefix("data:") {
                found = decode(address)
            } else if let path = URL(string: address)?.path(percentEncoded: false), let image = await PreviewSchemeHandler.image(at: path, maxBytes: most) {
                found = (image.data, image.type == "image/svg+xml")
            } else {
                found = nil
            }
            guard let found, found.data.count <= most else { continue }
            if found.isSVG {
                loaded[n] = .svg(found.data)
                room -= found.data.count * count
            } else if let picture = picture(from: found.data), picture.data.count <= most {
                loaded[n] = .picture(picture)
                room -= picture.data.count * count
            }
        }
        return loaded
    }

    private nonisolated static func decode(_ address: String) -> (Data, Bool)? {
        guard let comma = address.firstIndex(of: ","), let text = String(address[address.index(after: comma)...]).removingPercentEncoding else { return nil }
        let head = address[..<comma].lowercased()
        let data = head.hasSuffix(";base64") ? Data(base64Encoded: text, options: .ignoreUnknownCharacters) : Data(text.utf8)
        return data.map { ($0, head.hasPrefix("data:image/svg+xml")) }
    }

    /// Judged by what is in it. Whatever is not PNG, JPEG or GIF becomes PNG.
    private nonisolated static func picture(from data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0, width * height < 100_000_000 else { return nil }
        // Photos may be stored on their side.
        let isTurned = (info[kCGImagePropertyOrientation] as? Int).map { $0 > 4 } ?? false
        let size = isTurned ? NSSize(width: height, height: width) : NSSize(width: width, height: height)
        if [.png, .jpeg, .gif].contains(type) { return Picture(data: data, type: type, size: size) }
        return png(from: source, longest: max(width, height)).map { Picture(data: $0, type: .png, size: size) }
    }

    /// Upright, and no longer than this many pixels. With `size`, that is how large it says it is, in points.
    nonisolated static func png(from source: CGImageSource, longest: Double, width: Double? = nil) -> Data? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        let dpi = width.map { 72 * Double(image.width) / $0 } ?? 72
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: The forms

    @concurrent private static func assemble(_ pieces: [String], _ pictures: [Int: Picture]) async -> Copy {
        // Without it some apps take UTF-8 for something else.
        var html = Data("<meta charset=\"utf-8\">".utf8), plain = ""
        let encoded = pictures.mapValues { Data("data:\($0.type.preferredMIMEType ?? "image/png");base64,".utf8) + $0.data.base64EncodedData() }
        for i in stride(from: 0, to: pieces.count, by: 4) {
            html.append(contentsOf: pieces[i].utf8)
            plain += pieces[i]
            guard i + 4 < pieces.count else { break }
            var size = pieces[i + 2]
            let alt = pieces[i + 3]
            guard let n = Int(pieces[i + 1]), let picture = pictures[n], let address = encoded[n] else {
                html.append(contentsOf: alt.utf8)
                plain += alt
                continue
            }
            if picture.needsSize, size.isEmpty { size = " width=\"\(Int(picture.size.width))\" height=\"\(Int(picture.size.height))\"" }
            html.append(Data("<img src=\"".utf8) + address + Data("\" alt=\"\(alt)\"\(size) style=\"max-width: 100%\">".utf8))
            plain += "<img src=\"\(n)\" alt=\"\(alt)\"\(size)>"
        }
        guard plain.utf8.count <= maxRTFSource, let text = AttributedText(html: plain, pictures: pictures) else { return Copy(html: html) }
        return Copy(html: html, rtf: text.rtf, rtfd: text.rtfd)
    }
}
