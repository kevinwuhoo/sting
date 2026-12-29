// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Sting",
    platforms: [.macOS(.v26)],
    dependencies: [
        // The Swift project's copy of GitHub's CommonMark + GFM parser (C). The only package; pinned on purpose.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.9.0"),
    ],
    targets: [
        // What counts as frontmatter, for parsing, colouring and editing alike.
        .target(name: "Frontmatter"),
        // Foundation-only: text in, blocks of HTML plus source lines out.
        .target(name: "MarkdownCore", dependencies: [
            "Frontmatter",
            .product(name: "cmark-gfm", package: "swift-cmark"),
            .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        ]),
        // Foundation-only: incremental line index and source tokenizer.
        .target(name: "SourceHighlighting", dependencies: ["Frontmatter"]),
        // Foundation-only: bytes <-> text without losing encoding, BOM or line endings.
        .target(name: "DocumentIO"),
        // Foundation-only: typing help, formatting and table commands. Text, line index and selections in, edits out.
        .target(name: "SourceEditing", dependencies: ["Frontmatter", "MarkdownCore", "SourceHighlighting"]),
        // Foundation-only: Notion and Google Docs, and what an online document is edited in on this Mac.
        .target(name: "CloudDocuments"),
        // AppKit + WebKit. A library so that tests and benchmarks drive the real app.
        .target(name: "AppCore", dependencies: ["Frontmatter", "MarkdownCore", "SourceHighlighting", "DocumentIO", "SourceEditing", "CloudDocuments"],
                // Mermaid and Temml, which `Drawings` loads when a document needs them.
                resources: [.copy("Resources/Drawing")]),
        .executableTarget(name: "Sting", dependencies: ["AppCore"]),

        .target(name: "TestCorpus"),
        .executableTarget(name: "bench", dependencies: ["AppCore", "MarkdownCore", "SourceHighlighting", "TestCorpus"]),
        .testTarget(name: "CoreTests", dependencies: ["MarkdownCore", "SourceHighlighting", "DocumentIO", "SourceEditing", "CloudDocuments", "TestCorpus"]),
        .testTarget(name: "AppTests", dependencies: ["AppCore", "MarkdownCore", "SourceHighlighting", "SourceEditing", "CloudDocuments", "TestCorpus"]),
    ]
)
