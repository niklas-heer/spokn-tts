import Testing
import AppKit
@testable import Spokn

/// Every test copies through its own pasteboard. None touches the real clipboard, shortcut or screen.
@Suite(.serialized) @MainActor struct CaptureTests {
    static let custom = NSPasteboard.PasteboardType("test.custom")
    private func withBoard(_ body: @MainActor (NSPasteboard) async throws -> Void) async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Before", forType: .string); board.setData(Data([1, 2, 3]), forType: Self.custom)
        try await body(board)
    }
    private func write(_ text: String, to board: NSPasteboard) { board.clearContents(); board.setString(text, forType: .string) }
    private func expectRestored(_ board: NSPasteboard) {
        #expect(board.string(forType: .string) == "Before")
        #expect(board.data(forType: Self.custom) == Data([1, 2, 3]))
    }
    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<600 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    // MARK: The clipboard comes back
    /// 0 ms: before the first look at the clipboard. 40 ms: while the copied formats settle.
    /// The slow copy lands long after the cancellation.
    @Test(arguments: [(cancel: 0, copy: 0), (40, 0), (10, 200)])
    func cancellingRestoresTheClipboard(_ moment: (cancel: Int, copy: Int)) async throws {
        try await withBoard { board in
            var sent = false
            let task = Task {
                // With the text known, a busy Mac that delivers late doesn't change the result.
                try await MacIntegration.copySelection(from: board, expected: "Selection") {
                    sent = true
                    if moment.copy == 0 { write("Selection", to: board); return }
                    Task { try? await Task.sleep(for: .milliseconds(moment.copy)); write("Selection", to: board) }
                }?.string
            }
            while !sent { await Task.yield() }
            if moment.cancel > 0 { try await Task.sleep(for: .milliseconds(moment.cancel)) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            try await Task.sleep(for: .milliseconds(moment.copy))
            expectRestored(board)
        }
    }
    @Test func nothingIsCopiedAfterCancellation() async throws {
        try await withBoard { board in
            var sent = false
            let task = Task { try await MacIntegration.copySelection(from: board) { sent = true }?.string }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(!sent)
        }
    }
    @Test func aClipboardThatNeverSettlesIsRestored() async throws {
        try await withBoard { board in
            let before = board.changeCount
            var writer: Task<Void, Never>?
            let content = try await MacIntegration.copySelection(from: board) {
                writer = Task { while !Task.isCancelled { write("Selection", to: board); try? await Task.sleep(for: .milliseconds(10)) } }
            }
            // No suspension between the restoration and this line, so no further write can follow.
            writer?.cancel(); await writer?.value
            #expect(content == nil)
            #expect(board.changeCount > before)
            expectRestored(board)
        }
    }
    @Test func whatTheUserCopiesMeanwhileStays() async throws {
        try await withBoard { board in
            var keys = false
            let task = Task {
                try await MacIntegration.copySelection(from: board, userCopies: { keys }) {
                    Task {
                        try? await Task.sleep(for: .milliseconds(60))
                        keys = true; write("Mine", to: board)
                        try? await Task.sleep(for: .milliseconds(40)); keys = false
                    }
                }?.string
            }
            try await Task.sleep(for: .milliseconds(20))
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(board.string(forType: .string) == "Mine")
        }
    }

    @Test func whatTheUserCopiesIsNotReadAsTheSelection() async throws {
        try await withBoard { board in
            var keys = false
            let content = try await MacIntegration.copySelection(from: board, userCopies: { keys }) { keys = true; write("Mine", to: board) }
            #expect(content == nil)
            #expect(board.string(forType: .string) == "Mine")
        }
    }
    @Test func aCopyFromTheMenuAfterEscapeStays() async throws {
        try await withBoard { board in
            var looks = 0
            let task = Task { try await MacIntegration.copySelection(from: board, userCopies: { looks += 1; return false }) { write("Selection", to: board) }?.string }
            // The first look has found the selection. The user copies before the second one.
            while looks == 0 { await Task.yield() }
            task.cancel()
            write("Menu", to: board)
            _ = await task.result
            #expect(board.string(forType: .string) == "Menu")
        }
    }

    @Test func whatArrivesLongAfterEscapeIsNotOurs() async throws {
        try await withBoard { board in
            var sent = false
            // This app ignores Copy.
            let task = Task { try await MacIntegration.copySelection(from: board) { sent = true }?.string }
            while !sent { await Task.yield() }
            task.cancel()
            try await Task.sleep(for: .milliseconds(500)); write("Menu", to: board)
            _ = await task.result
            try await Task.sleep(for: .milliseconds(100))
            #expect(board.string(forType: .string) == "Menu")
        }
    }

    @Test func aLateAnswerIsRecognizedByItsText() async throws {
        try await withBoard { board in
            var sent = false
            let task = Task { try await MacIntegration.copySelection(from: board, expected: "A  Selection") { sent = true }?.string }
            while !sent { await Task.yield() }
            task.cancel()
            try await Task.sleep(for: .milliseconds(500)); write("A\nSelection", to: board)
            _ = await task.result
            expectRestored(board)
        }
    }

    // MARK: Only the newest request arrives
    private final class Inbox { var texts: [String] = []; var failures = 0 }
    private func integration() -> (MacIntegration, Inbox) {
        let integration = MacIntegration(registersShortcut: false), inbox = Inbox()
        integration.onCapture = { result in
            switch result {
            case .success(let capture): inbox.texts.append(capture.content.string)
            case .failure: inbox.failures += 1
            }
        }
        return (integration, inbox)
    }
    @Test func aSecondRequestReplacesTheFirst() async throws {
        try await withBoard { board in
            let (integration, inbox) = integration()
            var sent = 0
            for text in ["First", "Second"] {
                integration.request(from: "Test") {
                    try await MacIntegration.copySelection(from: board, expected: text) {
                        sent += 1
                        Task { try? await Task.sleep(for: .milliseconds(30)); write(text, to: board) }
                    }
                }
                if text == "First" { await eventually { sent == 1 } }
            }
            await eventually { !inbox.texts.isEmpty }
            #expect(inbox.texts == ["Second"]); #expect(inbox.failures == 0)
            expectRestored(board)
        }
    }
    @Test func aLateAnswerNeverReachesTheNextRequest() async throws {
        try await withBoard { board in
            let (integration, inbox) = integration()
            var sent = 0
            integration.request(from: "Slow") {
                try await MacIntegration.copySelection(from: board) {
                    sent += 1
                    Task { try? await Task.sleep(for: .milliseconds(500)); write("Cancelled", to: board) }
                }
            }
            await eventually { sent == 1 }
            integration.cancelCapture()
            // Something else on the clipboard doesn't end the wait.
            try await Task.sleep(for: .milliseconds(360)); write("Menu", to: board)
            // This app ignores Copy.
            integration.request(from: "Next") { try await MacIntegration.copySelection(from: board) { sent += 1 } }
            await eventually { inbox.failures == 1 }
            #expect(sent == 2); #expect(inbox.texts.isEmpty)
        }
    }
    @Test func aRequestCancelledAtTheLastMomentStaysSilent() async throws {
        for found in [NSAttributedString(string: "Old"), nil] {
            let (integration, inbox) = integration()
            var returned = false
            // Ignores the cancellation, like a step that had already finished when it came.
            integration.request(from: "Test") { integration.cancelCapture(); returned = true; return found }
            await eventually { returned }
            try await Task.sleep(for: .milliseconds(20))
            #expect(inbox.texts.isEmpty); #expect(inbox.failures == 0)
        }
    }
    private func panel(_ workspace: NotificationCenter = NotificationCenter(), source: FakeSource = FakeSource(), _ body: @MainActor (FloatingPanelController) async throws -> Void) async throws {
        _ = NSApplication.shared
        let suite = "SpoknCapture.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let speech = SpeechController(preferences: preferences, neural: NeuralReader(source: source, output: FakeOutput()))
        let controller = FloatingPanelController(preferences: preferences, speech: speech, workspace: workspace)
        defer { speech.stop() }
        try await body(controller)
    }
    @Test(arguments: ["escape", "close", "command-period", "paste", "empty paste", "automation"])
    func newerActionsCancelThePendingCapture(_ action: String) async throws {
        try await withBoard { board in
            try await panel { controller in
                let (integration, inbox) = integration()
                controller.onSupersede = { integration.cancelCapture() }
                let window = try #require(controller.window as? FloatingPanel)
                var sent = false
                integration.request(from: "Test") {
                    // With the text known, a busy Mac that delivers late doesn't change the result.
                    try await MacIntegration.copySelection(from: board, expected: "Old") {
                        sent = true
                        Task { try? await Task.sleep(for: .milliseconds(30)); write("Old", to: board) }
                    }
                }
                await eventually { sent }
                let clipboard = NSPasteboard.withUniqueName(); defer { clipboard.releaseGlobally() }
                switch action {
                case "escape":
                    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
                    #expect(controller.handleKey(event))
                case "close": controller.reader.onDismiss?()
                case "command-period": window.cancelOperation(nil)
                default:
                    // Without its window the panel does everything but appear on the screen.
                    controller.window = nil
                    if action == "paste" { write("New", to: clipboard) }
                    if action == "automation" { controller.receive(CapturedText(content: NSAttributedString(string: "New"), source: "Automation")) }
                    else { controller.paste(from: clipboard) }
                    if action != "empty paste" { #expect(controller.reader.speech.document.text == "New") }
                }
                try await Task.sleep(for: .milliseconds(200))
                await eventually { board.string(forType: .string) == "Before" }
                #expect(inbox.texts.isEmpty); #expect(inbox.failures == 0)
                expectRestored(board)
            }
        }
    }

    // MARK: Sleep
    @Test func sleepOnlyEverPauses() async throws {
        let workspace = NotificationCenter()
        try await panel(workspace) { controller in
            let speech = controller.reader.speech
            func sleep() { workspace.post(name: NSWorkspace.willSleepNotification, object: nil) }
            var superseded = 0
            controller.onSupersede = { superseded += 1 }
            sleep(); #expect(speech.state == .idle)
            #expect(superseded == 1, "A selection on its way must not start to speak when the lid is closed")
            speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
            speech.start(); #expect(speech.isStarting)
            sleep(); #expect(speech.state == .paused)
            sleep(); #expect(speech.state == .paused)
        }
    }
    /// An Apple voice refuses to pause until it has begun. Runs only where the tests are muted.
    @Test(.enabled(if: EngineOutput.isSilenced)) func sleepStopsAnAppleVoiceThatIsStillStarting() async throws {
        let workspace = NotificationCenter(), source = FakeSource()
        source.missing = Set(NaturalVoice.voices(for: "en").map(\.key))
        try await panel(workspace, source: source) { controller in
            let speech = controller.reader.speech
            speech.load(ReadingDocument(attributedText: NSAttributedString(string: NeuralReaderTests.text)))
            speech.start(); #expect(speech.isStarting)
            workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
            #expect(speech.state == .paused); #expect(!speech.isStarting)
            try await Task.sleep(for: .milliseconds(300))
            #expect(speech.state == .paused)
        }
    }
}
