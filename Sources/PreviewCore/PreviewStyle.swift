/// How documents look in the preview, on paper and in exported pages: a theme, and after it the user's own CSS.
package struct PreviewStyle: Equatable, Sendable {
    package enum Theme: String, CaseIterable, Sendable {
        /// Only `preview.css`. The others are rules that come after it.
        case github, book, compact

        package var title: String {
            switch self {
            case .github: "GitHub"
            case .book: "Book"
            case .compact: "Compact"
            }
        }

        var css: String? {
            switch self {
            case .github: nil
            case .book: Self.bookCSS
            case .compact: Self.compactCSS
            }
        }
        private static let bookCSS = WebFile.text(PackageResources.theme_book_css)
        private static let compactCSS = WebFile.text(PackageResources.theme_compact_css)
    }

    package var theme = Theme.github
    package var own: OwnCSS?

    package init(theme: Theme = .github, own: OwnCSS? = nil) { (self.theme, self.own) = (theme, own) }

    /// In a <style> element each, so that a mistake at the end of one leaves the next alone. None for the usual look.
    var sheets: [String] { [theme.css, own?.text].compactMap(\.self) }
}
