import AppKit

/// "Результаты теста": the strategies from the last test run, best first, with a button that
/// switches to the one the user picks. Also shows when tests were run before.
final class TestResultsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Called with the chosen strategy id; the owner confirms, writes and applies, then reports a
    /// status message (nil when the user cancelled or saving failed).
    var onApply: ((String, @escaping (String?) -> Void) -> Void)?
    var onClose: (() -> Void)?

    private var run: TestResults.Run
    private var history: [TestRunRecord]
    private let stateRoot: URL
    private let reportURL: URL
    private var currentStrategy: String
    private var applying = false

    private let table = NSTableView()
    private let headerLabel = NSTextField(wrappingLabelWithString: "")
    private let historyLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let applyButton = NSButton()
    private let reportButton = NSButton()
    private let closeButton = NSButton()

    init(run: TestResults.Run, history: [TestRunRecord], stateRoot: URL, reportURL: URL, currentStrategy: String) {
        self.run = run
        self.history = history
        self.stateRoot = stateRoot
        self.reportURL = reportURL
        self.currentStrategy = currentStrategy
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 540),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("results.title")
        window.minSize = NSSize(width: 600, height: 380)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Re-reads the files, e.g. after a new test run finished while the window was open.
    func reload(currentStrategy: String) {
        if let fresh = TestResults.lastRun(in: stateRoot) { run = fresh }
        history = TestResults.history(in: stateRoot)
        self.currentStrategy = currentStrategy
        headerLabel.stringValue = headerText()
        historyLabel.stringValue = historyText()
        table.reloadData()
        selectCurrentOrBest()
        refreshControls()
    }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        headerLabel.stringValue = headerText()
        headerLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        headerLabel.maximumNumberOfLines = 3

        let columns: [(String, String, CGFloat)] = [
            ("rank", L("results.column.rank"), 34),
            ("name", L("results.column.strategy"), 230),
            ("score", L("results.column.score"), 110),
            ("ping", L("results.column.ping"), 58),
            ("http", L("results.column.http"), 58),
            ("tls12", L("results.column.tls12"), 62),
            ("tls13", L("results.column.tls13"), 62)
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            if id == "name" { column.minWidth = 140 } else { column.minWidth = width }
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 22
        table.allowsMultipleSelection = false
        table.target = self
        table.doubleAction = #selector(apply)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        historyLabel.stringValue = historyText()
        historyLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        historyLabel.textColor = .secondaryLabelColor
        historyLabel.maximumNumberOfLines = 4

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        applyButton.title = L("results.apply")
        applyButton.bezelStyle = .rounded
        applyButton.keyEquivalent = "\r"
        applyButton.target = self
        applyButton.action = #selector(apply)
        reportButton.title = L("results.report")
        reportButton.bezelStyle = .rounded
        reportButton.target = self
        reportButton.action = #selector(openReport)
        closeButton.title = L("rules.close")
        closeButton.bezelStyle = .rounded
        closeButton.target = self
        closeButton.action = #selector(closeWindow)
        let buttons = NSStackView(views: [statusLabel, reportButton, closeButton, applyButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [headerLabel, scroll, historyLabel, buttons])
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
            headerLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240),
            historyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        selectCurrentOrBest()
        refreshControls()
    }

    /// Start on the strategy in use, so it is obvious where the user stands; otherwise on the winner.
    private func selectCurrentOrBest() {
        guard !run.rows.isEmpty else { return }
        let index = run.rows.firstIndex { $0.id == currentStrategy } ?? 0
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    private func headerText() -> String {
        guard !run.rows.isEmpty else { return L("results.header.empty") }
        let when = run.date.map {
            DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short)
        } ?? "—"
        var text = L("results.header", when, run.rows.count, run.hosts)
        if !run.tls13 { text += " " + L("results.header.notls13") }
        if !run.youTubeWS.isEmpty, run.youTubeWS != "disabled" {
            text += " " + L("results.header.ytws", run.youTubeWS)
        }
        if run.cancelled { text += " " + L("results.header.cancelled") }
        if run.supersededByAborted { text += " " + L("results.header.superseded") }
        return text
    }

    private func historyText() -> String {
        let finished = history.filter { !$0.cancelled && $0.bestScore >= 0 }
        guard !history.isEmpty else { return L("results.history.empty") }
        var lines = [L("results.history.count", history.count)]
        for record in finished.prefix(3) {
            let when = DateFormatter.localizedString(from: record.date, dateStyle: .short, timeStyle: .short)
            lines.append(L("results.history.line", when, record.bestName, record.bestScore, record.maxScore))
        }
        return lines.joined(separator: "\n")
    }

    private var selectedRow: TestResultRow? {
        let index = table.selectedRow
        guard index >= 0, index < run.rows.count else { return nil }
        return run.rows[index]
    }

    private func refreshControls() {
        let row = selectedRow
        applyButton.isEnabled = !applying && row != nil && row?.id != currentStrategy
        reportButton.isEnabled = FileManager.default.fileExists(atPath: reportURL.path)
        table.isEnabled = !applying
        if applying { return }
        if let row, row.id == currentStrategy {
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = L("results.status.current", row.name)
        } else if statusLabel.stringValue.isEmpty || row != nil {
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = row.map { L("results.status.pick", $0.name) } ?? ""
        }
    }

    // MARK: - Actions

    @objc private func apply() {
        guard !applying, let row = selectedRow, row.id != currentStrategy else { return }
        applying = true
        statusLabel.stringValue = L("results.status.applying", row.name)
        refreshControls()
        onApply?(row.id) { [weak self] message in
            guard let self else { return }
            self.applying = false
            if let message {
                self.currentStrategy = row.id
                self.statusLabel.stringValue = message
            } else {
                self.statusLabel.stringValue = ""
            }
            self.table.reloadData()
            self.refreshControls()
        }
    }

    @objc private func openReport() {
        guard FileManager.default.fileExists(atPath: reportURL.path) else { return }
        NSWorkspace.shared.open(reportURL)
    }

    @objc private func closeWindow() {
        window?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    // MARK: - NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int { run.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard index < run.rows.count, let id = tableColumn?.identifier.rawValue else { return nil }
        let row = run.rows[index]
        let inUse = row.id == currentStrategy

        if id == "score" {
            // a bar plus "12/16" reads faster than the number alone
            let container = NSView()
            let bar = NSProgressIndicator()
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
            bar.doubleValue = row.ratio
            bar.controlSize = .small
            bar.translatesAutoresizingMaskIntoConstraints = false
            let text = NSTextField(labelWithString: "\(row.score)/\(row.total)")
            text.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: inUse ? .semibold : .regular)
            text.textColor = row.score == 0 ? .secondaryLabelColor : .labelColor
            text.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(bar)
            container.addSubview(text)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                bar.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                bar.widthAnchor.constraint(equalToConstant: 56),
                text.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 6),
                text.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
                text.centerYAnchor.constraint(equalTo: container.centerYAnchor)
            ])
            return container
        }

        let value: String
        var monospaced = true
        switch id {
        case "rank": value = "\(index + 1)"
        case "name": value = inUse ? L("results.row.current", row.name) : row.name; monospaced = false
        case "ping": value = "\(row.ping)/\(row.hosts)"
        case "http": value = "\(row.http)/\(row.hosts)"
        case "tls12": value = "\(row.tls12)/\(row.hosts)"
        case "tls13": value = run.tls13 ? "\(row.tls13)/\(row.hosts)" : "—"
        default: return nil
        }
        let label = NSTextField(labelWithString: value)
        label.font = monospaced
            ? .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            : .systemFont(ofSize: NSFont.systemFontSize, weight: inUse ? .semibold : .regular)
        label.textColor = id == "rank" ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingTail
        let cell = NSTableCellView()
        cell.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshControls()
    }
}
