import AppKit

/// "Мои стратегии": create and edit custom engine parameter sets.
final class StrategiesWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSTextFieldDelegate {
    /// Saves a strategy (after the owner's confirmation). `done` gets the stored strategy and a status
    /// message, or nil when the user cancelled or saving failed.
    var onSave: ((UserStrategy, Bool, @escaping (UserStrategy?, String?) -> Void) -> Void)?
    var onDelete: ((String, @escaping (Bool) -> Void) -> Void)?
    var onClose: (() -> Void)?

    private let store: StrategyStore
    private let validator: StrategyValidator
    private let shipped: [Strategy]
    private let payload: URL
    private var strategies: [UserStrategy] = []
    private var current: UserStrategy?
    private var loading = false
    private var dirty = false
    private var saving = false

    private let table = NSTableView()
    private let nameField = NSTextField()
    private let editor = NSTextView.scrollableTextView()
    private let templateButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let statusLabel = NSTextField(labelWithString: "")
    private let issuesLabel = NSTextField(wrappingLabelWithString: "")
    private let addButton = NSButton()
    private let removeButton = NSButton()
    private let checkButton = NSButton()
    private let saveButton = NSButton()
    private let useButton = NSButton()

    private var textView: NSTextView { editor.documentView as! NSTextView }

    init(store: StrategyStore, validator: StrategyValidator, shipped: [Strategy], payload: URL) {
        self.store = store
        self.validator = validator
        self.shipped = shipped
        self.payload = payload
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("strategies.title")
        window.minSize = NSSize(width: 640, height: 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        reload()
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Re-reads the strategies from disk and selects `id` (or keeps the current selection).
    func reload(select id: String? = nil) {
        strategies = store.list()
        table.reloadData()
        let target = id ?? current?.id
        if let target, let row = strategies.firstIndex(where: { $0.id == target }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if !strategies.isEmpty && current == nil {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        } else if strategies.isEmpty {
            show(nil)
        }
        refreshControls()
    }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("strategy"))
        column.title = L("strategies.column")
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder

        addButton.title = L("strategies.new")
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(newStrategy)
        removeButton.title = L("strategies.delete")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(deleteStrategy)
        let listButtons = NSStackView(views: [addButton, removeButton])
        listButtons.spacing = 8

        let left = NSStackView(views: [listScroll, listButtons])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 8

        nameField.placeholderString = L("strategies.name.placeholder")
        nameField.delegate = self
        templateButton.addItem(withTitle: L("strategies.template"))
        for strategy in shipped {
            templateButton.addItem(withTitle: strategy.name)
            templateButton.lastItem?.representedObject = strategy.id
        }
        templateButton.target = self
        templateButton.action = #selector(templateChosen)
        let nameRow = NSStackView(views: [nameField, templateButton])
        nameRow.spacing = 8

        let text = textView
        text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        text.isRichText = false
        text.allowsUndo = true
        // Smart quotes/dashes would silently turn `"` and `--` into characters the engine cannot parse.
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.delegate = self
        editor.borderType = .bezelBorder

        issuesLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        issuesLabel.maximumNumberOfLines = 4
        issuesLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        checkButton.title = L("strategies.check")
        checkButton.bezelStyle = .rounded
        checkButton.target = self
        checkButton.action = #selector(check)
        saveButton.title = L("strategies.save")
        saveButton.bezelStyle = .rounded
        saveButton.target = self
        saveButton.action = #selector(saveOnly)
        useButton.title = L("strategies.use")
        useButton.bezelStyle = .rounded
        useButton.keyEquivalent = "\r"
        useButton.target = self
        useButton.action = #selector(saveAndUse)
        let buttons = NSStackView(views: [statusLabel, checkButton, saveButton, useButton])
        buttons.spacing = 8

        let right = NSStackView(views: [nameRow, editor, issuesLabel, buttons])
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 8

        let root = NSStackView(views: [left, right])
        root.orientation = .horizontal
        root.alignment = .top
        root.spacing = 12
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            left.widthAnchor.constraint(equalToConstant: 200),
            left.heightAnchor.constraint(equalTo: root.heightAnchor),
            listScroll.widthAnchor.constraint(equalTo: left.widthAnchor),
            right.heightAnchor.constraint(equalTo: root.heightAnchor),
            nameRow.widthAnchor.constraint(equalTo: right.widthAnchor),
            editor.widthAnchor.constraint(equalTo: right.widthAnchor),
            editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            issuesLabel.widthAnchor.constraint(equalTo: right.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: right.widthAnchor)
        ])
    }

    // MARK: - State

    private func show(_ strategy: UserStrategy?) {
        loading = true
        current = strategy
        nameField.stringValue = strategy?.name ?? ""
        textView.string = strategy?.body ?? ""
        loading = false
        dirty = false
        statusLabel.stringValue = ""
        runCheck()
        refreshControls()
    }

    private func refreshControls() {
        let hasStrategy = current != nil
        nameField.isEnabled = hasStrategy && !saving
        textView.isEditable = hasStrategy && !saving
        templateButton.isEnabled = hasStrategy && !saving
        checkButton.isEnabled = hasStrategy
        saveButton.isEnabled = hasStrategy && dirty && !saving
        useButton.isEnabled = hasStrategy && !saving
        removeButton.isEnabled = current.map { !$0.id.isEmpty } ?? false && !saving
        addButton.isEnabled = !saving
    }

    private func currentDraft() -> UserStrategy {
        UserStrategy(id: current?.id ?? "", name: nameField.stringValue, body: textView.string)
    }

    private func markDirty() {
        guard !loading else { return }
        dirty = true
        statusLabel.stringValue = L("strategies.status.dirty")
        refreshControls()
    }

    @discardableResult
    private func runCheck() -> Bool {
        if textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issuesLabel.stringValue = L("strategies.issues.empty")
            issuesLabel.textColor = .secondaryLabelColor
            return false
        }
        let issues = validator.validate(textView.string)
        if issues.isEmpty {
            issuesLabel.stringValue = L("strategies.issues.ok")
            issuesLabel.textColor = .systemGreen
            return true
        }
        let shown = issues.prefix(3).map { "• " + $0.description }.joined(separator: "\n")
        let more = issues.count > 3 ? "\n" + L("strategies.issues.more", issues.count - 3) : ""
        issuesLabel.stringValue = shown + more
        issuesLabel.textColor = .systemRed
        return false
    }

    /// Runs `proceed` right away, or after the user decides what to do with unsaved edits.
    private func resolveUnsaved(then proceed: @escaping () -> Void) {
        guard dirty, let window else {
            proceed()
            return
        }
        let alert = NSAlert()
        alert.messageText = L("strategies.unsaved.title")
        alert.informativeText = L("strategies.unsaved.text")
        alert.addButton(withTitle: L("strategies.save"))
        alert.addButton(withTitle: L("rules.unsaved.discard"))
        alert.addButton(withTitle: L("rules.unsaved.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                self.performSave(activate: false) { saved in
                    if saved { proceed() }
                }
            case .alertSecondButtonReturn:
                self.dirty = false
                proceed()
            default:
                // Put the table selection back where it was.
                self.reload()
            }
        }
    }

    // MARK: - Actions

    @objc private func newStrategy() {
        resolveUnsaved { [weak self] in
            guard let self else { return }
            self.table.deselectAll(nil)
            self.show(UserStrategy(id: "", name: L("strategies.newname"), body: ""))
            self.markDirty()
            self.window?.makeFirstResponder(self.textView)
        }
    }

    @objc private func deleteStrategy() {
        guard let strategy = current, !strategy.id.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("strategies.delete.title", strategy.name)
        alert.informativeText = L("strategies.delete.text")
        alert.addButton(withTitle: L("strategies.delete"))
        alert.addButton(withTitle: L("gate.cancel"))
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.saving = true
            self.refreshControls()
            self.onDelete?(strategy.id) { [weak self] ok in
                guard let self else { return }
                self.saving = false
                if ok {
                    self.current = nil
                    self.dirty = false
                    self.reload()
                }
                self.refreshControls()
            }
        }
    }

    @objc private func templateChosen() {
        guard let id = templateButton.selectedItem?.representedObject as? String,
              let text = try? String(contentsOf: payload.appendingPathComponent("strategies/\(id).conf.in"), encoding: .utf8) else { return }
        // @YTWS_* are run.sh insertion points for the YouTube WS profile, not engine
        // options: the service substitutes them for built-in strategies only.
        let body = text.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("@YTWS_") }
            .joined(separator: "\n")
        textView.string = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if nameField.stringValue.isEmpty || nameField.stringValue == L("strategies.newname"),
           let title = templateButton.selectedItem?.title {
            nameField.stringValue = L("strategies.copyname", title)
        }
        markDirty()
        runCheck()
    }

    @objc private func check() {
        if runCheck() { statusLabel.stringValue = L("strategies.status.checked") }
    }

    @objc private func saveOnly() {
        performSave(activate: false) { _ in }
    }

    @objc private func saveAndUse() {
        performSave(activate: true) { _ in }
    }

    private func performSave(activate: Bool, completion: @escaping (Bool) -> Void) {
        guard !saving else { return }
        guard runCheck() else {
            statusLabel.stringValue = L("strategies.status.invalid")
            completion(false)
            return
        }
        let draft = currentDraft()
        saving = true
        statusLabel.stringValue = L("rules.status.saving")
        refreshControls()
        onSave?(draft, activate) { [weak self] saved, message in
            guard let self else { return }
            self.saving = false
            if let saved {
                self.dirty = false
                self.current = saved
                self.reload(select: saved.id)
                self.statusLabel.stringValue = message ?? L("strategies.saved")
            } else {
                self.statusLabel.stringValue = ""
            }
            self.refreshControls()
            completion(saved != nil)
        }
    }

    // MARK: - Delegates

    func numberOfRows(in tableView: NSTableView) -> Int {
        strategies.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < strategies.count else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("strategyCell")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView) ?? {
            let view = NSTableCellView()
            view.identifier = identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            view.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            return view
        }()
        cell.textField?.stringValue = strategies[row].name
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < strategies.count, strategies[row].id != current?.id else { return }
        let target = strategies[row]
        resolveUnsaved { [weak self] in
            self?.show(target)
        }
    }

    func textDidChange(_ notification: Notification) {
        markDirty()
        runCheck()
    }

    func controlTextDidChange(_ obj: Notification) {
        markDirty()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard dirty, !saving else { return true }
        resolveUnsaved { sender.close() }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }
}
