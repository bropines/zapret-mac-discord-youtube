import Foundation

/// A user-defined engine parameter set. Stored as `strategies/user-<slug>.conf` in the user's data folder;
/// the root service re-validates the file against an allowlist before it ever reaches the engine.
struct UserStrategy: Equatable {
    /// "user-<slug>"; empty for a strategy that has not been saved yet.
    var id: String
    var name: String
    /// engine options, one per line, without the "# name:" header.
    var body: String
}

final class StrategyStore {
    static let maxBytes = 65536
    static let maxNameLength = 60

    let directory: URL
    private let fileManager = FileManager.default

    init(directory: URL) {
        self.directory = directory
    }

    static func isValidID(_ id: String) -> Bool {
        id.count <= 40 && id.range(of: "^user-[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    static func cleanName(_ raw: String) -> String {
        let singleLine = raw.components(separatedBy: .newlines).first ?? ""
        let printable = singleLine.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(printable)).trimmingCharacters(in: .whitespaces).prefix(maxNameLength).description
    }

    /// "Мой тест 2" -> "moi-test-2"
    static func slug(from name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false) ?? name
        var out = ""
        var pendingDash = false
        for ch in latin.lowercased() {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                if pendingDash && !out.isEmpty { out.append("-") }
                pendingDash = false
                out.append(ch)
            } else {
                pendingDash = true
            }
        }
        let trimmed = String(out.prefix(30)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "strategy" : trimmed
    }

    private func url(for id: String) -> URL {
        directory.appendingPathComponent(id + ".conf")
    }

    func list() -> [UserStrategy] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.compactMap { file -> UserStrategy? in
            guard file.hasSuffix(".conf") else { return nil }
            return load(id: String(file.dropLast(5)))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func load(id: String) -> UserStrategy? {
        guard Self.isValidID(id),
              let values = try? url(for: id).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let text = try? String(contentsOf: url(for: id), encoding: .utf8) else { return nil }
        var name = id
        var lines = text.components(separatedBy: "\n")
        if let first = lines.first, first.hasPrefix("# name:") {
            let value = Self.cleanName(String(first.dropFirst(7)))
            if !value.isEmpty { name = value }
            lines.removeFirst()
        }
        return UserStrategy(id: id, name: name, body: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Assigns an id to a new strategy; the id never changes afterwards (renaming only rewrites the header).
    func save(_ strategy: UserStrategy) throws -> UserStrategy {
        var saved = strategy
        saved.name = Self.cleanName(strategy.name)
        if saved.name.isEmpty { saved.name = "strategy" }
        if saved.id.isEmpty {
            let taken = Set(list().map(\.id))
            let base = "user-" + Self.slug(from: saved.name)
            var candidate = base
            var counter = 2
            while taken.contains(candidate) {
                candidate = "\(base)-\(counter)"
                counter += 1
            }
            saved.id = candidate
        }
        guard Self.isValidID(saved.id) else { throw CocoaError(.fileWriteInvalidFileName) }
        let content = "# name: \(saved.name)\n" + saved.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        guard content.utf8.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = url(for: saved.id)
        try content.write(to: target, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        return saved
    }

    func delete(id: String) throws {
        guard Self.isValidID(id) else { return }
        try fileManager.removeItem(at: url(for: id))
    }
}
