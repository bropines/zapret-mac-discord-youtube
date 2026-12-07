import Foundation

/// A named set of domains for one service or app, shipped in `presets.json`.
struct AppPreset: Decodable {
    let id: String
    let name: String
    let bundleIds: [String]
    let domains: [String]
    let note: [String: String]

    var localizedNote: String {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        return note[language] ?? note["en"] ?? ""
    }
}

/// Which presets are switched on is kept in `presets-enabled` (one id per line). The domains of enabled
/// presets are written into a managed block of `list-general-user.txt` by `RulesStore`.
final class PresetStore {
    let catalog: [AppPreset]
    private let stateFile: URL

    init(catalogURL: URL, stateFile: URL) {
        self.stateFile = stateFile
        let decoded = (try? Data(contentsOf: catalogURL)).flatMap { try? JSONDecoder().decode([AppPreset].self, from: $0) } ?? []
        // Only well-formed ids and domains ever reach a list file read by the root service.
        self.catalog = decoded.filter { $0.id.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil }
    }

    func enabledIDs() -> Set<String> {
        guard let text = try? String(contentsOf: stateFile, encoding: .utf8) else { return [] }
        let known = Set(catalog.map(\.id))
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { known.contains($0) })
    }

    func save(_ ids: Set<String>) throws {
        let known = Set(catalog.map(\.id))
        let text = ids.filter { known.contains($0) }.sorted().joined(separator: "\n") + "\n"
        try text.write(to: stateFile, atomically: true, encoding: .utf8)
    }

    func domains(for preset: AppPreset) -> [String] {
        var seen = Set<String>()
        return preset.domains.compactMap { RuleValidator.normalizeDomain($0) }.filter { seen.insert($0).inserted }
    }

    /// Domains of all enabled presets, in catalog order, without duplicates.
    func enabledDomains() -> [String] {
        let enabled = enabledIDs()
        var seen = Set<String>()
        return catalog.filter { enabled.contains($0.id) }.flatMap { domains(for: $0) }.filter { seen.insert($0).inserted }
    }
}
