import AppKit

/// "Файл hosts…": shows exactly which names will be pointed at which addresses, and refuses to
/// write anything until the user has confirmed that text.
///
/// The confirmation is tied to the text, not to the window: every change — a group switched on or
/// off, a fresh check of the addresses — clears the tick, so what gets written is always what the
/// user has just read. Writing into `/etc/hosts` reroutes traffic, which is a different kind of
/// change from the rest of the app, and it should not be possible to do it absent-mindedly.
final class HostsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Called with the confirmed block; reports back a status message (nil when nothing happened).
    var onApply: ((String, @escaping (String?) -> Void) -> Void)?
    /// Called to take the block out of /etc/hosts.
    var onRemove: ((@escaping (String?) -> Void) -> Void)?
    var onClose: (() -> Void)?

    private let groups: [HostsGroup]
    private var probes: [HostsProbe] = []
    private var selected: Set<String>
    private var currentBlock: [String]
    private var working = false

    private let table = NSTableView()
    private let headerLabel = NSTextField(wrappingLabelWithString: "")
    private let currentLabel = NSTextField(wrappingLabelWithString: "")
    private let blockView = NSTextView()
    private let confirmButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")
    private let applyButton = NSButton()
    private let removeButton = NSButton()
    private let recheckButton = NSButton()
    private let closeButton = NSButton()

    init(groups: [HostsGroup]) {
        self.groups = groups
        // Only the groups that are blocked by address are on by default. Pinning a service that
        // works is a way to break it later, when the borrowed address stops answering.
        self.selected = Set(groups.map(\.id).filter { $0 == "x" || $0 == "x-media" })
        self.currentBlock = Hosts.currentBlock()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("hosts.title")
        window.minSize = NSSize(width: 700, height: 560)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
        window.center()
        recheck()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: - Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }

        headerLabel.stringValue = L("hosts.header")
        headerLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        headerLabel.maximumNumberOfLines = 6

        let columns: [(String, String, CGFloat)] = [
            ("on", "", 26),
            ("name", L("hosts.column.group"), 210),
            ("hosts", L("hosts.column.hosts"), 120),
            ("ips", L("hosts.column.addresses"), 390)
        ]
        for (id, title, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            column.minWidth = id == "on" ? width : 90
            table.addTableColumn(column)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 24
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let tableScroll = NSScrollView()
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder

        currentLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        currentLabel.textColor = .secondaryLabelColor
        currentLabel.maximumNumberOfLines = 2

        blockView.isEditable = false
        blockView.isSelectable = true
        blockView.drawsBackground = true
        blockView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        blockView.textContainerInset = NSSize(width: 6, height: 6)
        blockView.isVerticallyResizable = true
        blockView.autoresizingMask = [.width]
        let blockScroll = NSScrollView()
        blockScroll.documentView = blockView
        blockScroll.hasVerticalScroller = true
        blockScroll.borderType = .bezelBorder

        confirmButton.setButtonType(.switch)
        confirmButton.title = L("hosts.confirm")
        confirmButton.target = self
        confirmButton.action = #selector(confirmToggled)

        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        applyButton.title = L("hosts.apply")
        applyButton.bezelStyle = .rounded
        applyButton.target = self
        applyButton.action = #selector(apply)
        removeButton.title = L("hosts.remove")
        removeButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(remove)
        recheckButton.title = L("hosts.recheck")
        recheckButton.bezelStyle = .rounded
        recheckButton.target = self
        recheckButton.action = #selector(recheck)
        closeButton.title = L("rules.close")
        closeButton.bezelStyle = .rounded
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.target = self
        closeButton.action = #selector(closeWindow)

        let buttons = NSStackView(views: [statusLabel, recheckButton, removeButton, closeButton, applyButton])
        buttons.spacing = 8

        let stack = NSStackView(views: [headerLabel, tableScroll, currentLabel, blockScroll, confirmButton, buttons])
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
            tableScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            // Высота под все строки таблицы целиком: обрезанная последняя строка выглядит как
            // конец списка, а пропущенная группа здесь — это непрописанный сервис.
            tableScroll.heightAnchor.constraint(equalToConstant: CGFloat(groups.count) * 24 + 30),
            currentLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            blockScroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            blockScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 220),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        refreshBlock()
    }

    // MARK: - State

    private var blockText: String {
        Hosts.block(from: probes, selected: selected)
    }

    /// Re-renders the text and drops the confirmation: the tick always belongs to the text on screen.
    private func refreshBlock() {
        let text = blockText
        blockView.string = text.isEmpty ? L("hosts.block.empty") : text
        confirmButton.state = .off
        currentLabel.stringValue = currentBlock.isEmpty
            ? L("hosts.current.none")
            : L("hosts.current", currentBlock.count)
        refreshControls()
    }

    private func refreshControls() {
        let hasBlock = !blockText.isEmpty
        confirmButton.isEnabled = hasBlock && !working
        applyButton.isEnabled = hasBlock && !working && confirmButton.state == .on
        removeButton.isEnabled = !currentBlock.isEmpty && !working
        recheckButton.isEnabled = !working
        table.isEnabled = !working
    }

    // MARK: - Actions

    @objc private func confirmToggled() {
        refreshControls()
    }

    @objc private func recheck() {
        guard !working else { return }
        working = true
        statusLabel.stringValue = L("hosts.checking")
        refreshControls()
        let groups = self.groups
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let probes = Hosts.probeAll(groups)
            DispatchQueue.main.async {
                guard let self else { return }
                self.probes = probes
                self.currentBlock = Hosts.currentBlock()
                self.working = false
                let dead = probes.filter { !$0.isUsable }.count
                self.statusLabel.stringValue = dead == 0
                    ? L("hosts.checked")
                    : L("hosts.checked.partial", dead)
                self.table.reloadData()
                self.refreshBlock()
            }
        }
    }

    @objc private func apply() {
        guard !working, confirmButton.state == .on else { return }
        let text = blockText
        guard !text.isEmpty else { return }
        working = true
        statusLabel.stringValue = L("hosts.writing")
        refreshControls()
        onApply?(text) { [weak self] message in
            guard let self else { return }
            self.working = false
            self.currentBlock = Hosts.currentBlock()
            self.statusLabel.stringValue = message ?? ""
            self.refreshBlock()
        }
    }

    @objc private func remove() {
        guard !working else { return }
        working = true
        statusLabel.stringValue = L("hosts.removing")
        refreshControls()
        onRemove? { [weak self] message in
            guard let self else { return }
            self.working = false
            self.currentBlock = Hosts.currentBlock()
            self.statusLabel.stringValue = message ?? ""
            self.refreshBlock()
        }
    }

    @objc private func closeWindow() {
        window?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { probes.isEmpty ? groups.count : probes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier.rawValue else { return nil }
        let group = probes.isEmpty ? groups[row] : probes[row].group
        let probe: HostsProbe? = probes.isEmpty ? nil : probes[row]

        if column == "on" {
            let identifier = NSUserInterfaceItemIdentifier("onCell")
            let button: NSButton
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSButton {
                button = reused
            } else {
                button = NSButton()
                button.identifier = identifier
                button.setButtonType(.switch)
                button.title = ""
                button.target = self
                button.action = #selector(groupToggled(_:))
            }
            button.tag = row
            button.state = selected.contains(group.id) ? .on : .off
            button.isEnabled = !working && (probe?.isUsable ?? false)
            return button
        }

        let text: String
        switch column {
        case "name":
            text = L("hosts.group.\(group.id)")
        case "hosts":
            if let probe, !probe.deadHosts.isEmpty {
                text = L("hosts.cell.hosts.partial", group.hosts.count - probe.deadHosts.count, group.hosts.count)
            } else {
                text = L("hosts.cell.hosts", group.hosts.count)
            }
        default:
            if let probe {
                text = probe.aliveIPs.isEmpty
                    ? L("hosts.cell.none")
                    : Array(probe.aliveIPs.prefix(Hosts.maxAddressesPerHost)).joined(separator: ", ")
            } else {
                text = L("hosts.cell.unchecked")
            }
        }
        let identifier = NSUserInterfaceItemIdentifier("textCell")
        let field: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField {
            field = reused
        } else {
            field = NSTextField(labelWithString: "")
            field.identifier = identifier
            field.lineBreakMode = .byTruncatingTail
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        field.stringValue = text
        field.textColor = (probe?.isUsable ?? true) ? .labelColor : .secondaryLabelColor
        return field
    }

    @objc private func groupToggled(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < probes.count else { return }
        let id = probes[sender.tag].group.id
        if sender.state == .on { selected.insert(id) } else { selected.remove(id) }
        refreshBlock()
    }
}
