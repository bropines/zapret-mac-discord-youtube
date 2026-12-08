import Foundation

/// One strategy's line from a strategy test: how many checks of each kind succeeded.
struct TestResultRow {
    let id: String
    let name: String
    let score: Int
    let total: Int
    let ping: Int
    let http: Int
    let tls12: Int
    let tls13: Int
    let hosts: Int

    /// Share of successful checks, 0…1. Used for sorting and for the bar in the table.
    var ratio: Double { total > 0 ? Double(score) / Double(total) : 0 }
}

/// One past run of the test.
struct TestRunRecord {
    let date: Date
    let bestID: String
    let bestName: String
    let bestScore: Int
    let maxScore: Int
    let tested: Int
    let cancelled: Bool
}

/// The machine-readable side of the strategy test, written by Payload/test-strategies.sh into the
/// service's state directory. `strategy-test.tsv` holds the last run, `strategy-test-history.tsv`
/// one line per run. Both are root-owned and world-readable; the app only reads them.
enum TestResults {
    static let resultsFile = "strategy-test.tsv"
    static let historyFile = "strategy-test-history.tsv"

    struct Run {
        let date: Date?
        let hosts: Int
        let maxScore: Int
        let tls13: Bool
        let cancelled: Bool
        /// True when a later run exists in the file but left no rows: it was stopped before any
        /// strategy finished. The window says so, otherwise the numbers look like the latest ones.
        let supersededByAborted: Bool
        /// The YouTube WS mode the run was made with. With wssize on, the response is segmented
        /// differently and the redirector.googlevideo.com check stops meaning anything — the
        /// Windows build warns about the same thing, so the window says it too.
        let youTubeWS: String
        /// Best first: most successful checks, then the better TLS result, then the name.
        let rows: [TestResultRow]
    }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static func date(_ text: String) -> Date? {
        formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// nil when no test has been run yet (or the file is unreadable or malformed).
    static func lastRun(in state: URL) -> Run? {
        guard let text = try? String(contentsOf: state.appendingPathComponent(resultsFile), encoding: .utf8) else {
            return nil
        }
        var date: Date?
        var hosts = 0, maxScore = 0
        var tls13 = false, cancelled = false
        var youTubeWS = ""
        var rows: [TestResultRow] = []
        var sawHeader = false
        // The newest run with rows in it, and whether anything came after it. A run stopped before
        // the first strategy finished writes a header and nothing else; showing that as "the last
        // run" would hide a perfectly good earlier one, which is what it used to do.
        var complete: (Date?, Int, Int, Bool, Bool, String, [TestResultRow])?
        var abortedAfterComplete = false
        func closeBlock() {
            guard sawHeader else { return }
            if rows.isEmpty {
                if complete != nil { abortedAfterComplete = true }
            } else {
                complete = (date, hosts, maxScore, tls13, cancelled, youTubeWS, rows)
                abortedAfterComplete = false
            }
        }
        for line in text.components(separatedBy: "\n") {
            let fields = line.components(separatedBy: "\t")
            if fields.first == "#run" {
                guard fields.count >= 6 else { continue }
                closeBlock()
                sawHeader = true
                rows.removeAll()
                date = Self.date(fields[1])
                hosts = Int(fields[2]) ?? 0
                maxScore = Int(fields[3]) ?? 0
                tls13 = fields[4] == "1"
                cancelled = fields[5] == "1"
                youTubeWS = fields.count > 6 ? fields[6] : ""
                continue
            }
            guard fields.count >= 9, !fields[0].isEmpty, !fields[0].hasPrefix("#") else { continue }
            guard let score = Int(fields[2]), let total = Int(fields[3]) else { continue }
            rows.append(TestResultRow(
                id: fields[0],
                name: fields[1].isEmpty ? fields[0] : fields[1],
                score: score,
                total: total,
                ping: Int(fields[4]) ?? 0,
                http: Int(fields[5]) ?? 0,
                tls12: Int(fields[6]) ?? 0,
                tls13: Int(fields[7]) ?? 0,
                hosts: Int(fields[8]) ?? 0
            ))
        }
        guard sawHeader else { return nil }
        closeBlock()
        if let complete {
            (date, hosts, maxScore, tls13, cancelled, youTubeWS, rows) = complete
        }
        rows.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let a = $0.tls12 + $0.tls13, b = $1.tls12 + $1.tls13
            if a != b { return a > b }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        return Run(date: date, hosts: hosts, maxScore: maxScore, tls13: tls13, cancelled: cancelled,
                   supersededByAborted: abortedAfterComplete, youTubeWS: youTubeWS, rows: rows)
    }

    /// Most recent run first.
    static func history(in state: URL) -> [TestRunRecord] {
        guard let text = try? String(contentsOf: state.appendingPathComponent(historyFile), encoding: .utf8) else {
            return []
        }
        var records: [TestRunRecord] = []
        for line in text.components(separatedBy: "\n") {
            let fields = line.components(separatedBy: "\t")
            guard fields.count >= 7, let when = Self.date(fields[0]) else { continue }
            records.append(TestRunRecord(
                date: when,
                bestID: fields[1],
                bestName: fields[2],
                bestScore: Int(fields[3]) ?? -1,
                maxScore: Int(fields[4]) ?? 0,
                tested: Int(fields[5]) ?? 0,
                cancelled: fields[6] == "1"
            ))
        }
        return records.reversed()
    }
}
