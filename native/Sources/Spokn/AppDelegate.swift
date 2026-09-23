import AppKit
import ServiceManagement
import Sparkle

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let releasesURL = URL(string: "https://github.com/niklas-heer/spokn-tts/releases")!
    private static let launchAtLoginKey = "launchAtLogin"
    private var panel: FloatingPanelController!
    private var integration: MacIntegration!
    private var status: NSStatusItem!
    private var updater: SPUStandardUpdaterController?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           let other = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            other.activate(); NSApp.terminate(nil); return
        }
        NSApp.setActivationPolicy(.accessory)
        panel = FloatingPanelController()
        integration = MacIntegration()
        integration.onCapture = { [weak self] result in
            switch result {
            case .success(let capture): self?.panel.receive(capture)
            case .failure(let error): self?.panel.showMessage(error.localizedDescription)
            }
        }
        if UpdateFeed.isConfigured(Bundle.main.infoDictionary ?? [:]) {
            updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        }
        registerLaunchAtLoginIfWanted()
        let menu = NSMenu()
        menu.delegate = self
        add("Show Spokn", action: #selector(show), to: menu)
        add("Read Selection    ⌘⇧S", action: #selector(capture), to: menu)
        add("Paste and Read", action: #selector(paste), to: menu)
        add("Play / Pause", action: #selector(toggle), to: menu)
        add("Stop and Dismiss", action: #selector(stop), to: menu)
        menu.addItem(.separator())
        add("Hide After Playback", action: #selector(toggleAutoDismiss(_:)), to: menu)
        add("Launch at Login", action: #selector(toggleLaunchAtLogin(_:)), to: menu)
        menu.addItem(.separator())
        add("Allow Selection Access…", action: #selector(accessibility), to: menu)
        add("Download System Voices…", action: #selector(voices), to: menu)
        add(updater == nil ? "Spokn Releases…" : "Check for Updates…", action: #selector(checkForUpdates), to: menu)
        menu.addItem(.separator())
        add("Quit Spokn", action: #selector(quit), to: menu, key: "q")
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = Design.symbol("waveform", "Spokn")
        status.menu = menu
        let main = NSMenu(); let application = NSMenuItem()
        let applicationMenu = menu.copy() as? NSMenu; applicationMenu?.delegate = self
        application.submenu = applicationMenu; main.addItem(application)
        let edit = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        add("Paste and Read", action: #selector(paste), to: editMenu, key: "v")
        edit.submenu = editMenu; main.addItem(edit); NSApp.mainMenu = main
        if !integration.shortcutRegistered {
            panel.showMessage("⌘⇧S is already in use. Free it in the other app, then restart Spokn. You can paste here or use Read Selection in the menu bar.")
        } else { panel.show() }
        panel.reader.speech.warmLastVoice()
    }
    private func add(_ title: String, action: Selector, to menu: NSMenu, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key); item.target = self; menu.addItem(item)
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            switch item.action {
            case #selector(toggleAutoDismiss(_:)): item.state = panel.dismissAfterPlayback ? .on : .off
            case #selector(toggleLaunchAtLogin(_:)): item.state = launchesAtLogin ? .on : .off
            default: break
            }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { panel?.show(); return false }
    func applicationWillTerminate(_ notification: Notification) { panel?.reader.speech.stop() }

    // MARK: - spokn:// automation
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { if let action = Automation.parse(url) { perform(action) } }
    }
    func perform(_ action: Automation.Action) {
        switch action {
        case .readSelection: integration.capture()
        case .read(let text): panel.receive(CapturedText(content: NSAttributedString(string: text), source: "Automation"))
        case .paste: panel.paste()
        case .toggle: panel.reader.toggle()
        case .stop: integration.cancelCapture(); panel.dismiss()
        case .show: panel.show()
        case .checkForUpdates: checkForUpdates()
        case .unknown(let command):
            panel.showMessage("Spokn doesn't know the command “\(command)”. Use spokn:// with \(Automation.commands.joined(separator: ", ")).")
        }
    }

    // MARK: - Launch at login
    private var launchesAtLogin: Bool { SMAppService.mainApp.status == .enabled }
    /// Existing installs stored `launchAtLogin`; a fresh install starts at login too so ⌘⇧S is always available.
    private func registerLaunchAtLoginIfWanted() {
        let preferences = UserDefaults.standard
        let wanted = preferences.object(forKey: Self.launchAtLoginKey) == nil || preferences.bool(forKey: Self.launchAtLoginKey)
        guard wanted, Bundle.main.bundleURL.path.hasPrefix("/Applications/"), SMAppService.mainApp.status == .notRegistered else { return }
        try? SMAppService.mainApp.register()
        preferences.set(true, forKey: Self.launchAtLoginKey)
    }
    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            if launchesAtLogin { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
            UserDefaults.standard.set(launchesAtLogin, forKey: Self.launchAtLoginKey)
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            panel.showMessage("Spokn couldn't change Launch at Login: \(error.localizedDescription)")
        }
    }

    // MARK: - Menu actions
    @objc private func show() { panel.show() }
    @objc private func capture() { integration.capture() }
    @objc private func paste() { panel.paste() }
    @objc private func toggle() { panel.reader.toggle() }
    @objc private func stop() { integration.cancelCapture(); panel.dismiss() }
    @objc private func toggleAutoDismiss(_ sender: NSMenuItem) { panel.dismissAfterPlayback.toggle() }
    @objc private func accessibility() { MacIntegration.openAccessibility() }
    @objc private func voices() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent") { NSWorkspace.shared.open(url) }
    }
    @objc private func checkForUpdates() {
        if let updater { updater.checkForUpdates(nil) } else { NSWorkspace.shared.open(Self.releasesURL) }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
