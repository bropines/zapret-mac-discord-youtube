import AppKit

/// "Приложения": switch ready-made domain sets for popular services on or off.
final class PresetsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Called with the ids to enable; the owner confirms, writes and applies, then reports a status message
    /// (nil when the user cancelled or saving failed).
    var onSave: ((Set<String>, @escaping (String?) -> Void) -> Void)?
    var onClose: (() -> Void)?

    private let store: PresetStore
    private var presets: [AppPreset]
    private var selected: Set<String>
    private var baseline: Set<String>
    private var saving = false

    private let table = NSTableView()
    private let infoLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton()
    private let closeButton = NSButton()

    init(store: PresetStore) {
        self.store = store
        let enabled = store.enabledIDs()
        self.selected = enabled
        self.baseline = enabled
        self.presets = Self.sorted(store.catalog)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("presets.title")
        window.minSize = NSSize(width: 520, height: 360)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Installed apps come first, then the rest alphabetically.
    private static func sorted(_ catalog: [AppPreset]) -> [AppPreset] {
        catalog.sorted {
            let a = installedURL(for: $0) != nil, b = installedURL(for: $1) != nil
            if a != b { return a }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func installedURL(for preset: AppPreset) -> URL? {
        for id in preset.bundleIds {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        return nil
    }

    private var isDirty: Bool { selected != baseline }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        infoLabel.stringValue = L("presets.info")
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        infoLabel.maximumNumberOfLines = 3

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("preset"))
        column.title = L("presets.column")
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 52
        table.selectionHighlightStyle = .none
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        saveButton.title = L("rules.save")
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.target = self
        saveButton.action = #selector(save)
        closeButton.title = L("rules.close")
        closeButton.bezelStyle = .rounded
        closeButton.target = self
        closeButton.action = #selector(closeWindow)
        let buttons = NSStackView(views: [statusLabel, closeButton, saveButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [infoLabel, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            infoLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        refreshControls()
    }

    private func refreshControls() {
        saveButton.isEnabled = isDirty && !saving
        table.isEnabled = !saving
        if saving { return }
        if statusLabel.stringValue.isEmpty || isDirty {
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = isDirty ? L("rules.status.dirty", selected.count) : L("presets.status.count", selected.count)
        }
    }

    // MARK: - Actions

    @objc private func toggle(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < presets.count else { return }
        let id = presets[sender.tag].id
        if sender.state == .on { selected.insert(id) } else { selected.remove(id) }
        statusLabel.stringValue = ""
        refreshControls()
    }

    @objc private func save() {
        guard isDirty, !saving else { return }
        saving = true
        statusLabel.stringValue = L("rules.status.saving")
        refreshControls()
        onSave?(selected) { [weak self] message in
            guard let self else { return }
            self.saving = false
            if let message {
                self.baseline = self.selected
                self.statusLabel.stringValue = message
            } else {
                self.statusLabel.stringValue = ""
            }
            self.refreshControls()
        }
    }

    @objc private func closeWindow() {
        window?.performClose(nil)
    }

    // MARK: - NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int {
        presets.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < presets.count else { return nil }
        let preset = presets[row]
        let view = NSTableCellView()

        let check = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggle(_:)))
        check.tag = row
        check.state = selected.contains(preset.id) ? .on : .off
        check.setAccessibilityLabel(preset.name)

        let icon = NSImageView()
        if let url = Self.installedURL(for: preset) {
            icon.image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            icon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
            icon.contentTintColor = .secondaryLabelColor
        }
        icon.imageScaling = .scaleProportionallyUpOrDown

        let name = NSTextField(labelWithString: preset.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let count = store.domains(for: preset).count
        let note = NSTextField(labelWithString: preset.localizedNote)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        let domains = NSTextField(labelWithString: L("presets.domains", count))
        domains.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        domains.textColor = .tertiaryLabelColor
        domains.setContentHuggingPriority(.required, for: .horizontal)

        let texts = NSStackView(views: [name, note])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        let line = NSStackView(views: [check, icon, texts, domains])
        line.spacing = 10
        line.alignment = .centerY
        line.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(line)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            line.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32)
        ])
        view.toolTip = store.domains(for: preset).joined(separator: "\n")
        return view
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isDirty, !saving else { return true }
        let alert = NSAlert()
        alert.messageText = L("rules.unsaved.title")
        alert.informativeText = L("presets.unsaved.text")
        alert.addButton(withTitle: L("rules.save"))
        alert.addButton(withTitle: L("rules.unsaved.discard"))
        alert.addButton(withTitle: L("rules.unsaved.cancel"))
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.save()
            case .alertSecondButtonReturn:
                self.selected = self.baseline
                sender.close()
            default:
                break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
