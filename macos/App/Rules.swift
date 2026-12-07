import Darwin
import Foundation

/// The three user-editable rule lists consumed by the strategies (`*-user.txt`).
enum RuleKind: Int, CaseIterable {
    case bypassDomain
    case excludeDomain
    case excludeNetwork

    var fileName: String {
        switch self {
        case .bypassDomain: return "list-general-user.txt"
        case .excludeDomain: return "list-exclude-user.txt"
        case .excludeNetwork: return "ipset-exclude-user.txt"
        }
    }

    var isNetwork: Bool { self == .excludeNetwork }

    /// Empty list files make the engine unhappy, so an empty list is stored as a single harmless placeholder.
    var placeholder: String { isNetwork ? "203.0.113.113/32" : "domain.example.abc" }

    var title: String {
        switch self {
        case .bypassDomain: return L("rules.kind.bypass")
        case .excludeDomain: return L("rules.kind.exclude")
        case .excludeNetwork: return L("rules.kind.network")
        }
    }

    var summary: String {
        switch self {
        case .bypassDomain: return L("rules.summary.bypass")
        case .excludeDomain: return L("rules.summary.exclude")
        case .excludeNetwork: return L("rules.summary.network")
        }
    }

    var inputPlaceholder: String {
        isNetwork ? L("rules.placeholder.network") : L("rules.placeholder.domain")
    }
}

enum RuleValidator {
    static let maxEntries = 5000

    static func normalize(_ raw: String, kind: RuleKind) -> String? {
        kind.isNetwork ? normalizeNetwork(raw) : normalizeDomain(raw)
    }

    /// Accepts a bare host or a pasted URL ("https://www.example.com/path?x"), returns a lowercase ASCII host.
    static func normalizeDomain(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, !s.hasPrefix("#") else { return nil }
        if let range = s.range(of: "://") { s = String(s[range.upperBound...]) }
        if let cut = s.firstIndex(where: { "/?#".contains($0) }) { s = String(s[..<cut]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        if let colon = s.lastIndex(of: ":"), s[s.index(after: colon)...].allSatisfy(\.isNumber) { s = String(s[..<colon]) }
        // Subdomains are matched automatically, so "*.example.com" is the same rule as "example.com".
        while s.hasPrefix("*.") { s.removeFirst(2) }
        while s.hasSuffix(".") { s.removeLast() }
        if !s.allSatisfy(\.isASCII) {
            guard let host = URL(string: "https://" + s)?.host, host.allSatisfy(\.isASCII) else { return nil }
            s = host.lowercased()
        }
        return isValidHostname(s) ? s : nil
    }

    static func isValidHostname(_ host: String) -> Bool {
        guard host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard (1...63).contains(label.utf8.count),
                  !label.hasPrefix("-"), !label.hasSuffix("-"),
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return false }
        }
        // A numeric last label would be an IP address, which belongs to the network list.
        return labels.last!.contains(where: \.isLetter)
    }

    /// IPv4/IPv6 address with an optional prefix length. Returns the canonical text form.
    static func normalizeNetwork(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty, !s.hasPrefix("#") else { return nil }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let address = String(parts[0])
        var v4 = in_addr()
        var v6 = in6_addr()
        let isV4 = inet_pton(AF_INET, address, &v4) == 1
        let isV6 = !isV4 && inet_pton(AF_INET6, address, &v6) == 1
        guard isV4 || isV6 else { return nil }
        var text = address
        if isV6 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)) != nil else { return nil }
            text = String(cString: buffer)
        }
        guard parts.count == 2 else { return text }
        // /0 would exclude (or select) the whole internet.
        guard let prefix = Int(parts[1]), prefix >= 1, prefix <= (isV4 ? 32 : 128) else { return nil }
        return "\(text)/\(prefix)"
    }

    /// Lenient check for lines that are already stored in a file (keeps `^exact.host` entries from upstream lists).
    static func isStoredEntryAcceptable(_ line: String, kind: RuleKind) -> Bool {
        if kind.isNetwork { return normalizeNetwork(line) != nil }
        return line.range(of: "^\\^?[A-Za-z0-9_*][A-Za-z0-9_.*-]*$", options: .regularExpression) != nil
    }
}

struct RuleSet: Equatable {
    var comments: [String] = []
    var entries: [String] = []
}

/// Reads and writes the user rule files inside `~/Library/Application Support/ZapretMac2/lists`.
/// The bypass list also carries a managed block with the domains of enabled app presets; it is invisible to
/// `load` and rewritten by every `save`.
final class RulesStore {
    static let presetBegin = "# >>> ZapretMac presets (managed automatically, change them in the Apps window) >>>"
    static let presetEnd = "# <<< ZapretMac presets <<<"

    let directory: URL
    /// Domains of enabled presets; only consulted for the bypass list.
    var presetDomains: () -> [String] = { [] }

    init(directory: URL) {
        self.directory = directory
    }

    func load(_ kind: RuleKind) -> RuleSet {
        var set = RuleSet()
        guard let text = try? String(contentsOf: directory.appendingPathComponent(kind.fileName), encoding: .utf8) else { return set }
        var seen = Set<String>()
        var inPresets = false
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed == Self.presetBegin { inPresets = true; continue }
            if trimmed == Self.presetEnd { inPresets = false; continue }
            if inPresets { continue }
            if trimmed.hasPrefix("#") {
                set.comments.append(trimmed)
                continue
            }
            guard trimmed.lowercased() != kind.placeholder,
                  RuleValidator.isStoredEntryAcceptable(trimmed, kind: kind),
                  seen.insert(trimmed.lowercased()).inserted else { continue }
            set.entries.append(trimmed)
        }
        return set
    }

    func save(_ set: RuleSet, kind: RuleKind) throws {
        var lines = set.comments + set.entries
        if kind == .bypassDomain {
            let own = Set(set.entries.map { $0.lowercased() })
            let presets = presetDomains().filter { !own.contains($0.lowercased()) }
            if !presets.isEmpty {
                lines += [Self.presetBegin] + presets + [Self.presetEnd]
            }
        }
        if !lines.contains(where: { !$0.hasPrefix("#") }) { lines.append(kind.placeholder) }
        let url = directory.appendingPathComponent(kind.fileName)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
    }
}

/// Keeps the default (non-user) lists in `lists/` in sync with the ones shipped in the app bundle.
enum BundledLists {
    static let managed = ["list-general.txt", "list-exclude.txt", "list-google.txt", "ipset-exclude.txt", "ipset-all.txt"]
    static let versionFile = "lists-version.txt"

    static func readVersion(_ url: URL) -> String? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Copies missing files; when the bundle carries a newer lists version, replaces the managed lists
    /// (the previous copy stays next to it as `*.bak`). Files named `*-user.txt` are never overwritten.
    /// Returns true when managed lists were refreshed.
    @discardableResult
    static func sync(defaults: URL, lists: URL) throws -> Bool {
        let fm = FileManager.default
        try fm.createDirectory(at: lists, withIntermediateDirectories: true)
        let hadLists = fm.fileExists(atPath: lists.appendingPathComponent("list-general.txt").path)
        let bundled = readVersion(defaults.appendingPathComponent(versionFile)) ?? "0"
        // Lists from before versioning count as version "0" and get refreshed once.
        let installed = readVersion(lists.appendingPathComponent(versionFile)) ?? (hadLists ? "0" : nil)
        let refresh = installed.map { bundled.compare($0, options: .numeric) == .orderedDescending } ?? false
        var refreshed = false
        for name in try fm.contentsOfDirectory(atPath: defaults.path) where name != versionFile && !name.hasPrefix(".") {
            let source = defaults.appendingPathComponent(name)
            let target = lists.appendingPathComponent(name)
            if !fm.fileExists(atPath: target.path) {
                try fm.copyItem(at: source, to: target)
            } else if refresh && managed.contains(name) {
                try replace(target, with: source)
                refreshed = true
            }
        }
        if installed == nil || refresh {
            try (bundled + "\n").write(to: lists.appendingPathComponent(versionFile), atomically: true, encoding: .utf8)
        }
        return refreshed
    }

    static func replace(_ target: URL, with source: URL) throws {
        let fm = FileManager.default
        let staging = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).new")
        try? fm.removeItem(at: staging)
        try fm.copyItem(at: source, to: staging)
        _ = try fm.replaceItemAt(target, withItemAt: staging, backupItemName: target.lastPathComponent + ".bak", options: .withoutDeletingBackupItem)
    }
}

enum ListsUpdateError: LocalizedError {
    case http(String, Int)
    case tooLarge(String)
    case invalid(String, String)
    case tooFew(String)
    case shrunk(String)

    var errorDescription: String? {
        switch self {
        case .http(let file, let status): return L("lists.error.http", file, status)
        case .tooLarge(let file): return L("lists.error.large", file)
        case .invalid(let file, let line): return L("lists.error.invalid", file, line)
        case .tooFew(let file): return L("lists.error.few", file)
        case .shrunk(let file): return L("lists.error.shrunk", file)
        }
    }
}

/// Downloads the current default lists from the upstream Windows project, validates every line and
/// installs them atomically. Nothing is written unless every file passes validation.
enum ListsUpdater {
    struct Item {
        let remote: String
        let local: String
        let isNetwork: Bool
        let maxBytes: Int
        let minEntries: Int
    }

    static let baseURL = URL(string: "https://raw.githubusercontent.com/Flowseal/zapret-discord-youtube/main/")!
    static let versionRemote = ".service/version.txt"
    static let items = [
        Item(remote: "lists/list-general.txt", local: "list-general.txt", isNetwork: false, maxBytes: 512_000, minEntries: 10),
        Item(remote: "lists/list-exclude.txt", local: "list-exclude.txt", isNetwork: false, maxBytes: 512_000, minEntries: 10),
        Item(remote: "lists/list-google.txt", local: "list-google.txt", isNetwork: false, maxBytes: 512_000, minEntries: 3),
        Item(remote: "lists/ipset-exclude.txt", local: "ipset-exclude.txt", isNetwork: true, maxBytes: 512_000, minEntries: 3),
        Item(remote: ".service/ipset-service.txt", local: "ipset-all.txt", isNetwork: true, maxBytes: 3_000_000, minEntries: 1000)
    ]

    /// Returns one summary line per file ("list-general.txt: +9 / −0").
    /// Blocking; call it off the main thread.
    static func update(into lists: URL) throws -> [String] {
        let session = URLSession(configuration: .ephemeral)
        var staged: [(item: Item, text: String, entries: Set<String>)] = []
        for item in items {
            let data = try download(item.remote, maxBytes: item.maxBytes, session: session)
            guard let raw = String(data: data, encoding: .utf8) else { throw ListsUpdateError.invalid(item.local, "UTF-8") }
            let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
            let entries = try validate(text, item: item)
            guard entries.count >= item.minEntries else { throw ListsUpdateError.tooFew(item.local) }
            let old = readEntries(lists.appendingPathComponent(item.local))
            if old.count > 100 && entries.count < old.count / 2 { throw ListsUpdateError.shrunk(item.local) }
            staged.append((item, text, entries))
        }
        var version: String?
        if let data = try? download(versionRemote, maxBytes: 64, session: session),
           let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           text.range(of: "^[0-9]+(\\.[0-9]+)*$", options: .regularExpression) != nil {
            version = text
        }
        var summary: [String] = []
        for entry in staged {
            let target = lists.appendingPathComponent(entry.item.local)
            let old = readEntries(target)
            let added = entry.entries.subtracting(old).count
            let removed = old.subtracting(entry.entries).count
            if added == 0 && removed == 0 {
                summary.append(L("lists.summary.same", entry.item.local))
                continue
            }
            try write(entry.text, to: target)
            summary.append(L("lists.summary.changed", entry.item.local, added, removed))
        }
        if let version {
            try (version + "\n").write(to: lists.appendingPathComponent(BundledLists.versionFile), atomically: true, encoding: .utf8)
        }
        return summary
    }

    private static func download(_ path: String, maxBytes: Int, session: URLSession) throws -> Data {
        var request = URLRequest(url: URL(string: path, relativeTo: baseURL)!, timeoutInterval: 25)
        request.setValue("zapret-mac", forHTTPHeaderField: "User-Agent")
        var payload: Data?
        var response: URLResponse?
        var failure: Error?
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, urlResponse, error in
            payload = data
            response = urlResponse
            failure = error
            done.signal()
        }.resume()
        done.wait()
        if let failure { throw failure }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let payload else { throw ListsUpdateError.http(path, status) }
        guard payload.count <= maxBytes else { throw ListsUpdateError.tooLarge(path) }
        return payload
    }

    /// Every non-empty line must be a comment or a valid entry; returns the set of entries.
    private static func validate(_ text: String, item: Item) throws -> Set<String> {
        var entries = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let kind: RuleKind = item.isNetwork ? .excludeNetwork : .bypassDomain
            guard RuleValidator.isStoredEntryAcceptable(trimmed, kind: kind) else {
                throw ListsUpdateError.invalid(item.local, String(trimmed.prefix(60)))
            }
            entries.insert(trimmed)
        }
        return entries
    }

    private static func readEntries(_ url: URL) -> Set<String> {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }

    private static func write(_ text: String, to target: URL) throws {
        let fm = FileManager.default
        let staging = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).new")
        try text.write(to: staging, atomically: false, encoding: .utf8)
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: staging, backupItemName: target.lastPathComponent + ".bak", options: .withoutDeletingBackupItem)
        } else {
            try fm.moveItem(at: staging, to: target)
        }
    }
}
