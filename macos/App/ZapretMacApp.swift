import AppKit
import CryptoKit
import Foundation
import Security
import ServiceManagement

@_silgen_name("AuthorizationExecuteWithPrivileges")
private func executeWithPrivileges(
    _ authorization: AuthorizationRef,
    _ path: UnsafePointer<CChar>,
    _ flags: AuthorizationFlags,
    _ arguments: UnsafeMutablePointer<UnsafeMutablePointer<CChar>>,
    _ pipe: UnsafeMutablePointer<UnsafeMutablePointer<FILE>?>
) -> OSStatus

struct Strategy {
    let id: String
    let name: String
}

struct GitHubRelease: Decodable {
    let tagName: String
    let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case assets
    }
}

struct GitHubReleaseAsset: Decodable {
    let name: String
    let downloadURL: URL
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case downloadURL = "browser_download_url"
        case digest
    }
}

enum PrivilegedResult {
    case success
    case cancelled
    case busy
    case failure(String)
}

private enum PrivilegedError: Error {
    case cancelled
}

@main
struct ZapretMacMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let fileManager = FileManager.default
    private let menu = NSMenu()
    private let gate = ConfirmationGate()
    private let privilegedLock = NSLock()
    private var statusItem: NSStatusItem!
    private var statusLineItem = NSMenuItem()
    private var legacyItem = NSMenuItem()
    private var startStopItem = NSMenuItem()
    private var testItem = NSMenuItem()
    private var versionItem = NSMenuItem()
    private var confirmationItem = NSMenuItem()
    private var loginItem = NSMenuItem()
    private var uninstallItem = NSMenuItem()
    private var rulesItem = NSMenuItem()
    private var quickAddItem = NSMenuItem()
    private var updateListsItem = NSMenuItem()
    private var hostsItem = NSMenuItem()
    private var strategyRoot = NSMenuItem()
    private var ipsetRoot = NSMenuItem()
    private var ytwsRoot = NSMenuItem()
    private var ytwsItems: [NSMenuItem] = []
    private var strategyItems: [NSMenuItem] = []
    private var ipsetItems: [NSMenuItem] = []
    private var strategies: [Strategy] = []
    private var timer: Timer?
    private var updateTimer: Timer?
    private var busy = false
    private var testing = false
    private var cancellingTest = false
    private var checkingForUpdate = false
    private var updating = false
    private var updatingLists = false
    private var availableRelease: GitHubRelease?
    private var authorization: AuthorizationRef?
    private var rulesWindow: RulesWindowController?
    private var strategiesWindow: StrategiesWindowController?
    private var presetsWindow: PresetsWindowController?
    private var resultsWindow: TestResultsWindowController?
    private var hostsWindow: HostsWindowController?
    private var resultsItem = NSMenuItem()
    private var presetsItem = NSMenuItem()
    private var strategiesItem = NSMenuItem()
    private var rootTrafficItem = NSMenuItem()
    private var userStrategies: [UserStrategy] = []
    private var statusIconName = ""

    /// Что брать из релиза, в порядке предпочтения: образ для людей, zip — ради версий,
    /// которые про образ ещё не знают, и как запасной путь, если образ не выложен.
    private let releaseAssetNames = ["ZapretMac2.dmg", "ZapretMac2-macOS-universal.zip"]
    private let serviceBase = URL(fileURLWithPath: "/Library/Application Support/ZapretMac2", isDirectory: true)
    private let daemonPlist = "/Library/LaunchDaemons/io.github.flowseal.zapretmac2.plist"

    /// GitHub "owner/repo" to look for app updates. Empty (the default in this fork) disables update checks,
    /// so a stock release can never silently replace a customised build.
    private var updateRepo: String? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "ZapretUpdateRepo") as? String,
              value.range(of: "^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", options: .regularExpression) != nil else { return nil }
        return value
    }

    private var releaseURL: URL? {
        updateRepo.flatMap { URL(string: "https://api.github.com/repos/\($0)/releases") }
    }

    /// The account's home from the password database; unlike FileManager it ignores `CFFIXED_USER_HOME`.
    private var homeDirectory: URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return fileManager.homeDirectoryForCurrentUser
    }

    private var dataRoot: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/ZapretMac2", isDirectory: true)
    }

    private var listsDirectory: URL {
        dataRoot.appendingPathComponent("lists", isDirectory: true)
    }

    private var stateRoot: URL {
        serviceBase.appendingPathComponent("state", isDirectory: true)
    }

    private var payloadURL: URL {
        Bundle.main.resourceURL!.appendingPathComponent("Payload", isDirectory: true)
    }

    private lazy var presetStore = PresetStore(
        catalogURL: Bundle.main.resourceURL!.appendingPathComponent("presets.json"),
        stateFile: dataRoot.appendingPathComponent("presets-enabled")
    )
    private lazy var rulesStore: RulesStore = {
        let store = RulesStore(directory: listsDirectory)
        store.presetDomains = { [weak self] in self?.presetStore.enabledDomains() ?? [] }
        return store
    }()
    private lazy var strategyStore = StrategyStore(directory: dataRoot.appendingPathComponent("strategies", isDirectory: true))
    private lazy var strategyValidator = StrategyValidator(
        optionsFile: payloadURL.appendingPathComponent("strategy-options.tsv"),
        binDirectory: payloadURL.appendingPathComponent("bin", isDirectory: true),
        luaDirectory: payloadURL.appendingPathComponent("lua", isDirectory: true)
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            try initializeUserData()
            strategies = try loadStrategies()
        } catch {
            showError(error.localizedDescription)
            NSApp.terminate(nil)
            return
        }
        gate.onStateChange = { [weak self] in self?.refreshMenu() }
        gate.onFailure = { [weak self] message in self?.showError(message) }
        installMainMenu()
        buildMenu()
        refreshMenu()
        showPendingUpdateError()
        // .common keeps the status line and test progress alive while the menu is open.
        let refresh = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            self?.refreshMenu()
        }
        RunLoop.main.add(refresh, forMode: .common)
        timer = refresh
        if releaseURL != nil {
            checkForUpdate()
            let check = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
                self?.checkForUpdate()
            }
            RunLoop.main.add(check, forMode: .common)
            updateTimer = check
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildStrategyMenu()
        refreshLoginItem()
        refreshMenu()
    }

    private func refreshLoginItem() {
        guard #available(macOS 13, *) else { return }
        switch SMAppService.mainApp.status {
        case .enabled: loginItem.state = .on
        case .requiresApproval: loginItem.state = .mixed
        default: loginItem.state = .off
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A strategy test keeps running as root without the app; ask it to restore the settings and stop.
        if testing && !cancellingTest {
            try? Data().write(to: dataRoot.appendingPathComponent("strategy-test-cancel"), options: .atomic)
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        gate.invalidate()
        resetAuthorization()
    }

    // MARK: - Setup

    private func initializeUserData() throws {
        try fileManager.createDirectory(at: dataRoot, withIntermediateDirectories: true)
        try BundledLists.sync(
            defaults: payloadURL.appendingPathComponent("default-lists", isDirectory: true),
            lists: listsDirectory
        )
        let strategyFile = dataRoot.appendingPathComponent("selected-strategy")
        if !fileManager.fileExists(atPath: strategyFile.path) {
            try writeState("general-simple-fake", to: strategyFile)
        }
        let ipsetFile = dataRoot.appendingPathComponent("ipset-mode")
        if !fileManager.fileExists(atPath: ipsetFile.path) {
            try writeState("none", to: ipsetFile)
        }
        // keep in step with ZM_YTWS_DEFAULT in Payload/lib.sh
        let ytwsFile = dataRoot.appendingPathComponent("youtube-ws")
        if !fileManager.fileExists(atPath: ytwsFile.path) {
            try writeState(Self.youTubeWSDefault, to: ytwsFile)
        }
    }

    private func loadStrategies() throws -> [Strategy] {
        let text = try String(contentsOf: payloadURL.appendingPathComponent("strategies.tsv"), encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return fields.count == 2 ? Strategy(id: fields[0], name: fields[1]) : nil
        }
    }

    /// Text fields in the rules window need a standard Edit menu for ⌘C/⌘V/⌘A to work in an accessory app.
    private func installMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("menu.about"), action: #selector(showAbout), keyEquivalent: "").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("menu.quit"), action: #selector(quitApp), keyEquivalent: "q").target = self
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: L("menu.edit"))
        edit.addItem(withTitle: L("menu.undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("menu.redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("menu.cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("menu.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("menu.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("menu.selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: L("menu.window"))
        window.addItem(withTitle: L("menu.close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.mainMenu = main
    }

    private func addItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    private func strategyGroup(_ id: String) -> Int {
        if id == "general-exp" { return 3 }
        if id.hasPrefix("general-fake-tls-auto") { return 2 }
        if id.hasPrefix("general-simple-fake") { return 1 }
        return 0
    }

    /// The strategy submenu is rebuilt every time the menu opens, so strategies saved in the editor show up at once.
    private func rebuildStrategyMenu() {
        userStrategies = strategyStore.list()
        strategyItems = []
        let strategyMenu = NSMenu()
        strategyMenu.autoenablesItems = false
        func add(_ title: String, id: String) {
            let item = NSMenuItem(title: title, action: #selector(selectStrategy(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
            strategyMenu.addItem(item)
            strategyItems.append(item)
        }
        if !userStrategies.isEmpty {
            strategyMenu.addItem(menuHeading(L("strategy.group.user")))
            for strategy in userStrategies {
                add(strategy.name, id: strategy.id)
            }
        }
        let groupTitles = [L("strategy.group.main"), L("strategy.group.simple"), L("strategy.group.fake"), L("strategy.group.exp")]
        for group in 0..<groupTitles.count {
            let members = strategies.filter { strategyGroup($0.id) == group }
            if members.isEmpty { continue }
            strategyMenu.addItem(menuHeading(groupTitles[group]))
            for strategy in members {
                add(strategy.name, id: strategy.id)
            }
        }
        strategyRoot.submenu = strategyMenu
    }

    private func menuHeading(_ title: String) -> NSMenuItem {
        if #available(macOS 14, *) { return .sectionHeader(title: title) }
        let heading = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        heading.isEnabled = false
        return heading
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.menu = menu
        menu.delegate = self
        menu.autoenablesItems = false

        statusLineItem.isEnabled = false
        menu.addItem(statusLineItem)
        legacyItem.isEnabled = false
        legacyItem.isHidden = true
        menu.addItem(legacyItem)
        startStopItem = addItem(L("menu.start"), action: #selector(toggleService))
        startStopItem.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(.separator())

        menu.addItem(menuHeading(L("menu.section.setup")))
        strategyRoot = NSMenuItem(title: L("menu.strategy"), action: nil, keyEquivalent: "")
        menu.addItem(strategyRoot)
        rebuildStrategyMenu()

        ipsetRoot = NSMenuItem(title: L("menu.ipset"), action: nil, keyEquivalent: "")
        let ipsetMenu = NSMenu()
        ipsetMenu.autoenablesItems = false
        for (mode, titleKey) in [("none", "ipset.none"), ("loaded", "ipset.loaded"), ("any", "ipset.any")] {
            let item = NSMenuItem(title: L(titleKey), action: #selector(selectIPSet(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            ipsetMenu.addItem(item)
            ipsetItems.append(item)
        }
        ipsetRoot.submenu = ipsetMenu
        menu.addItem(ipsetRoot)

        ytwsRoot = NSMenuItem(title: L("menu.ytws"), action: nil, keyEquivalent: "")
        let ytwsMenu = NSMenu()
        ytwsMenu.autoenablesItems = false
        ytwsItems = []
        for mode in Self.youTubeWSModes {
            let item = NSMenuItem(title: L("ytws.\(mode)"), action: #selector(selectYouTubeWS(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            ytwsMenu.addItem(item)
            ytwsItems.append(item)
        }
        ytwsMenu.addItem(.separator())
        let ytwsNote = NSMenuItem(title: L("ytws.note"), action: nil, keyEquivalent: "")
        ytwsNote.isEnabled = false
        ytwsMenu.addItem(ytwsNote)
        ytwsRoot.submenu = ytwsMenu
        menu.addItem(ytwsRoot)
        testItem = addItem(L("menu.test"), action: #selector(testStrategies))
        resultsItem = addItem(L("menu.results"), action: #selector(openResults))
        strategiesItem = addItem(L("menu.strategies"), action: #selector(openStrategies))
        menu.addItem(.separator())

        menu.addItem(menuHeading(L("menu.section.rules")))
        presetsItem = addItem(L("menu.presets"), action: #selector(openPresets))
        rulesItem = addItem(L("menu.rules"), action: #selector(openRules))
        quickAddItem = addItem(L("menu.quickadd"), action: #selector(quickAddRule))
        updateListsItem = addItem(L("menu.updatelists"), action: #selector(updateListsOnline))
        hostsItem = addItem(L("menu.hosts"), action: #selector(openHosts))
        _ = addItem(L("menu.openlists"), action: #selector(openLists))
        menu.addItem(.separator())

        menu.addItem(menuHeading(L("menu.section.traffic")))
        rootTrafficItem = addItem(L("menu.root"), action: #selector(toggleRootTraffic))
        menu.addItem(.separator())

        menu.addItem(menuHeading(L("menu.section.app")))
        confirmationItem = addItem(L("menu.confirm"), action: #selector(toggleConfirmation))
        if #available(macOS 13, *) {
            loginItem = addItem(L("menu.login"), action: #selector(toggleLaunchAtLogin))
        }
        uninstallItem = addItem(L("menu.uninstall"), action: #selector(uninstallService))
        _ = addItem(L("menu.about"), action: #selector(showAbout))
        versionItem = addItem(versionTitle, action: #selector(installUpdate))
        menu.addItem(.separator())
        _ = addItem(L("menu.quit"), action: #selector(quitApp), key: "q")
    }

    private func refreshMenu() {
        guard statusItem != nil else { return }
        let running = isRunning()
        let working = busy || updating || updatingLists || gate.isPrompting
        let selectedStrategy = readState(from: dataRoot.appendingPathComponent("selected-strategy"))
        let selectedIPSet = readState(from: dataRoot.appendingPathComponent("ipset-mode"))
        var selectedYTWS = readState(from: dataRoot.appendingPathComponent("youtube-ws"))
        if !Self.youTubeWSModes.contains(selectedYTWS) { selectedYTWS = Self.youTubeWSDefault }
        let strategyName = strategies.first { $0.id == selectedStrategy }?.name
            ?? userStrategies.first { $0.id == selectedStrategy }?.name ?? selectedStrategy

        let iconName = working ? "shield.lefthalf.filled" : (running ? "bolt.shield.fill" : "shield")
        if iconName != statusIconName {
            statusIconName = iconName
            statusItem.button?.image = statusImage(named: iconName)
        }
        statusItem.button?.toolTip = running ? L("status.tooltip.running") : L("status.tooltip.stopped")
        let line = NSMutableAttributedString(string: "● ", attributes: [.foregroundColor: running ? NSColor.systemGreen : NSColor.systemGray])
        line.append(NSAttributedString(
            string: running ? L("status.running", strategyName, selectedIPSet) : L("status.stopped"),
            attributes: [.foregroundColor: NSColor.labelColor]
        ))
        statusLineItem.attributedTitle = line
        let legacy = legacyServicePresent()
        legacyItem.isHidden = !legacy
        if legacy {
            let warning = NSMutableAttributedString(string: "⚠ ", attributes: [.foregroundColor: NSColor.systemOrange])
            warning.append(NSAttributedString(string: L("legacy.warning"), attributes: [.foregroundColor: NSColor.labelColor]))
            legacyItem.attributedTitle = warning
        }

        startStopItem.title = running ? L("menu.stop") : L("menu.start")
        startStopItem.isEnabled = !working
        for item in strategyItems {
            item.state = item.representedObject as? String == selectedStrategy ? .on : .off
            item.isEnabled = !working
        }
        for item in ipsetItems {
            item.state = item.representedObject as? String == selectedIPSet ? .on : .off
            item.isEnabled = !working
        }
        for item in ytwsItems {
            item.state = item.representedObject as? String == selectedYTWS ? .on : .off
            item.isEnabled = !working
        }
        // show the current choice on the collapsed submenu rows, so the state is
        // readable without opening them
        strategyRoot.title = L("menu.strategy.value", strategyName)
        ipsetRoot.title = L("menu.ipset.value", selectedIPSet)
        ytwsRoot.title = L("menu.ytws.value", L("ytws.short.\(selectedYTWS)"))
        strategyRoot.isEnabled = !working
        ipsetRoot.isEnabled = !working
        ytwsRoot.isEnabled = !working
        let lastRun = TestResults.history(in: stateRoot).first { !$0.cancelled && $0.bestScore >= 0 }
        resultsItem.isEnabled = !working && TestResults.lastRun(in: stateRoot) != nil
        if let lastRun {
            resultsItem.title = L("menu.results.value",
                                  DateFormatter.localizedString(from: lastRun.date, dateStyle: .short, timeStyle: .short))
        } else {
            resultsItem.title = L("menu.results")
        }
        if testing {
            let progress = readState(from: stateRoot.appendingPathComponent("strategy-test-progress"))
            if cancellingTest {
                testItem.title = L("menu.test.stopping")
            } else {
                testItem.title = progress.isEmpty ? L("menu.test.stop") : L("menu.test.stopprogress", progress)
            }
        } else {
            testItem.title = L("menu.test")
        }
        testItem.isEnabled = testing ? !cancellingTest : !working
        rulesItem.isEnabled = true
        presetsItem.isEnabled = true
        quickAddItem.isEnabled = !working
        updateListsItem.title = updatingLists ? L("menu.updatelists.busy") : L("menu.updatelists")
        updateListsItem.isEnabled = !working
        hostsItem.isEnabled = !working
        confirmationItem.state = gate.isEnabled ? .on : .off
        confirmationItem.isEnabled = !gate.isPrompting
        loginItem.isEnabled = !working
        strategiesItem.isEnabled = true
        rootTrafficItem.state = readState(from: dataRoot.appendingPathComponent("proxy-root")) == "1" ? .on : .off
        rootTrafficItem.isEnabled = !working
        uninstallItem.isEnabled = !working && !testing && fileManager.fileExists(atPath: daemonPlist)

        if updating {
            versionItem.title = L("menu.version.installing")
        } else if let release = availableRelease {
            versionItem.title = L("menu.version.update", currentVersion, displayVersion(release.tagName))
        } else {
            versionItem.title = versionTitle
        }
        versionItem.isEnabled = availableRelease != nil && !working && !testing
    }

    private func statusImage(named name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: L("app.name"))
        image?.isTemplate = true
        return image
    }

    private func isRunning() -> Bool { processRunning(named: "utunws2") }

    /// True while the engine of ZapretMac 1.x runs next to us. Its LaunchDaemon, pf anchor and utun
    /// are all different from ours, so neither installation breaks the other, but both wrap the same
    /// traffic and pf takes the first quick rule: child anchors of com.apple are walked in alphabetical
    /// order, so "zapret-macos" wins over "zapret-macos2" and the connections go to the other engine.
    private func legacyServicePresent() -> Bool { processRunning(named: "utunws") }

    /// Looks for a process name in the process table without spawning anything (it is called every 2 seconds).
    private func processRunning(named name: String) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return false }
        var processes = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = processes.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 3, &processes, &size, nil, 0) == 0 else { return false }
        for index in 0..<(size / MemoryLayout<kinfo_proc>.stride) {
            let comm = processes[index].kp_proc.p_comm
            let matches = withUnsafeBytes(of: comm) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!) == name
            }
            if matches { return true }
        }
        return false
    }

    private func readState(from url: URL) -> String {
        guard let value = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func writeState(_ value: String, to url: URL) throws {
        try (value + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Actions

    @objc private func toggleConfirmation() {
        gate.setEnabled(!gate.isEnabled)
    }

    @objc private func toggleService() {
        let wasRunning = isRunning()
        gate.confirm(wasRunning ? L("reason.stop") : L("reason.start")) { [weak self] in
            guard let self else { return }
            // The service may have changed state while the Touch ID sheet was open.
            guard self.isRunning() == wasRunning else {
                self.refreshMenu()
                return
            }
            if wasRunning {
                self.runPrivileged(script: "stop.sh", arguments: [], prompt: L("reason.stop"))
            } else {
                self.runPrivileged(script: "install.sh", arguments: [self.dataRoot.path, String(getuid())], prompt: L("reason.start"))
            }
        }
    }

    @objc private func selectStrategy(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        gate.confirm(L("reason.strategy", sender.title)) { [weak self] in
            guard let self else { return }
            do {
                try self.writeState(id, to: self.dataRoot.appendingPathComponent("selected-strategy"))
                self.refreshMenu()
                self.applyIfRunning(prompt: L("reason.strategy", sender.title))
            } catch {
                self.showError(error.localizedDescription)
            }
        }
    }

    /// YouTube WS modes, in the order they appear in the menu. Must match ZM_YTWS_MODES
    /// in Payload/lib.sh; run.sh falls back to the default for anything it does not know.
    static let youTubeWSModes = ["disabled", "ws-disorder", "ws-disorder2", "ws-fake"]
    static let youTubeWSDefault = "ws-disorder"

    @objc private func selectYouTubeWS(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String, Self.youTubeWSModes.contains(mode) else { return }
        let reason = L("reason.ytws", L("ytws.short.\(mode)"))
        gate.confirm(reason) { [weak self] in
            guard let self else { return }
            do {
                try self.writeState(mode, to: self.dataRoot.appendingPathComponent("youtube-ws"))
                self.refreshMenu()
                self.applyIfRunning(prompt: reason)
            } catch {
                self.showError(error.localizedDescription)
            }
        }
    }

    @objc private func selectIPSet(_ sender: NSMenuItem) {
        guard let mode = sender.representedObject as? String else { return }
        gate.confirm(L("reason.ipset", mode)) { [weak self] in
            guard let self else { return }
            do {
                try self.writeState(mode, to: self.dataRoot.appendingPathComponent("ipset-mode"))
                self.refreshMenu()
                self.applyIfRunning(prompt: L("reason.ipset", mode))
            } catch {
                self.showError(error.localizedDescription)
            }
        }
    }

    private func applyIfRunning(prompt: String) {
        if isRunning() {
            runPrivileged(script: "restart.sh", arguments: [], prompt: prompt)
        }
    }

    // MARK: - Custom strategies

    @objc private func openStrategies() {
        if let window = strategiesWindow {
            window.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = StrategiesWindowController(store: strategyStore, validator: strategyValidator, shipped: strategies, payload: payloadURL)
        controller.onSave = { [weak self] strategy, activate, done in
            self?.saveStrategy(strategy, activate: activate, done: done)
        }
        controller.onDelete = { [weak self] id, done in
            self?.deleteStrategy(id, done: done)
        }
        controller.onClose = { [weak self] in
            self?.strategiesWindow = nil
            self?.restoreAccessoryPolicyIfIdle()
        }
        strategiesWindow = controller
        NSApp.setActivationPolicy(.regular)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Both editor windows turn the app into a regular one while open; it goes back to the menu bar only when both are closed.
    private func restoreAccessoryPolicyIfIdle() {
        if rulesWindow == nil && strategiesWindow == nil && presetsWindow == nil && resultsWindow == nil {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private var serviceLog: URL { serviceBase.appendingPathComponent("zapret.log") }

    private func serviceLogSize() -> UInt64 {
        (try? fileManager.attributesOfItem(atPath: serviceLog.path))?[.size] as? UInt64 ?? 0
    }

    /// If the service refused the strategy it falls back to the default one and says so in zapret.log.
    /// Only text written after `offset` counts, so an old message cannot be mistaken for a new one.
    private func strategyRejectionNote(since offset: UInt64) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: serviceLog) else { return nil }
        defer { try? handle.close() }
        let size = serviceLogSize()
        try? handle.seek(toOffset: size >= offset ? offset : 0)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).last { $0.contains("отклонена") || $0.contains("отклонил") }.map(String.init)
    }

    private func saveStrategy(_ strategy: UserStrategy, activate: Bool, done: @escaping (UserStrategy?, String?) -> Void) {
        gate.confirm(L("reason.strategy.save", strategy.name), otherwise: { done(nil, nil) }) { [weak self] in
            guard let self else { return }
            let saved: UserStrategy
            do {
                saved = try self.strategyStore.save(strategy)
                if activate {
                    try self.writeState(saved.id, to: self.dataRoot.appendingPathComponent("selected-strategy"))
                }
            } catch {
                self.showError(error.localizedDescription)
                done(nil, nil)
                return
            }
            self.refreshMenu()
            let selected = self.readState(from: self.dataRoot.appendingPathComponent("selected-strategy"))
            guard selected == saved.id, self.isRunning() else {
                done(saved, activate ? L("strategies.saved.active") : L("strategies.saved"))
                return
            }
            // The running service uses this strategy: restart it so the edit takes effect.
            let logOffset = self.serviceLogSize()
            self.runPrivileged(script: "restart.sh", arguments: [], prompt: L("reason.strategy.save", saved.name)) { [weak self] result in
                switch result {
                case .success:
                    // run.sh writes its verdict a moment after the restart returns.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                        done(saved, self?.strategyRejectionNote(since: logOffset) ?? L("strategies.saved.applied"))
                    }
                case .cancelled:
                    done(saved, L("strategies.saved.cancelled"))
                case .busy:
                    done(saved, L("strategies.saved.busy"))
                case .failure:
                    done(saved, L("strategies.saved.failed"))
                }
            }
        }
    }

    private func deleteStrategy(_ id: String, done: @escaping (Bool) -> Void) {
        gate.confirm(L("reason.strategy.delete"), otherwise: { done(false) }) { [weak self] in
            guard let self else { return }
            do {
                let selectedFile = self.dataRoot.appendingPathComponent("selected-strategy")
                let wasSelected = self.readState(from: selectedFile) == id
                if wasSelected {
                    try self.writeState("general-simple-fake", to: selectedFile)
                }
                try self.strategyStore.delete(id: id)
                self.refreshMenu()
                if wasSelected && self.isRunning() {
                    self.runPrivileged(script: "restart.sh", arguments: [], prompt: L("reason.strategy.delete")) { _ in done(true) }
                } else {
                    done(true)
                }
            } catch {
                self.showError(error.localizedDescription)
                done(false)
            }
        }
    }

    // MARK: - Traffic scope

    /// By default only traffic of regular users goes through the bypass. With this on, processes running as root
    /// (Tailscale, other VPN clients, system daemons) are handled too; the root script reads `proxy-root`.
    @objc private func toggleRootTraffic() {
        let file = dataRoot.appendingPathComponent("proxy-root")
        let enable = readState(from: file) != "1"
        let reason = enable ? L("reason.root.on") : L("reason.root.off")
        gate.confirm(reason) { [weak self] in
            guard let self else { return }
            do {
                try self.writeState(enable ? "1" : "0", to: file)
            } catch {
                self.showError(error.localizedDescription)
                return
            }
            self.refreshMenu()
            self.applyIfRunning(prompt: reason)
        }
    }

    @objc private func openLists() {
        NSWorkspace.shared.open(listsDirectory)
    }

    // MARK: - Rules

    @objc private func openRules() {
        if let window = rulesWindow {
            window.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = RulesWindowController(store: rulesStore)
        controller.onSave = { [weak self] changes, done in
            self?.saveRules(changes, done: done)
        }
        controller.onClose = { [weak self] in
            self?.rulesWindow = nil
            self?.restoreAccessoryPolicyIfIdle()
        }
        rulesWindow = controller
        // An accessory app cannot bring a regular window to the front, so it is a regular app while the window is open.
        NSApp.setActivationPolicy(.regular)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: - Test results

    @objc private func openResults() {
        if let window = resultsWindow {
            window.reload(currentStrategy: readState(from: dataRoot.appendingPathComponent("selected-strategy")))
            window.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let run = TestResults.lastRun(in: stateRoot) else {
            showInformation(L("results.none"))
            return
        }
        let controller = TestResultsWindowController(
            run: run,
            history: TestResults.history(in: stateRoot),
            stateRoot: stateRoot,
            reportURL: stateRoot.appendingPathComponent("strategy-test.txt"),
            currentStrategy: readState(from: dataRoot.appendingPathComponent("selected-strategy"))
        )
        controller.onApply = { [weak self] id, done in
            self?.applyStrategyFromResults(id, done: done)
        }
        controller.onClose = { [weak self] in
            self?.resultsWindow = nil
            self?.restoreAccessoryPolicyIfIdle()
        }
        resultsWindow = controller
        NSApp.setActivationPolicy(.regular)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }


    /// "Файл hosts…": for services blocked by address, where the engine has nothing to work with.
    /// The window checks the candidate addresses and shows the exact text; this side only takes
    /// what the user confirmed there and hands it to the service, which checks it once more.
    @objc private func openHosts() {
        if let window = hostsWindow {
            window.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let table = payloadURL.appendingPathComponent("hosts-candidates.tsv")
        guard let groups = try? Hosts.groups(from: table), !groups.isEmpty else {
            showError(L("hosts.error.table"))
            return
        }
        let controller = HostsWindowController(groups: groups)
        controller.onApply = { [weak self] block, done in
            self?.applyHostsBlock(block, done: done)
        }
        controller.onRemove = { [weak self] done in
            self?.removeHostsBlock(done: done)
        }
        controller.onClose = { [weak self] in
            self?.hostsWindow = nil
            self?.restoreAccessoryPolicyIfIdle()
        }
        hostsWindow = controller
        NSApp.setActivationPolicy(.regular)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The confirmed text goes into the user's own file; root reads it from there (never from a
    /// path the app passes) and refuses anything that is not a pair from the shipped table.
    private func applyHostsBlock(_ block: String, done: @escaping (String?) -> Void) {
        let pending = dataRoot.appendingPathComponent("hosts-pending.txt")
        do {
            try block.write(to: pending, atomically: true, encoding: .utf8)
        } catch {
            showError(error.localizedDescription)
            done(nil)
            return
        }
        gate.confirm(L("reason.hosts"), otherwise: {
            try? FileManager.default.removeItem(at: pending)
            done(nil)
        }) { [weak self] in
            guard let self else { return }
            self.runPrivileged(script: "update-hosts.sh",
                               arguments: ["apply", self.dataRoot.path, String(getuid())],
                               prompt: L("reason.hosts")) { result in
                try? FileManager.default.removeItem(at: pending)
                if case .success = result { done(L("hosts.done")) } else { done(nil) }
            }
        }
    }

    private func removeHostsBlock(done: @escaping (String?) -> Void) {
        gate.confirm(L("reason.hosts.remove"), otherwise: { done(nil) }) { [weak self] in
            self?.runPrivileged(script: "update-hosts.sh",
                                arguments: ["remove"],
                                prompt: L("reason.hosts.remove")) { result in
                if case .success = result { done(L("hosts.removed")) } else { done(nil) }
            }
        }
    }
    /// Switching to a strategy picked in the results window: same path as the tray menu, so one
    /// confirmation covers writing the choice and restarting a running service.
    private func applyStrategyFromResults(_ id: String, done: @escaping (String?) -> Void) {
        let name = strategies.first { $0.id == id }?.name
            ?? userStrategies.first { $0.id == id }?.name ?? id
        let reason = L("reason.strategy", name)
        gate.confirm(reason, otherwise: { done(nil) }) { [weak self] in
            guard let self else { return done(nil) }
            do {
                try self.writeState(id, to: self.dataRoot.appendingPathComponent("selected-strategy"))
                self.refreshMenu()
                self.applyIfRunning(prompt: reason)
                done(L("results.status.applied", name))
            } catch {
                self.showError(error.localizedDescription)
                done(nil)
            }
        }
    }

    // MARK: - App presets

    @objc private func openPresets() {
        if let window = presetsWindow {
            window.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let controller = PresetsWindowController(store: presetStore)
        controller.onSave = { [weak self] ids, done in
            self?.savePresets(ids, done: done)
        }
        controller.onClose = { [weak self] in
            self?.presetsWindow = nil
            self?.restoreAccessoryPolicyIfIdle()
        }
        presetsWindow = controller
        NSApp.setActivationPolicy(.regular)
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Enabling a preset adds its domains to the managed block of the bypass list; one confirmation covers
    /// saving the choice, rewriting the list and applying it to a running service.
    private func savePresets(_ ids: Set<String>, done: @escaping (String?) -> Void) {
        gate.confirm(L("reason.presets"), otherwise: { done(nil) }) { [weak self] in
            guard let self else { return }
            do {
                try self.presetStore.save(ids)
                try self.rulesStore.save(self.rulesStore.load(.bypassDomain), kind: .bypassDomain)
            } catch {
                self.showError(error.localizedDescription)
                done(nil)
                return
            }
            self.rulesWindow?.reload()
            self.applyRules { done($0) }
        }
    }

    /// One confirmation covers writing the lists and applying them to a running service.
    private func saveRules(_ changes: [RuleKind: RuleSet], done: @escaping (String?) -> Void) {
        gate.confirm(L("reason.rules"), otherwise: { done(nil) }) { [weak self] in
            guard let self else { return }
            do {
                for (kind, set) in changes {
                    try self.rulesStore.save(set, kind: kind)
                }
            } catch {
                self.showError(error.localizedDescription)
                done(nil)
                return
            }
            self.applyRules { done($0) }
        }
    }

    /// Reloads the lists in a running service without restarting it (the engine re-reads them on SIGHUP).
    private func applyRules(finished: @escaping (String?) -> Void) {
        guard isRunning() else {
            finished(L("rules.saved.stopped"))
            return
        }
        runPrivileged(script: "reload-lists.sh", arguments: [dataRoot.path, String(getuid())], prompt: L("reason.rules")) { result in
            switch result {
            case .success: finished(L("rules.saved.applied"))
            case .busy: finished(L("rules.saved.busy"))
            case .cancelled: finished(L("rules.saved.cancelled"))
            case .failure: finished(L("rules.saved.failed"))
            }
        }
    }

    @objc private func quickAddRule() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("quickadd.title")
        alert.informativeText = L("quickadd.text")
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for kind in RuleKind.allCases {
            popup.addItem(withTitle: kind.title)
        }
        let field = NSTextField(frame: .zero)
        field.placeholderString = L("quickadd.placeholder")
        let stack = NSStackView(views: [popup, field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 340, height: 58)
        popup.translatesAutoresizingMaskIntoConstraints = false
        field.translatesAutoresizingMaskIntoConstraints = false
        popup.widthAnchor.constraint(equalToConstant: 340).isActive = true
        field.widthAnchor.constraint(equalToConstant: 340).isActive = true
        alert.accessoryView = stack
        alert.addButton(withTitle: L("rules.add"))
        alert.addButton(withTitle: L("gate.cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let kind = RuleKind(rawValue: popup.indexOfSelectedItem) else { return }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = RuleValidator.normalize(text, kind: kind) else {
            showError(L("rules.status.invalid", String(text.prefix(40))))
            return
        }
        var set = rulesStore.load(kind)
        if set.entries.contains(where: { $0.lowercased() == value }) {
            showInformation(L("rules.status.duplicate", value))
            return
        }
        guard set.entries.count < RuleValidator.maxEntries else {
            showError(L("rules.status.limit", RuleValidator.maxEntries))
            return
        }
        set.entries.append(value)
        saveRules([kind: set]) { [weak self] message in
            self?.rulesWindow?.reload()
            if let message { self?.showInformation(L("quickadd.done", value, message)) }
        }
    }

    @objc private func updateListsOnline() {
        gate.confirm(L("reason.lists")) { [weak self] in
            guard let self, !self.updatingLists else { return }
            self.updatingLists = true
            self.refreshMenu()
            let lists = self.listsDirectory
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let summary = try ListsUpdater.update(into: lists)
                    DispatchQueue.main.async { self.finishListsUpdate(summary) }
                } catch {
                    DispatchQueue.main.async {
                        self.updatingLists = false
                        self.refreshMenu()
                        self.showError(L("lists.error.prefix", error.localizedDescription))
                    }
                }
            }
        }
    }

    private func finishListsUpdate(_ summary: [String]) {
        updatingLists = false
        refreshMenu()
        rulesWindow?.reload()
        let report = summary.joined(separator: "\n")
        applyRules { [weak self] message in
            self?.showInformation(L("lists.done", report, message ?? ""))
        }
    }

    // MARK: - Login item, uninstall, about

    @available(macOS 13, *)
    @objc private func toggleLaunchAtLogin() {
        let enable = SMAppService.mainApp.status != .enabled
        gate.confirm(enable ? L("reason.login.on") : L("reason.login.off")) { [weak self] in
            do {
                if enable {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                self?.showError(L("login.error", error.localizedDescription))
            }
            self?.refreshLoginItem()
            self?.refreshMenu()
        }
    }

    @objc private func uninstallService() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("uninstall.title")
        alert.informativeText = L("uninstall.text")
        alert.addButton(withTitle: L("uninstall.confirm"))
        alert.addButton(withTitle: L("gate.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        gate.confirm(L("reason.uninstall")) { [weak self] in
            self?.runPrivileged(script: "uninstall.sh", arguments: [], prompt: L("reason.uninstall")) { result in
                if case .success = result { self?.showInformation(L("uninstall.done")) }
            }
        }
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let credits = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]
        credits.append(NSAttributedString(string: L("about.credits") + "\n", attributes: body))
        for (title, link) in [
            ("zapret — bol-van", "https://github.com/bol-van/zapret"),
            ("zapret-discord-youtube — Flowseal", "https://github.com/Flowseal/zapret-discord-youtube"),
            ("zapret-mac-discord-youtube — Flowseal", "https://github.com/Flowseal/zapret-mac-discord-youtube")
        ] {
            credits.append(NSAttributedString(string: title + "\n", attributes: [.font: NSFont.systemFont(ofSize: 11), .link: URL(string: link)!]))
        }
        credits.append(NSAttributedString(string: "\n" + L("about.license"), attributes: body))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    // MARK: - Version and updates

    private var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var versionTitle: String {
        L("menu.version", currentVersion)
    }

    private func displayVersion(_ version: String) -> String {
        version.first == "v" || version.first == "V" ? String(version.dropFirst()) : version
    }

    private func bundledVersion(_ releaseVersion: String) -> String {
        displayVersion(releaseVersion).split(separator: "-", maxSplits: 1).first.map(String.init) ?? displayVersion(releaseVersion)
    }

    private func checkForUpdate() {
        guard let releaseURL else { return }
        if checkingForUpdate || updating { return }
        checkingForUpdate = true
        let url = URL(string: releaseURL.absoluteString + "?t=\(Int(Date().timeIntervalSince1970 * 1000))&per_page=1")!
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("zapret-mac", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            var release: GitHubRelease?
            var completed = false
            if let response = response as? HTTPURLResponse,
               response.statusCode == 200,
               let data,
               let decoded = try? JSONDecoder().decode([GitHubRelease].self, from: data),
               let latest = decoded.first {
                completed = true
                if latest.assets.contains(where: { self.releaseAssetNames.contains($0.name) }),
                   self.isNewer(latest.tagName, than: self.currentVersion) {
                    release = latest
                }
            }
            DispatchQueue.main.async {
                self.checkingForUpdate = false
                if completed {
                    self.availableRelease = release
                }
                self.refreshMenu()
            }
        }.resume()
    }

    private func isNewer(_ candidate: String, than installed: String) -> Bool {
        bundledVersion(candidate).compare(displayVersion(installed), options: [.numeric, .caseInsensitive]) == .orderedDescending
    }

    @objc private func installUpdate() {
        guard let release = availableRelease,
              let asset = releaseAssetNames.lazy.compactMap({ name in release.assets.first { $0.name == name } }).first,
              !updating else { return }
        let target = Bundle.main.bundleURL.standardizedFileURL
        guard target.pathExtension == "app",
              !target.path.contains("/AppTranslocation/") else {
            showError(L("update.error.location"))
            return
        }
        gate.confirm(L("reason.update", displayVersion(release.tagName))) { [weak self] in
            self?.beginUpdate(release: release, asset: asset, target: target)
        }
    }

    private func beginUpdate(release: GitHubRelease, asset: GitHubReleaseAsset, target: URL) {
        guard !updating, !busy else { return }
        updating = true
        refreshMenu()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let source = self.fileManager.temporaryDirectory.appendingPathComponent("ZapretMac2-\(UUID().uuidString)-\(asset.name)")
            do {
                let arguments = ["-fL", "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "5", "-A", "zapret-mac", "-o", source.path, asset.downloadURL.absoluteString]
                do {
                    try self.runProcess("/usr/bin/curl", arguments: ["--resolve", "release-assets.githubusercontent.com:443:185.199.109.133", "--max-time", "30"] + arguments)
                } catch {
                    try? self.fileManager.removeItem(at: source)
                    try self.runProcess("/usr/bin/curl", arguments: ["--max-time", "120"] + arguments)
                }
                try self.prepareAndLaunchUpdate(source: source, release: release, asset: asset, target: target)
                DispatchQueue.main.async {
                    NSApp.terminate(nil)
                }
            } catch {
                try? self.fileManager.removeItem(at: source)
                DispatchQueue.main.async {
                    self.updating = false
                    self.refreshMenu()
                    if let failure = error as? PrivilegedError, case .cancelled = failure { return }
                    self.showError(error.localizedDescription)
                }
            }
        }
    }

    private func prepareAndLaunchUpdate(source: URL, release: GitHubRelease, asset: GitHubReleaseAsset, target: URL) throws {
        let workRoot = fileManager.temporaryDirectory.appendingPathComponent("ZapretMac2-Update-\(UUID().uuidString)", isDirectory: true)
        let archive = workRoot.appendingPathComponent(asset.name)
        let extracted = workRoot.appendingPathComponent("extracted", isDirectory: true)
        do {
            try fileManager.createDirectory(at: extracted, withIntermediateDirectories: true)
            try fileManager.moveItem(at: source, to: archive)
            try verifyDigest(of: archive, expected: asset.digest)
            if archive.pathExtension.lowercased() == "dmg" {
                try unpackDiskImage(archive, into: extracted)
            } else {
                try runProcess("/usr/bin/ditto", arguments: ["-x", "-k", archive.path, extracted.path])
            }
            let app = extracted.appendingPathComponent("ZapretMac2.app", isDirectory: true)
            try verifyUpdate(app, version: release.tagName)
            let arguments = [
                app.path, target.path, String(ProcessInfo.processInfo.processIdentifier), workRoot.path,
                isRunning() ? "1" : "0", dataRoot.path, String(getuid()), String(getgid())
            ].map(shellQuote).joined(separator: " ")
            // update-app.sh runs from a root-owned copy of the payload and removes that copy when it finishes.
            let command = stagedCommand(
                "/usr/bin/nohup /bin/sh \"$STAGE/update-app.sh\" \(arguments) >/var/log/zapretmac-update.log 2>&1 </dev/null &",
                keepStage: true
            )
            let result = try executePrivileged(command: command, prompt: L("reason.update", displayVersion(release.tagName)))
            guard result.status == 0 else {
                throw NSError(domain: "ZapretMac.Update", code: 2, userInfo: [NSLocalizedDescriptionKey: result.output.isEmpty ? L("update.error.start") : result.output])
            }
        } catch {
            try? fileManager.removeItem(at: workRoot)
            throw error
        }
    }

    private func verifyDigest(of archive: URL, expected: String?) throws {
        guard let expected, expected.hasPrefix("sha256:") else {
            throw NSError(domain: "ZapretMac.Update", code: 5, userInfo: [NSLocalizedDescriptionKey: L("update.error.nodigest")])
        }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual.caseInsensitiveCompare(String(expected.dropFirst(7))) == .orderedSame else {
            throw NSError(domain: "ZapretMac.Update", code: 3, userInfo: [NSLocalizedDescriptionKey: L("update.error.digest")])
        }
    }

    private func verifyUpdate(_ app: URL, version: String) throws {
        guard fileManager.fileExists(atPath: app.path),
              let bundle = Bundle(url: app),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              let bundledVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              displayVersion(bundledVersion) == self.bundledVersion(version) else {
            throw NSError(domain: "ZapretMac.Update", code: 4, userInfo: [NSLocalizedDescriptionKey: L("update.error.version")])
        }
        try runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", app.path])
        let executable = app.appendingPathComponent("Contents/MacOS/ZapretMac2")
        // Two separate calls: lipo on macOS 27 rejects several architectures in one -verify_arch.
        try runProcess("/usr/bin/lipo", arguments: [executable.path, "-verify_arch", "x86_64"])
        try runProcess("/usr/bin/lipo", arguments: [executable.path, "-verify_arch", "arm64"])
    }

    /// Достаёт приложение из образа: монтирует только для чтения и без показа в Finder,
    /// копирует и обязательно отцепляет — иначе смонтированный том останется висеть.
    private func unpackDiskImage(_ image: URL, into directory: URL) throws {
        let mount = directory.deletingLastPathComponent().appendingPathComponent("mount", isDirectory: true)
        try fileManager.createDirectory(at: mount, withIntermediateDirectories: true)
        try runProcess("/usr/bin/hdiutil", arguments: [
            "attach", image.path, "-nobrowse", "-readonly", "-noverify", "-mountpoint", mount.path
        ])
        defer { try? runProcess("/usr/bin/hdiutil", arguments: ["detach", mount.path, "-force"]) }
        let app = mount.appendingPathComponent("ZapretMac2.app", isDirectory: true)
        guard fileManager.fileExists(atPath: app.path) else {
            throw NSError(domain: "ZapretMac.Update", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: L("update.error.image")])
        }
        try runProcess("/usr/bin/ditto", arguments: [app.path, directory.appendingPathComponent("ZapretMac2.app").path])
    }

    private func runProcess(_ path: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "ZapretMac.Update", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: message?.isEmpty == false ? message! : L("update.error.check")])
        }
    }

    private func showPendingUpdateError() {
        let file = dataRoot.appendingPathComponent("update-error")
        guard let message = try? String(contentsOf: file, encoding: .utf8), !message.isEmpty else { return }
        try? fileManager.removeItem(at: file)
        showError(message)
    }

    // MARK: - Strategy test

    @objc private func testStrategies() {
        let cancel = dataRoot.appendingPathComponent("strategy-test-cancel")
        if testing {
            do {
                try Data().write(to: cancel, options: .atomic)
                cancellingTest = true
                refreshMenu()
            } catch {
                showError(error.localizedDescription)
            }
            return
        }
        // With confirmation on, the Touch ID sheet is the confirmation; the menu item itself turns
        // into "Остановить — …" once the test is running.
        if !gate.isEnabled {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L("test.title")
            alert.informativeText = L("test.text")
            alert.addButton(withTitle: L("test.run"))
            alert.addButton(withTitle: L("gate.cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        gate.confirm(L("reason.test")) { [weak self] in
            self?.beginStrategyTest(cancel: cancel)
        }
    }

    private func beginStrategyTest(cancel: URL) {
        let report = stateRoot.appendingPathComponent("strategy-test.txt")
        let startedAt = Date()
        try? fileManager.removeItem(at: cancel)
        testing = true
        cancellingTest = false
        runPrivileged(
            script: "test-strategies.sh",
            arguments: [dataRoot.path, String(getuid()), String(getgid())],
            prompt: L("reason.test")
        ) { [weak self] result in
            guard let self else { return }
            let wasCancelled = self.cancellingTest
            self.testing = false
            self.cancellingTest = false
            try? self.fileManager.removeItem(at: cancel)
            self.refreshMenu()
            guard case .success = result else { return }
            if wasCancelled {
                self.showInformation(L("test.cancelled"))
                return
            }
            let modified = (try? self.fileManager.attributesOfItem(atPath: report.path))?[.modificationDate] as? Date
            guard let modified, modified >= startedAt.addingTimeInterval(-2),
                  let text = try? String(contentsOf: report, encoding: .utf8) else {
                self.showError(L("test.noreport"))
                return
            }
            let best = text.split(whereSeparator: \.isNewline)
                .first { $0.hasPrefix("Лучшая:") }
                .map(String.init) ?? L("test.done")
            self.refreshMenu()
            // the ranked list is more useful than the raw report; the report is one button away
            if TestResults.lastRun(in: self.stateRoot) != nil {
                self.openResults()
                self.resultsWindow?.reload(currentStrategy: self.readState(from: self.dataRoot.appendingPathComponent("selected-strategy")))
            } else {
                NSWorkspace.shared.open(report)
            }
            self.showInformation(best)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Privileged execution

    /// Scripts that stop or reload an installed service run from its root-owned copy; everything else
    /// (and these too, when nothing is installed) runs from a fresh root-owned copy of the payload.
    private func privilegedCommand(script: String, arguments: [String]) -> String {
        let quoted = arguments.map(shellQuote).joined(separator: " ")
        let staged = stagedCommand("/bin/sh \"$STAGE/\(script)\" \(quoted)")
        guard script == "stop.sh" || script == "restart.sh" else { return staged }
        let installed = shellQuote(serviceBase.appendingPathComponent(script).path)
        return "if [ -f \(installed) ]; then /bin/sh \(installed); else \(staged); fi"
    }

    /// Copies the payload into a root-owned directory inside the privileged shell, so root never runs
    /// anything from a location the user can modify.
    private func stagedCommand(_ body: String, keepStage: Bool = false) -> String {
        let cleanup = keepStage ? "" : "trap '/bin/rm -rf \"$STAGE\"' EXIT; "
        return "( STAGE=$(/usr/bin/mktemp -d /var/db/zapretmac-stage.XXXXXX) || exit 1; \(cleanup)"
            + "/usr/bin/ditto \(shellQuote(payloadURL.path)) \"$STAGE\" "
            + "&& /usr/sbin/chown -R root:wheel \"$STAGE\" && /bin/chmod -R go-w \"$STAGE\" "
            + "|| { /bin/rm -rf \"$STAGE\"; exit 1; }; \(body) )"
    }

    private func runPrivileged(script: String, arguments: [String], prompt: String, completion: ((PrivilegedResult) -> Void)? = nil) {
        if busy || updating {
            completion?(.busy)
            return
        }
        busy = true
        refreshMenu()
        let command = privilegedCommand(script: script, arguments: arguments)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var result = PrivilegedResult.success
            do {
                let outcome = try self.executePrivileged(command: "( \(command) ) 2>&1", prompt: L("auth.prompt", prompt))
                if outcome.status != 0 {
                    var failure = outcome.output.isEmpty ? L("error.operation") : outcome.output
                    let diagnostics = self.serviceDiagnostics()
                    if !diagnostics.isEmpty {
                        failure += "\n\n" + diagnostics
                    }
                    result = .failure(failure)
                }
            } catch PrivilegedError.cancelled {
                result = .cancelled
            } catch {
                result = .failure(error.localizedDescription)
            }
            DispatchQueue.main.async {
                self.busy = false
                self.refreshMenu()
                if case .failure(let message) = result { self.showError(message) }
                completion?(result)
            }
        }
    }

    private func resetAuthorization() {
        if let authorization {
            AuthorizationFree(authorization, [.destroyRights])
        }
        authorization = nil
    }

    /// Makes sure the cached authorization still holds the admin right (it expires after about five
    /// minutes), asking for the password with a descriptive prompt when it does not.
    private func obtainAuthorization(prompt: String) throws -> AuthorizationRef {
        if authorization == nil {
            var created: AuthorizationRef?
            let status = AuthorizationCreate(nil, nil, [], &created)
            guard status == errAuthorizationSuccess, let created else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
            authorization = created
        }
        guard let auth = authorization else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errAuthorizationInvalidRef)) }
        let status: OSStatus = kAuthorizationRightExecute.withCString { rightName in
            kAuthorizationEnvironmentPrompt.withCString { promptName in
                prompt.withCString { promptText in
                    var right = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
                    var promptItem = AuthorizationItem(name: promptName, valueLength: strlen(promptText), value: UnsafeMutableRawPointer(mutating: promptText), flags: 0)
                    return withUnsafeMutablePointer(to: &right) { rightPointer in
                        withUnsafeMutablePointer(to: &promptItem) { promptPointer in
                            var rights = AuthorizationRights(count: 1, items: rightPointer)
                            var environment = AuthorizationEnvironment(count: 1, items: promptPointer)
                            return AuthorizationCopyRights(auth, &rights, &environment, [.interactionAllowed, .extendRights], nil)
                        }
                    }
                }
            }
        }
        if status == errAuthorizationCanceled { throw PrivilegedError.cancelled }
        guard status == errAuthorizationSuccess else {
            resetAuthorization()
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return auth
    }

    private func executePrivileged(command: String, prompt: String) throws -> (status: Int32, output: String) {
        privilegedLock.lock()
        defer { privilegedLock.unlock() }
        let auth = try obtainAuthorization(prompt: prompt)
        let arguments = calloc(3, MemoryLayout<UnsafeMutablePointer<CChar>>.stride)!
            .bindMemory(to: UnsafeMutablePointer<CChar>.self, capacity: 3)
        arguments[0] = strdup("-c")!
        let marker = "ZAPRET_EXIT_STATUS="
        let wrappedCommand = command + "\nresult=$?\nprintf '\\n" + marker + "%d\\n' \"$result\""
        arguments[1] = strdup(wrappedCommand)!
        defer {
            free(arguments[0])
            free(arguments[1])
            free(arguments)
        }
        var pipe: UnsafeMutablePointer<FILE>?
        let executeStatus = "/bin/sh".withCString {
            executeWithPrivileges(auth, $0, [], arguments, &pipe)
        }
        guard executeStatus == errAuthorizationSuccess, let pipe else {
            resetAuthorization()
            throw executeStatus == errAuthorizationCanceled ? PrivilegedError.cancelled : NSError(domain: NSOSStatusErrorDomain, code: Int(executeStatus))
        }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = fread(&buffer, 1, buffer.count, pipe)
            if count == 0 { break }
            output.append(buffer, count: count)
        }
        fclose(pipe)
        var text = String(data: output, encoding: .utf8) ?? ""
        guard let range = text.range(of: marker, options: .backwards) else { return (1, text) }
        let statusText = text[range.upperBound...].prefix { $0.isNumber }
        let exitStatus = Int32(statusText) ?? 1
        text.removeSubrange(range.lowerBound...)
        return (exitStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func serviceDiagnostics() -> String {
        for name in ["engine.log", "zapret.log"] {
            let url = serviceBase.appendingPathComponent(name)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let lines = text.split(whereSeparator: \.isNewline).suffix(18)
                if !lines.isEmpty { return lines.joined(separator: "\n") }
            }
        }
        return ""
    }

    private func showError(_ message: String) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = L("app.name")
            alert.informativeText = message
            alert.runModal()
        }
    }

    private func showInformation(_ message: String) {
        DispatchQueue.main.async {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L("app.name")
            alert.informativeText = message
            alert.runModal()
        }
    }
}
