import AppKit

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var onKey: ((NSEvent) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
    /// ⌘. arrives here. It dismisses like Escape, so speech and a pending capture end too.
    override func cancelOperation(_ sender: Any?) { (windowController as? FloatingPanelController)?.dismiss() }
}

final class FloatingPanelController: NSWindowController, NSWindowDelegate {
    static let standardSize = NSSize(width: 640, height: 448)
    let reader: ReaderController
    /// Newer text or a dismissal: a selection still on its way must not arrive anymore.
    var onSupersede: (() -> Void)?
    private var dismissWork: DispatchWorkItem?
    private var keyMonitor: Any?
    private var sleepObserver: NSObjectProtocol?
    private let preferences: UserDefaults
    private let workspace: NotificationCenter
    private var presentation = 0
    private var isPlacing = false
    var dismissAfterPlayback: Bool {
        get { preferences.bool(forKey: "native.dismissAfterPlayback") }
        set {
            preferences.set(newValue, forKey: "native.dismissAfterPlayback")
            cancelDismissal()
            if newValue, reader.speech.state == .finished { scheduleDismissal() }
        }
    }
    private weak var sourceApplication: NSRunningApplication?

    init(preferences: UserDefaults = .standard, speech: SpeechController? = nil, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.preferences = preferences; self.workspace = workspace
        reader = ReaderController(preferences: preferences, speech: speech)
        let panel = FloatingPanel(contentRect: NSRect(origin: .zero, size: Self.standardSize), styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
        panel.title = "Spokn"; panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isMovableByWindowBackground = true; panel.isReleasedWhenClosed = false
        // Spokn moves the panel itself; a second system animation would fight it.
        panel.animationBehavior = .none
        super.init(window: panel)
        panel.contentViewController = reader
        panel.minSize = NSSize(width: 420, height: 280); panel.maxSize = NSSize(width: 960, height: 900)
        panel.setContentSize(Self.standardSize)
        panel.delegate = self
        reader.onDismiss = { [weak self] in self?.dismiss() }
        reader.onPaste = { [weak self] in self?.paste() }
        reader.onInteraction = { [weak self] in self?.cancelDismissal() }
        reader.onFinish = { [weak self] in self?.scheduleDismissal() }
        panel.onKey = { [weak self] in self?.handleKey($0) ?? false }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            return self.handleKey(event) ? nil : event
        }
        // Nobody wants their selection read aloud to a room when the lid opens again.
        sleepObserver = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSupersede?(); self?.reader.speech.pauseForSystem() }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    isolated deinit {
        dismissWork?.cancel()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let sleepObserver { workspace.removeObserver(sleepObserver) }
    }

    // MARK: Showing
    func show() {
        cancelDismissal()
        reader.refreshEnvironment()
        if let frontmost = NSWorkspace.shared.frontmostApplication, frontmost.bundleIdentifier != Bundle.main.bundleIdentifier { sourceApplication = frontmost }
        guard let window else { return }
        presentation += 1
        let appearing = !window.isVisible || window.alphaValue < 1
        if !window.isVisible { place() }
        guard appearing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.alphaValue = 1; bringForward(); return
        }
        window.alphaValue = 0
        bringForward()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.13; window.animator().alphaValue = 1 }
        if let layer = reader.view.layer {
            let rise = CASpringAnimation(keyPath: "transform.translation.y")
            rise.mass = 1; rise.stiffness = 1225; rise.damping = 70
            rise.fromValue = layer.contentsAreFlipped() ? 6 : -6; rise.toValue = 0; rise.duration = 0.21
            layer.add(rise, forKey: "appear")
        }
    }
    private func bringForward() {
        window?.makeKeyAndOrderFront(nil); window?.makeFirstResponder(reader.textView)
    }
    /// Beside the work on first use, afterwards wherever the reader left it on that display.
    private func place() {
        guard let window, let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main else { return }
        isPlacing = true; defer { isPlacing = false }
        let visible = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        var frame = preferences.string(forKey: Self.frameKey(screen)).map(NSRectFromString) ?? .zero
        if frame.width < 100 || frame.height < 100 {
            frame.size = Self.standardSize
            frame.origin = NSPoint(x: visible.maxX - 8 - frame.width, y: visible.midY - frame.height / 2)
        }
        window.setFrame(Self.fit(frame, in: visible), display: true)
    }
    static func fit(_ frame: NSRect, in visible: NSRect) -> NSRect {
        let size = NSSize(width: min(frame.width, visible.width), height: min(frame.height, visible.height))
        return NSRect(x: min(max(frame.minX, visible.minX), visible.maxX - size.width), y: min(max(frame.minY, visible.minY), visible.maxY - size.height), width: size.width, height: size.height)
    }
    private static func frameKey(_ screen: NSScreen) -> String {
        let number = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID ?? 0
        let id = CGDisplayCreateUUIDFromDisplayID(number).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
        return "native.frame.\(id ?? "main")"
    }
    private func rememberFrame() {
        guard !isPlacing, let window, window.isVisible, let screen = window.screen else { return }
        preferences.set(NSStringFromRect(window.frame), forKey: Self.frameKey(screen))
    }
    func windowDidMove(_ notification: Notification) { rememberFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { rememberFrame() }
    func windowDidChangeScreen(_ notification: Notification) {
        guard let window, window.isVisible, let screen = window.screen, !isPlacing else { return }
        let fitted = Self.fit(window.frame, in: screen.visibleFrame)
        if fitted.size != window.frame.size { window.setFrame(fitted, display: true) }
    }

    func receive(_ capture: CapturedText) {
        onSupersede?()
        guard capture.content.length <= 100_000 else { showMessage("That's a long passage. Select up to 100,000 characters at a time."); return }
        guard !capture.content.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { showMessage("Your clipboard is empty. Copy a passage, then press ⌘V."); return }
        // Fill the page before it appears, so it never shows the previous text.
        if window?.isVisible == true { show(); reader.load(capture) } else { reader.load(capture); show() }
    }
    func showMessage(_ message: String) { reader.showWelcome(message: message); show() }
    func paste(from board: NSPasteboard = .general) {
        guard let capture = MacIntegration.clipboard(from: board) else { onSupersede?(); showMessage("Copy a passage, then press ⌘V to start listening."); return }
        receive(capture)
    }
    func dismiss() {
        onSupersede?(); cancelDismissal(); reader.speech.stop(); hide()
        // Nonactivating panels normally leave source focus intact; restore only if needed.
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Bundle.main.bundleIdentifier { sourceApplication?.activate() }
    }
    private func hide() {
        guard let window, window.isVisible else { return }
        _ = reader.dismissPopover()
        presentation += 1
        let shown = presentation
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { window.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({
            $0.duration = 0.1; $0.timingFunction = CAMediaTimingFunction(name: .easeIn); window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Reopened while fading: the newer presentation wins.
                guard let self, self.presentation == shown else { return }
                self.window?.orderOut(nil); self.window?.alphaValue = 1
            }
        })
    }
    private func cancelDismissal() { dismissWork?.cancel(); dismissWork = nil }
    private func scheduleDismissal() {
        cancelDismissal()
        guard dismissAfterPlayback else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.dismissAfterPlayback, self.reader.speech.state == .finished else { return }
            self.hide()
        }
        // An offer takes a moment to read.
        dismissWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + (reader.speech.offerAfterReading == nil ? 1.2 : 4), execute: work)
    }

    // MARK: Keys
    func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53 { if !reader.dismissPopover() { dismiss() }; return true }
        if modifiers.contains(.command), modifiers.isDisjoint(with: [.control, .option]) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "v" where modifiers.contains(.shift): reader.showVoices()
            case "v": paste()
            case "r": reader.showSpeed()
            case "l": reader.followVoice()
            case "+", "=": reader.setZoom(reader.zoom + 0.1)
            case "-": reader.setZoom(reader.zoom - 0.1)
            case "0": reader.setZoom(1)
            default: return false
            }
            return true
        }
        // A modified arrow extends the selection. Never treat it as a sentence jump.
        guard modifiers.isEmpty else { return false }
        if event.keyCode == 49, let button = window?.firstResponder as? NSButton, button !== reader.strip.play { return false }
        switch event.keyCode {
        case 49: reader.toggle(); return true
        case 123: reader.back(); return true
        case 124: reader.forward(); return true
        default: return false
        }
    }
}
