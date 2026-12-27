import AppKit
@preconcurrency import ApplicationServices
import Carbon

struct CapturedText {
    let content: NSAttributedString
    let source: String
}

final class MacIntegration {
    var onCapture: ((Result<CapturedText, Error>) -> Void)?
    private var captureTask: Task<Void, Never>?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var lastExternalApplication: NSRunningApplication?
    private(set) var shortcutRegistered = false
    init() {
        rememberSource(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            // Carbon delivers application events on the main event loop.
            MainActor.assumeIsolated {
                Unmanaged<MacIntegration>.fromOpaque(context).takeUnretainedValue().capture()
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: OSType(0x53504F4B), id: 1)
        shortcutRegistered = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(cmdKey | shiftKey), id, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }
    isolated deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        captureTask?.cancel()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
    static var accessibilityEnabled: Bool { AXIsProcessTrusted() }
    @objc private func applicationActivated(_ notification: Notification) {
        rememberSource(notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }
    private func rememberSource(_ application: NSRunningApplication?) {
        guard let application, Self.isExternalSource(application) else { return }
        lastExternalApplication = application
    }
    static func isExternalSource(_ application: NSRunningApplication) -> Bool {
        application.processIdentifier != ProcessInfo.processInfo.processIdentifier && application.activationPolicy == .regular
    }
    static func openVoices() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?SpokenContent") { NSWorkspace.shared.open(url) }
    }
    static func openAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
    nonisolated struct CaptureError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    func capture() {
        // Keep the source app in front until capture completes. Showing our panel
        // first steals the focused accessibility element and the Copy destination.
        guard captureTask == nil else { return }
        guard Self.accessibilityEnabled else {
            onCapture?(.failure(CaptureError(message: "Spokn needs permission to read your highlighted text. Click Enable Selection Access below, enable Spokn, then return to your text and press ⌘⇧S. You can also paste here with ⌘V."))); return
        }
        // Launchers such as Keywink are accessory apps that can still be frontmost when
        // they open spokn://read-selection; the selection lives in the last regular app.
        let frontmost = NSWorkspace.shared.frontmostApplication
        let source = frontmost.flatMap { Self.isExternalSource($0) ? $0 : nil } ?? lastExternalApplication
        guard let source, !source.isTerminated else { failSelection(); return }
        // Browser accessibility selections can flatten block boundaries ("end.Next")
        // even when Copy supplies faithful HTML. Keep AX as a fallback only.
        let accessibilityContent = Self.accessibilitySelection(pid: source.processIdentifier)
        captureTask = Task { [weak self] in
            defer { self?.captureTask = nil }
            do {
                // Spokn's menu or a launcher may be in front; bring the source back before Copy.
                if NSWorkspace.shared.frontmostApplication?.processIdentifier != source.processIdentifier {
                    source.activate(options: [])
                    for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != source.processIdentifier {
                        try await Task.sleep(for: .milliseconds(25))
                    }
                }
                // Do not synthesize Copy while the user is still holding ⌘⇧S.
                for _ in 0..<60 {
                    try Task.checkCancellation()
                    if NSEvent.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty { break }
                    try await Task.sleep(for: .milliseconds(25))
                }
                guard NSEvent.modifierFlags.intersection([.command, .shift, .control, .option]).isEmpty,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier else {
                    self?.failSelection(); return
                }
                let content = try await Self.copySelection(from: .general) {
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier,
                          let eventSource = CGEventSource(stateID: .privateState),
                          let down = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
                          let up = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else { return }
                    down.flags = .maskCommand; up.flags = .maskCommand
                    down.postToPid(source.processIdentifier); up.postToPid(source.processIdentifier)
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier,
                      let content = Self.preferredSelection(copied: content, accessibility: accessibilityContent) else { self?.failSelection(); return }
                self?.onCapture?(.success(CapturedText(content: content, source: source.localizedName ?? "Selected text")))
            } catch is CancellationError {
                // Dismissal or a newer request must never replay old clipboard text.
            } catch { self?.failSelection() }
        }
    }
    func cancelCapture() { captureTask?.cancel() }

    static func preferredSelection(copied: NSAttributedString?, accessibility: NSAttributedString?) -> NSAttributedString? {
        if let copied, !copied.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return copied }
        return accessibility
    }

    static func accessibilitySelection(pid: pid_t) -> NSAttributedString? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.4)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.4)
        var value: CFTypeRef?
        var selection: CFTypeRef?
        var rich: CFTypeRef?
        var text: String?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success {
            text = value as? String
        }
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selection) == .success,
           let selection, CFGetTypeID(selection) == AXValueGetTypeID() {
            if AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString, selection, &rich) == .success,
               let attributed = rich as? NSAttributedString,
               !attributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               text == nil || text == attributed.string { return attributed }
            // Some native editors expose the selection range but no selected-text attribute.
            var range = CFRange()
            if (text == nil || text?.isEmpty == true),
               AXValueGetValue(selection as! AXValue, .cfRange, &range),
               AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
               let full = value as? String {
                text = selectedSubstring(full, range: NSRange(location: range.location, length: range.length))
            }
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return NSAttributedString(string: text)
    }
    static func selectedSubstring(_ text: String, range: NSRange) -> String? {
        let string = text as NSString
        guard range.location >= 0, range.length > 0, range.location <= string.length,
              range.length <= string.length - range.location else { return nil }
        return string.substring(with: range)
    }

    /// Snapshot every clipboard representation before Copy and restore it only if
    /// the clipboard still contains the result we consumed. Never read stale text.
    static func copySelection(from board: NSPasteboard, sendCopy: () -> Void) async throws -> NSAttributedString? {
        var saved: [NSPasteboardItem] = []
        var bytes = 0
        let before = board.changeCount
        for item in board.pasteboardItems ?? [] {
            let snapshot = NSPasteboardItem()
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                bytes += data.count
                guard bytes <= 32_000_000 else { return nil }
                snapshot.setData(data, forType: type)
            }
            saved.append(snapshot)
        }
        guard board.changeCount == before else { return nil }
        var consumed: Int?
        defer {
            if let consumed, board.changeCount == consumed {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        sendCopy()
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(25))
            guard board.changeCount != before else { continue }
            let changed = board.changeCount
            consumed = changed
            // Copy may publish multiple formats in successive writes.
            try await Task.sleep(for: .milliseconds(50))
            guard board.changeCount == changed else { continue }
            consumed = changed
            return clipboard(from: board)?.content
        }
        return nil
    }
    private func failSelection() {
        onCapture?(.failure(CaptureError(message: "No selected text was received. Highlight a passage in the source app and press ⌘⇧S again. You can also copy it and paste here with ⌘V.")))
    }
    static func richHTML(_ data: Data) -> NSAttributedString? { HTMLText.attributedString(data) }

    /// Picks the flavour that shows the source best. Browsers and the apps built on them describe
    /// their page as HTML with computed styles. Native apps such as Notes, Pages and Word write
    /// rich text themselves, and their HTML, if any, is the poorer copy.
    static func clipboard(from board: NSPasteboard = .general) -> CapturedText? {
        func captured(_ content: NSAttributedString?) -> CapturedText? {
            guard let content, content.string.contains(where: { !$0.isWhitespace && $0 != "\u{FFFC}" }) else { return nil }
            return CapturedText(content: content, source: "Clipboard")
        }
        func rich(_ type: NSPasteboard.PasteboardType, _ kind: NSAttributedString.DocumentType) -> CapturedText? {
            guard let data = board.data(forType: type), data.count <= 32_000_000 else { return nil }
            return captured(TextFormatting.richText(data, type: kind))
        }
        // Safari and Mail add a web archive, which also holds the page's pictures.
        if let data = board.data(forType: NSPasteboard.PasteboardType("com.apple.webarchive")), data.count <= 32_000_000,
           let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let page = archive["WebMainResource"] as? [String: Any], page["WebResourceMIMEType"] as? String == "text/html",
           let html = page["WebResourceData"] as? Data {
            var images: [String: Data] = [:]
            for resource in archive["WebSubresources"] as? [[String: Any]] ?? [] {
                if let address = resource["WebResourceURL"] as? String, let data = resource["WebResourceData"] as? Data { images[address] = data }
            }
            if let copy = captured(HTMLText.attributedString(html, images: images)) { return copy }
        }
        if let copy = rich(.rtfd, .rtfd) ?? rich(.rtf, .rtf) { return copy }
        if let data = board.data(forType: .html), let copy = captured(HTMLText.attributedString(data)) { return copy }
        guard let plain = board.string(forType: .string) else { return nil }
        return CapturedText(content: NSAttributedString(string: plain), source: "Clipboard")
    }
}
