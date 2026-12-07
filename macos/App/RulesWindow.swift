import AppKit
import UniformTypeIdentifiers

private final class RulesTableView: NSTableView {
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Backspace (51) or forward delete (117)
        if event.keyCode == 51 || event.keyCode == 117 {
            onDelete?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// "Мои правила": edit the three user lists, then save & apply them behind a single confirmation.
final class RulesWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    /// Called with the lists that changed; the owner confirms, writes, applies and reports back through `done`
    /// (a status message on success, nil when the user cancelled or saving failed).
    var onSave: (([RuleKind: RuleSet], @escaping (String?) -> Void) -> Void)?
    var onClose: (() -> Void)?

    private let store: RulesStore
    private var sets: [RuleKind: RuleSet] = [:]
    private var baseline: [RuleKind: RuleSet] = [:]
    private var kind: RuleKind = .bypassDomain
    private var saving = false

    private let segmented = NSSegmentedControl()
    private let summaryLabel = NSTextField(wrappingLabelWithString: "")
    private let table = RulesTableView()
    private let input = NSTextField()
    private let addButton = NSButton()
    private let removeButton = NSButton()
    private let importButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")
    private let saveButton = NSButton()
    private let closeButton = NSButton()

    init(store: RulesStore) {
        self.store = store
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("rules.title")
        window.minSize = NSSize(width: 480, height: 380)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        loadFromDisk()
        buildContent()
        selectKind(.bypassDomain)
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private func loadFromDisk() {
        for kind in RuleKind.allCases {
            let set = store.load(kind)
            sets[kind] = set
            baseline[kind] = set
        }
    }

    /// Re-reads the files after they were changed elsewhere; never throws away unsaved edits.
    func reload() {
        guard !isDirty, !saving else { return }
        loadFromDisk()
        table.reloadData()
        refreshControls()
    }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        for (index, kind) in RuleKind.allCases.enumerated() {
            segmented.segmentCount = RuleKind.allCases.count
            segmented.setLabel(kind.title, forSegment: index)
        }
        segmented.segmentStyle = .rounded
        segmented.trackingMode = .selectOne
        segmented.target = self
        segmented.action = #selector(kindChanged)

        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.maximumNumberOfLines = 3

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("rule"))
        column.title = L("rules.column")
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.onDelete = { [weak self] in self?.removeSelected() }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        input.delegate = self
        input.target = self
        input.action = #selector(addRule)
        input.setContentHuggingPriority(.defaultLow, for: .horizontal)

        addButton.title = L("rules.add")
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addRule)

        removeButton.title = L("rules.remove")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeSelected)

        importButton.title = L("rules.import")
        importButton.bezelStyle = .rounded
        importButton.target = self
        importButton.action = #selector(importFile)

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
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

        let addRow = NSStackView(views: [input, addButton])
        addRow.spacing = 8
        let toolRow = NSStackView(views: [removeButton, importButton, NSView()])
        toolRow.spacing = 8
        let bottomRow = NSStackView(views: [statusLabel, closeButton, saveButton])
        bottomRow.spacing = 8

        let stack = NSStackView(views: [segmented, summaryLabel, scroll, addRow, toolRow, bottomRow])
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
            segmented.widthAnchor.constraint(equalTo: stack.widthAnchor),
            summaryLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
            addRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            toolRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            bottomRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    // MARK: - State

    private var isDirty: Bool {
        RuleKind.allCases.contains { sets[$0]?.entries != baseline[$0]?.entries }
    }

    private func selectKind(_ newKind: RuleKind) {
        kind = newKind
        segmented.selectedSegment = newKind.rawValue
        summaryLabel.stringValue = newKind.summary
        input.placeholderString = newKind.inputPlaceholder
        table.reloadData()
        refreshControls()
    }

    private func refreshControls() {
        let count = sets[kind]?.entries.count ?? 0
        removeButton.isEnabled = !table.selectedRowIndexes.isEmpty && !saving
        addButton.isEnabled = !saving
        importButton.isEnabled = !saving
        input.isEnabled = !saving
        saveButton.isEnabled = isDirty && !saving
        if !statusLabel.stringValue.isEmpty { return }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = isDirty ? L("rules.status.dirty", count) : L("rules.status.count", count)
    }

    private func setStatus(_ text: String, error: Bool = false) {
        statusLabel.stringValue = text
        statusLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    private func clearStatus() {
        statusLabel.stringValue = ""
        refreshControls()
    }

    // MARK: - Actions

    @objc private func kindChanged() {
        guard let newKind = RuleKind(rawValue: segmented.selectedSegment) else { return }
        statusLabel.stringValue = ""
        selectKind(newKind)
    }

    @objc private func addRule() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let value = RuleValidator.normalize(text, kind: kind) else {
            setStatus(L("rules.status.invalid", String(text.prefix(40))), error: true)
            return
        }
        var set = sets[kind] ?? RuleSet()
        if let existing = set.entries.firstIndex(where: { $0.lowercased() == value }) {
            table.selectRowIndexes(IndexSet(integer: existing), byExtendingSelection: false)
            table.scrollRowToVisible(existing)
            setStatus(L("rules.status.duplicate", value))
            return
        }
        guard set.entries.count < RuleValidator.maxEntries else {
            setStatus(L("rules.status.limit", RuleValidator.maxEntries), error: true)
            return
        }
        set.entries.append(value)
        sets[kind] = set
        input.stringValue = ""
        table.reloadData()
        table.scrollRowToVisible(set.entries.count - 1)
        clearStatus()
    }

    @objc private func removeSelected() {
        guard !saving, var set = sets[kind] else { return }
        let rows = table.selectedRowIndexes
        guard !rows.isEmpty else { return }
        for row in rows.reversed() where row < set.entries.count {
            set.entries.remove(at: row)
        }
        sets[kind] = set
        table.reloadData()
        clearStatus()
    }

    @objc private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.allowsMultipleSelection = false
        panel.message = L("rules.import.message")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            setStatus(L("rules.import.unreadable"), error: true)
            return
        }
        var set = sets[kind] ?? RuleSet()
        var known = Set(set.entries.map { $0.lowercased() })
        var added = 0
        var skipped = 0
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let value = RuleValidator.normalize(trimmed, kind: kind) else {
                skipped += 1
                continue
            }
            guard set.entries.count < RuleValidator.maxEntries else {
                skipped += 1
                continue
            }
            if known.insert(value).inserted {
                set.entries.append(value)
                added += 1
            }
        }
        sets[kind] = set
        table.reloadData()
        setStatus(L("rules.import.result", added, skipped))
        refreshControls()
    }

    @objc private func save() {
        guard isDirty, !saving else { return }
        var changed: [RuleKind: RuleSet] = [:]
        for kind in RuleKind.allCases where sets[kind]?.entries != baseline[kind]?.entries {
            changed[kind] = sets[kind]
        }
        saving = true
        setStatus(L("rules.status.saving"))
        refreshControls()
        onSave?(changed) { [weak self] message in
            guard let self else { return }
            self.saving = false
            if let message {
                self.baseline = self.sets
                self.setStatus(message)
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
        sets[kind]?.entries.count ?? 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let entries = sets[kind]?.entries, row < entries.count else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("ruleCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView) ?? {
            let view = NSTableCellView()
            view.identifier = identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            view.addSubview(label)
            view.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            return view
        }()
        cell.textField?.stringValue = entries[row]
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshControls()
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard isDirty, !saving else { return true }
        let alert = NSAlert()
        alert.messageText = L("rules.unsaved.title")
        alert.informativeText = L("rules.unsaved.text")
        alert.addButton(withTitle: L("rules.save"))
        alert.addButton(withTitle: L("rules.unsaved.discard"))
        alert.addButton(withTitle: L("rules.unsaved.cancel"))
        alert.beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.save()
            case .alertSecondButtonReturn:
                self.loadFromDisk()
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
