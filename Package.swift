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
        // Foundation-only: the arguments of the `sting` command, and what it sends to the app.
        .target(name: "ToolRequest"),
        // The `sting` command. Named differently, because "sting" and "Sting" are the same file on most Macs.
        .executableTarget(name: "StingTool", dependencies: ["ToolRequest"]),
        // WebKit: shows, prints and exports a document. Knows nothing of the editor or the app's settings.
        .target(name: "PreviewCore", dependencies: ["MarkdownCore"],
                resources: [
                    // Mermaid and Temml, which `Drawings` loads when a document needs them.
                    .copy("Resources/Drawing"),
                    // Our own scripts and style sheets. They become part of the program, so launch reads no files for them.
                    .embedInCode("Resources/Web"),
                ]),
        // AppKit + WebKit. A library so that tests and benchmarks drive the real app.
        .target(name: "AppCore", dependencies: ["Frontmatter", "MarkdownCore", "SourceHighlighting", "DocumentIO", "SourceEditing", "PreviewCore", "ToolRequest"],
                exclude: ["Resources/Vim/VERSIONS.txt", "Resources/Vim/codemirror-vim-LICENSE.txt"],
                // The Vim engine, unchanged, and our half of what connects it. Embedded for the same reason as above.
                resources: [.embedInCode("Resources/Vim/vim.js"), .embedInCode("Resources/Vim/vim-adapter.js")]),
        .executableTarget(name: "Sting", dependencies: ["AppCore"]),

        .target(name: "TestCorpus"),
        .executableTarget(name: "bench", dependencies: ["AppCore", "PreviewCore", "MarkdownCore", "SourceHighlighting", "TestCorpus"]),
        .testTarget(name: "CoreTests", dependencies: ["MarkdownCore", "SourceHighlighting", "DocumentIO", "SourceEditing", "TestCorpus", "ToolRequest"]),
        .testTarget(name: "AppTests", dependencies: ["AppCore", "PreviewCore", "MarkdownCore", "SourceHighlighting", "SourceEditing", "TestCorpus", "ToolRequest"],
                // The Vim engine's own tests, unchanged, and what runs them. The tests read them where they are.
                exclude: ["Resources"]),
    ]
)
