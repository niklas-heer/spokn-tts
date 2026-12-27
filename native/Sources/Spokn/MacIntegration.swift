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
    init(registersShortcut: Bool = true) {
        rememberSource(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(applicationActivated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        guard registersShortcut else { return }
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
        guard Self.accessibilityEnabled else {
            onCapture?(.failure(CaptureError(message: "Spokn needs permission to read your highlighted text. Click Enable Selection Access below, enable Spokn, then return to your text and press ⌘⇧S. You can also paste here with ⌘V."))); return
        }
        // Launchers such as Keywink are accessory apps that can still be frontmost when
        // they open spokn://read-selection; the selection lives in the last regular app.
        let frontmost = NSWorkspace.shared.frontmostApplication
        let source = frontmost.flatMap { Self.isExternalSource($0) ? $0 : nil } ?? lastExternalApplication
        guard let source, !source.isTerminated else { cancelCapture(); failSelection(); return }
        // Browser accessibility selections can flatten block boundaries ("end.Next")
        // even when Copy supplies faithful HTML. Keep AX as a fallback only.
        let accessibilityContent = Self.accessibilitySelection(pid: source.processIdentifier)
        request(from: source.localizedName ?? "Selected text") {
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
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier else { return nil }
            let copied = try await Self.copySelection(from: .general, userCopies: Self.userCopies, expected: accessibilityContent?.string) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier,
                      let eventSource = CGEventSource(stateID: .privateState),
                      let down = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
                      let up = CGEvent(keyboardEventSource: eventSource, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else { return }
                down.flags = .maskCommand; up.flags = .maskCommand
                down.postToPid(source.processIdentifier); up.postToPid(source.processIdentifier)
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == source.processIdentifier else { return nil }
            return Self.preferredSelection(copied: copied, accessibility: accessibilityContent)
        }
    }
    /// Only the newest request may answer, and only until something newer cancels it.
    func request(from source: String, select: @escaping @MainActor () async throws -> NSAttributedString?) {
        let previous = captureTask
        previous?.cancel()
        captureTask = Task { [weak self] in
            // The previous request puts the clipboard back first. Its selection must not be saved as the user's.
            await previous?.value
            do {
                try Task.checkCancellation()
                let content = try await select()
                try Task.checkCancellation()
                guard let content else { self?.failSelection(); return }
                self?.onCapture?(.success(CapturedText(content: content, source: source)))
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
    /// Once Copy is sent it can't be taken back, so a cancelled capture still waits for it and cleans up.
    static func copySelection(from board: NSPasteboard, userCopies: () -> Bool = { false }, expected: String? = nil, sendCopy: () -> Void) async throws -> NSAttributedString? {
        try Task.checkCancellation()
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
        var userCopied = false
        defer {
            if let consumed, !userCopied, board.changeCount == consumed {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        sendCopy()
        let sent = ContinuousClock.now
        for _ in 0..<40 {
            await uninterruptedSleep(25)
            userCopied = userCopied || userCopies()
            guard board.changeCount != before else { continue }
            let changed = board.changeCount
            // Apps answer Copy within a few hundredths of a second, and nobody can press Escape and
            // copy something else that fast. What arrives later is ours only if it is the selection.
            // The wait goes on to the end either way: a late answer must not reach the next request.
            if Task.isCancelled, ContinuousClock.now - sent > .milliseconds(300) {
                if let expected, letters(expected) == letters(board.string(forType: .string) ?? "") { consumed = changed; break }
                continue
            }
            // Copy may publish multiple formats in successive writes.
            await uninterruptedSleep(50)
            userCopied = userCopied || userCopies()
            // What the user copied is neither ours to replace nor the selection they asked for.
            if userCopied { try Task.checkCancellation(); return nil }
            // After Escape nobody waits for the rest. A second change may be the user's, so it stays.
            consumed = Task.isCancelled ? changed : board.changeCount
            try Task.checkCancellation()
            guard consumed == changed else { continue }
            return clipboard(from: board)?.content
        }
        try Task.checkCancellation()
        return nil
    }
    /// Apps disagree about the white space of a selection, not about its words.
    private static func letters(_ text: String) -> String { text.filter { !$0.isWhitespace } }
    /// A new task doesn't inherit the cancellation, so this sleeps through it.
    private static func uninterruptedSleep(_ milliseconds: Int) async {
        await Task { try? await Task.sleep(for: .milliseconds(milliseconds)) }.value
    }
    /// The user's own ⌘C or ⌘X. Spokn's Copy goes straight to the app and never shows up here.
    private static func userCopies() -> Bool {
        CGEventSource.flagsState(.hidSystemState).contains(.maskCommand)
            && [kVK_ANSI_C, kVK_ANSI_X].contains { CGEventSource.keyState(.hidSystemState, key: CGKeyCode($0)) }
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
