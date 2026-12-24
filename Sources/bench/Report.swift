import Foundation

func now() -> Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e6 }

/// Collects results in milliseconds and compares each with its budget.
@MainActor final class Report {
    struct Row: Codable {
        var name: String
        var median, p95, max: Double
        var samples: Int
        /// Upper limit for the 95th percentile. Nil when the number is only informative.
        var budget: Double?
        var passed: Bool { budget.map { p95 <= $0 } ?? true }
    }

    private(set) var rows: [Row] = []
    private(set) var notes: [String] = []
    var failed: Bool { rows.contains { !$0.passed } }

    func add(_ name: String, _ samples: [Double], budget: Double?) {
        let s = samples.sorted()
        guard !s.isEmpty else { return note("\(name): no samples") }
        let row = Row(name: name, median: s[s.count / 2], p95: s[min(s.count - 1, Int((Double(s.count) * 0.95).rounded(.up)) - 1)],
                      max: s.last!, samples: s.count, budget: budget)
        rows.append(row)
        let limit = budget.map { String(format: "%8.1f", $0) } ?? "       –"
        print("\(row.passed ? "  " : "✘ ")\(name.padding(toLength: 52, withPad: " ", startingAt: 0))" + String(format: "%9.2f %9.2f %9.2f", row.median, row.p95, row.max) + " \(limit)  n=\(row.samples)")
    }

    func note(_ s: String) { notes.append(s); print("  \(s)") }

    func measure(_ name: String, count: Int, budget: Double?, _ body: () -> Void) {
        body()
        add(name, (0..<count).map { _ in autoreleasepool { let t = now(); body(); return now() - t } }, budget: budget)
    }

    static func header() {
        print("  \("milliseconds".padding(toLength: 52, withPad: " ", startingAt: 0))   median       p95       max   budget")
    }

    func writeJSON(to path: String) throws {
        struct File: Codable { var date: Date; var system: String; var loadAverage: Double; var rows: [Row]; var notes: [String] }
        var load = [0.0]
        getloadavg(&load, 1)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(File(date: .now, system: ProcessInfo.processInfo.operatingSystemVersionString, loadAverage: load[0], rows: rows, notes: notes))
            .write(to: URL(filePath: path))
    }
}
