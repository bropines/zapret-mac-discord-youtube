import Foundation

struct StrategyIssue: CustomStringConvertible {
    let line: Int
    let message: String

    var description: String {
        line > 0 ? L("strategies.issue.line", line, message) : message
    }
}

/// Live validation for the strategy editor. It follows the format documented at the top of
/// `strategy-options.tsv`, the same table the root service enforces. Only the root-side filter is
/// authoritative; this tells the user early what would be rejected.
final class StrategyValidator {
    private struct Row {
        let kind: String
        let arg: String
        let regex: NSRegularExpression?
    }

    static let maxLines = 200
    static let maxLineLength = 400
    private static let forbiddenValueCharacters = Set("$`;&|<>(){}[]\\'*?\"")

    private var table: [String: [Row]] = [:]
    private let binDirectory: URL
    private let luaDirectory: URL
    private let nameRegex = try! NSRegularExpression(pattern: "^--[a-z0-9][a-z0-9-]*\\z")
    private let binRegex = try! NSRegularExpression(pattern: "^\"@BASE@/bin/([A-Za-z0-9_][A-Za-z0-9_.-]*)\"\\z")
    private let listRegex = try! NSRegularExpression(pattern: "^\"@LISTS@/([A-Za-z0-9_][A-Za-z0-9_.-]*)\"\\z")
    // --lua-init=@"<file>": the "read from file" @ is outside the quotes
    private let luaRegex = try! NSRegularExpression(pattern: "^@\"@LUA@/([A-Za-z0-9_][A-Za-z0-9_.-]*)\"\\z")

    init(optionsFile: URL, binDirectory: URL, luaDirectory: URL) {
        self.binDirectory = binDirectory
        self.luaDirectory = luaDirectory
        guard let text = try? String(contentsOf: optionsFile, encoding: .utf8) else { return }
        for raw in text.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let fields = raw.components(separatedBy: "\t")
            guard fields.count == 3, fields[0].hasPrefix("--") else { continue }
            var regex: NSRegularExpression?
            if ["optvalue", "value", "domains"].contains(fields[1]) {
                // \z, not $: ICU's $ also matches before a trailing line terminator.
                regex = try? NSRegularExpression(pattern: "^(?:" + fields[2] + ")\\z")
                if regex == nil { continue }
            }
            table[fields[0], default: []].append(Row(kind: fields[1], arg: fields[2], regex: regex))
        }
    }

    var isLoaded: Bool { !table.isEmpty }

    func validate(_ text: String) -> [StrategyIssue] {
        guard isLoaded else {
            return [StrategyIssue(line: 0, message: L("strategies.issue.norules"))]
        }
        var issues: [StrategyIssue] = []
        if text.utf8.count > StrategyStore.maxBytes {
            issues.append(StrategyIssue(line: 0, message: L("strategies.issue.size")))
        }
        if text.utf8.contains(0) {
            issues.append(StrategyIssue(line: 0, message: L("strategies.issue.nul")))
        }
        var body = text
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        let bins = availableBinNames()
        let luas = availableLuaNames()
        var entries = 0
        var hasDesync = false
        // components(separatedBy:) splits CRLF too; Character-based split would treat "\r\n" as one character.
        for (index, raw) in body.components(separatedBy: "\n").enumerated() {
            let number = index + 1
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            if line.isEmpty || line.hasPrefix("#") { continue }
            entries += 1
            if entries > Self.maxLines {
                issues.append(StrategyIssue(line: number, message: L("strategies.issue.toomany", Self.maxLines)))
                break
            }
            if let message = problem(in: line, bins: bins, luas: luas) {
                issues.append(StrategyIssue(line: number, message: message))
            }
            if line.hasPrefix("--lua-desync=") { hasDesync = true }
        }
        if !hasDesync && issues.isEmpty {
            issues.append(StrategyIssue(line: 0, message: L("strategies.issue.nodesync")))
        }
        return issues
    }

    /// Single-line check used by tests and by `validate`; nil means the line is acceptable.
    func lineProblem(_ line: String) -> String? {
        problem(in: line, bins: availableBinNames(), luas: availableLuaNames())
    }

    private func availableBinNames() -> Set<String> { regularFileNames(in: binDirectory) }
    private func availableLuaNames() -> Set<String> { regularFileNames(in: luaDirectory) }

    private func regularFileNames(in directory: URL) -> Set<String> {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return Set(names.filter { name in
            let url = directory.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
        })
    }

    private func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    private func capture(_ regex: NSRegularExpression, _ text: String) -> String? {
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Returns a localized explanation, or nil when the (already trimmed, non-comment) line is acceptable.
    private func problem(in line: String, bins: Set<String>, luas: Set<String>) -> String? {
        if line.utf8.count > Self.maxLineLength { return L("strategies.issue.long") }
        if line.utf8.contains(where: { $0 < 0x21 || $0 > 0x7E }) { return L("strategies.issue.chars") }
        let name: String
        let raw: String
        let hasValue: Bool
        if let eq = line.firstIndex(of: "=") {
            name = String(line[..<eq])
            raw = String(line[line.index(after: eq)...])
            hasValue = true
        } else {
            name = line
            raw = ""
            hasValue = false
        }
        guard matches(nameRegex, name) else { return L("strategies.issue.notoption") }
        guard let rows = table[name] else { return L("strategies.issue.unknown", name) }
        var value = raw
        if value.count >= 3, value.hasPrefix("@\""), value.hasSuffix("\"") {
            value = String(value.dropFirst(2).dropLast())
        } else if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        if hasValue && (value.contains("..") || value.contains(where: { Self.forbiddenValueCharacters.contains($0) })) {
            return L("strategies.issue.forbidden", name)
        }
        for row in rows {
            switch row.kind {
            case "flag":
                if !hasValue { return nil }
            case "optvalue":
                if !hasValue { return nil }
                if !value.isEmpty, let regex = row.regex, matches(regex, value) { return nil }
            case "value":
                if hasValue, !value.isEmpty, let regex = row.regex, matches(regex, value) { return nil }
            case "bin":
                if hasValue, let file = capture(binRegex, raw) {
                    if bins.contains(file) { return nil }
                    return L("strategies.issue.nofile", file)
                }
            case "lua":
                if hasValue, let file = capture(luaRegex, raw) {
                    if luas.contains(file) { return nil }
                    return L("strategies.issue.nofile", file)
                }
            case "list":
                if hasValue {
                    let allowed = row.arg.components(separatedBy: "|")
                    if raw == "\"@IPSET@\"" {
                        if allowed.contains("@IPSET@") { return nil }
                    } else if let file = capture(listRegex, raw), allowed.contains(file) {
                        return nil
                    }
                }
            case "domains":
                if hasValue, !value.isEmpty, let regex = row.regex {
                    let parts = value.components(separatedBy: ",")
                    if !parts.contains(where: { $0.isEmpty || !matches(regex, $0) }) { return nil }
                }
            default:
                break
            }
        }
        if let kind = rows.first?.kind, kind == "flag" { return L("strategies.issue.novalue", name) }
        if !hasValue { return L("strategies.issue.needvalue", name) }
        return L("strategies.issue.badvalue", name)
    }
}
