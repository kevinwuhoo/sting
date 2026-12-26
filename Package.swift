// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Sting",
    platforms: [.macOS(.v26)],
    dependencies: [
        // GitHub's own CommonMark + GFM parser (C). The only package; pinned on purpose.
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.9.0"),
    ],
    targets: [
        // What counts as frontmatter, for the two below.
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
        // AppKit + WebKit. A library so that tests and benchmarks drive the real app.
        .target(name: "AppCore", dependencies: ["Frontmatter", "MarkdownCore", "SourceHighlighting", "DocumentIO"],
                // Mermaid and Temml, which `Drawings` loads when a document needs them.
                resources: [.copy("Resources/Drawing")]),
        .executableTarget(name: "Sting", dependencies: ["AppCore"]),

        .target(name: "TestCorpus"),
        .executableTarget(name: "bench", dependencies: ["AppCore", "MarkdownCore", "SourceHighlighting", "TestCorpus"]),
        .testTarget(name: "CoreTests", dependencies: ["MarkdownCore", "SourceHighlighting", "DocumentIO", "TestCorpus"]),
        .testTarget(name: "AppTests", dependencies: ["AppCore", "MarkdownCore", "TestCorpus"]),
    ]
)
