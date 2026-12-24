/// Deterministic Markdown for tests and benchmarks: the same input on every run and machine.
public struct Corpus {
    public struct Random: RandomNumberGenerator {
        private var state: UInt64
        public init(seed: UInt64) { state = seed == 0 ? 1 : seed }
        public mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
    }

    private var random: Random
    private let unicode: Bool
    private static let vocabulary = """
        the quick model returns a structured response with latency tokens context window prompt editor markdown \
        render preview scroll block parser native swift layout engine performance measure result value function \
        system user data stream buffer
        """.split(separator: " ").map(String.init)

    /// A realistic mix of headings, prose, lists, code, tables, quotes, links and footnotes.
    public static func mixed(bytes: Int, unicode: Bool = false, seed: UInt64 = 88_172_645_463_325_252) -> String {
        var c = Corpus(random: Random(seed: seed), unicode: unicode)
        var out = "---\ntitle: Benchmark\ntags: [a, b]\n---\n\n"
        out.reserveCapacity(bytes + 4096)
        var section = 0
        while out.utf8.count < bytes { section += 1; out += c.block(section) }
        return out
    }

    public static func fence(bytes: Int) -> String {
        "# Code\n\n```swift\n" + String(repeating: "let value = compute(1)\n", count: bytes / 23) + "```\n"
    }

    public static func table(bytes: Int) -> String {
        "| a | b | c |\n|---|---|---|\n" + String(repeating: "| hello | world | again and again |\n", count: bytes / 36)
    }

    private mutating func pick(_ n: Int) -> Int { Int(random.next() % UInt64(n)) }
    private mutating func word() -> String { Self.vocabulary[pick(Self.vocabulary.count)] }

    private mutating func words(_ n: Int) -> String {
        var out: [String] = []
        for _ in 0..<n {
            let w = word()
            switch pick(30) {
            case 0: out.append("**\(w) \(word())**")
            case 1: out.append("*\(w)*")
            case 2: out.append("`\(w)()`")
            case 3: out.append("[\(w)](https://example.com/\(w))")
            case 4: out.append(unicode ? "café 日本語 😀" : w)
            case 5: out.append(pick(3) == 0 ? "~~\(w)~~" : w)
            default: out.append(w)
            }
        }
        return out.joined(separator: " ")
    }

    private mutating func block(_ n: Int) -> String {
        switch pick(12) {
        case 0:
            return String(repeating: "#", count: 1 + pick(4)) + " " + words(5) + "\n\n"
        case 1, 2:
            return (0..<3 + pick(5)).map { _ in "- " + words(6 + pick(10)) + "\n" }.joined() + "\n"
        case 3:
            return "```swift\n" + (0..<4 + pick(12)).map { "    let value\($0) = compute(\(pick(999)), \"\(word())\")\n" }.joined() + "```\n\n"
        case 4:
            return "| a | b | c |\n|---|:-:|--:|\n" + (0..<2 + pick(5)).map { _ in "| \(words(2)) | \(words(2)) | \(word()) |\n" }.joined() + "\n"
        case 5:
            return "> " + words(15) + "\n\n"
        case 6:
            return (1...3).map { "\($0). " + words(8) + "\n" }.joined() + "\n"
        case 7:
            return "- [ ] " + words(5) + "\n- [x] " + words(5) + "\n\n"
        case 8 where pick(4) == 0:
            return "See this[^\(n)].\n\n[^\(n)]: " + words(10) + "\n\n"
        default:
            return words(30 + pick(90)) + "\n\n"
        }
    }
}
