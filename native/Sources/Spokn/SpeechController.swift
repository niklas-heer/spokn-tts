import AVFoundation
import AppKit

@MainActor final class SpeechController: NSObject, AVSpeechSynthesizerDelegate {
    enum State { case idle, speaking, paused, finished }
    private(set) var state: State = .idle {
        // Whoever closed the panel or went on reading has seen the offer.
        didSet { if oldValue == .finished, state != .finished, naturalVoiceOffer != nil, preferredVoiceID == nil { hasOffered = true } }
    }
    private var hasOffered = false
    private(set) var cursor = SpeechCursor()
    private(set) var document = ReadingDocument(attributedText: NSAttributedString(string: ""))
    private var synthesizer = AVSpeechSynthesizer()
    private let neural: NeuralReader
    private(set) var naturalVoices: [NaturalVoice] = []
    private var installed: Set<String> = []
    /// Downloaded, but it hasn't said a word yet. Such a voice is never chosen by itself.
    private var unproven: Set<String> = []
    /// The natural voice in use. Without a choice by the reader, the best installed one.
    var naturalVoice: NaturalVoice? {
        let ready = naturalVoices.filter { installed.contains($0.identifier) }
        // Somebody who chose an Apple voice gets it. A choice that no longer exists counts as none.
        guard !matchingVoices.contains(where: { $0.identifier == preferredVoiceID }) else { return nil }
        return ready.first { $0.identifier == preferredVoiceID } ?? ready.first
    }
    var activeVoiceName: String { naturalVoice?.name ?? selectedVoice.map(Self.shortName) ?? "No voice" }
    var canSpeak: Bool { naturalVoice != nil || selectedVoice != nil }
    private var utterance: AVSpeechUtterance?
    private var token: UUID?
    private var restartOnResume = false
    private var startupWatchdog: DispatchWorkItem?
    private(set) var isStarting = false
    private(set) var isPreviewing = false
    private var previewReturnState: State = .idle
    struct Problem: Equatable { let summary: String; let detail: String }
    private(set) var playbackError: Problem?
    /// A voice on its way. The current voice keeps reading until it's here.
    /// A repair brings back files of a voice. It chooses nothing.
    struct Download { let id = UUID(); let voice: NaturalVoice; var preparation: SpeechPreparation; var isWanted = true; var isRepair: Bool; var title: String { preparation.title(for: voice) }; var fraction: Double? { preparation.fraction } }
    private(set) var download: Download?
    private var downloadTask: Task<Void, Never>?
    private var failedDownload: (voice: NaturalVoice, isRepair: Bool)?
    private var previewedVoiceID: String?
    private var resumesAfterChoice = false
    var onChange: (() -> Void)?
    var onWord: ((NSRange) -> Void)?
    /// Where reading will go on, before the voice says it.
    var onDestination: ((NSRange) -> Void)?
    var onClearWord: (() -> Void)?
    var onSentence: ((NSRange) -> Void)?
    private(set) var rate: Float
    private var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }.sorted {
            if $0.language != $1.language { return $0.language < $1.language }
            if $0.quality.rawValue != $1.quality.rawValue { return $0.quality.rawValue > $1.quality.rawValue }
            return $0.name < $1.name
        }
    }
    private let preferences: UserDefaults
    private(set) var matchingVoices: [AVSpeechSynthesisVoice] = []
    var preferredVoiceID: String? { preferences.string(forKey: "native.voice.\(document.language)") }
    static func snappedRate(_ value: Float) -> Float {
        guard value.isFinite else { return 1 }
        return min(2, max(0.5, (value * 4).rounded() / 4))
    }
    static func voiceLanguage(_ voiceLanguage: String, matches detected: String) -> Bool {
        let voice = Locale(identifier: voiceLanguage).language
        let text = Locale(identifier: detected).language
        guard voice.languageCode == text.languageCode else { return false }
        // Chinese script matters: do not offer a Traditional voice for Simplified text.
        if detected.hasPrefix("zh-") { return voice.script == text.script }
        return true
    }
    func selectVoice(_ identifier: String?) {
        // Any choice answers the offer.
        if offerAfterReading != nil { hasOffered = true }
        if let voice = naturalVoices.first(where: { $0.identifier == identifier }), !installed.contains(voice.identifier) { fetch(voice); return }
        guard identifier == nil || matchingVoices.contains(where: { $0.identifier == identifier }) || naturalVoices.contains(where: { $0.identifier == identifier }) else { return }
        // A later choice wins over a voice that is still on its way.
        download?.isWanted = false
        use(identifier, language: document.language)
    }
    private func use(_ identifier: String?, language: String) {
        preferences.set(identifier, forKey: "native.voice.\(language)")
        guard language == document.language else { onChange?(); return }
        selectedVoice = chooseVoice()
        playbackError = nil
        // A sample interrupted the reading. Choosing a voice ends the comparison, so go on.
        let resume = resumesAfterChoice
        if isPreviewing { toggle() }
        if resume { start(at: cursor.restartOffset) } else { restartIfNeeded(); onChange?() }
    }
    func refreshVoices() {
        let previous = activeVoiceID
        findVoices()
        if previous != activeVoiceID { restartIfNeeded() }
        onChange?()
    }
    private var activeVoiceID: String? { naturalVoice?.identifier ?? selectedVoice?.identifier }
    private func findVoices() {
        matchingVoices = voices.filter { Self.voiceLanguage($0.language, matches: document.language) }
        naturalVoices = NaturalVoice.voices(for: document.language)
        installed = Set(naturalVoices.filter(neural.isInstalled).map(\.identifier)).subtracting(unproven)
        selectedVoice = chooseVoice()
    }

    // MARK: Voices to choose from
    struct VoiceOption {
        enum Kind { case automatic, natural, apple }
        let identifier: String?
        let name, detail: String
        let kind: Kind
        var isChosen = false, isReady = true, isDownloading = false, isPreviewing = false
        var progress: Double?
    }
    var voiceOptions: [VoiceOption] {
        let chosen = preferredVoiceID.flatMap { id in (naturalVoice?.identifier == id || matchingVoices.contains { $0.identifier == id }) ? id : nil }
        var options = [VoiceOption(identifier: nil, name: "Automatic", detail: "The best voice you have, now \(activeVoiceName)", kind: .automatic, isChosen: chosen == nil)]
        if chosen != nil { options[0] = VoiceOption(identifier: nil, name: "Automatic", detail: "The best voice you have", kind: .automatic) }
        for voice in naturalVoices {
            let ready = installed.contains(voice.identifier), loading = download?.voice.identifier == voice.identifier
            options.append(VoiceOption(identifier: voice.identifier, name: voice.name, detail: ready ? voice.character : "\(voice.character) · \(size(of: voice))", kind: .natural,
                                       isChosen: chosen == voice.identifier, isReady: ready, isDownloading: loading,
                                       isPreviewing: isPreviewing && previewedVoiceID == voice.identifier, progress: loading ? download?.fraction : nil))
        }
        for voice in matchingVoices {
            let region = Locale(identifier: voice.language).region.flatMap { Design.locale.localizedString(forRegionCode: $0.identifier) } ?? voice.language
            let quality = voice.quality == .premium ? "Premium" : voice.quality == .enhanced ? "Enhanced" : "Compact"
            options.append(VoiceOption(identifier: voice.identifier, name: Self.shortName(voice), detail: "\(quality) · \(region)", kind: .apple,
                                       isChosen: chosen == voice.identifier, isPreviewing: isPreviewing && previewedVoiceID == voice.identifier))
        }
        return options
    }
    private static func shortName(_ voice: AVSpeechSynthesisVoice) -> String {
        voice.name.replacingOccurrences(of: #" \((Premium|Enhanced|Erweitert)\)$"#, with: "", options: .regularExpression)
    }
    /// Set when a natural voice exists for the language but none is installed.
    var naturalVoiceOffer: (identifier: String, name: String, size: String)? {
        guard installed.isEmpty, let voice = naturalVoices.first else { return nil }
        return (voice.identifier, voice.name, size(of: voice))
    }

    /// An Apple voice has just read a text because nothing better is there. That's the moment to say so,
    /// once until Spokn starts again, unless the reader chose the Apple voice or said no before.
    var offerAfterReading: (identifier: String, name: String, size: String)? {
        guard state == .finished, !hasOffered, download == nil, preferredVoiceID == nil, !preferences.bool(forKey: "native.offer.declined") else { return nil }
        return naturalVoiceOffer
    }
    func declineOffer() { preferences.set(true, forKey: "native.offer.declined"); onChange?() }

    private func size(of voice: NaturalVoice) -> String { Self.size(megabytes: voice.downloadSize(timingInstalled: WordTimer.isInstalled)) }
    static func size(megabytes: Int) -> String {
        megabytes < 1_000 ? "\(megabytes) MB" : "\((Double(megabytes) / 1_000).formatted(.number.precision(.fractionLength(1)).locale(Design.locale))) GB"
    }

    // MARK: Downloads
    private func fetch(_ voice: NaturalVoice, isRepair: Bool = false) {
        if download?.voice.identifier == voice.identifier {
            download?.isWanted = true
            if !isRepair { download?.isRepair = false }
            return
        }
        // A sample interrupted the reading. It goes on with the voice that is here.
        if resumesAfterChoice { start(at: cursor.restartOffset) }
        downloadTask?.cancel(); playbackError = nil; failedDownload = nil
        let next = Download(voice: voice, preparation: SpeechPreparation(stage: .voice), isRepair: isRepair), id = next.id
        download = next
        let language = voice.language
        unproven.insert(voice.identifier)
        let report: @Sendable (SpeechPreparation) -> Void = { [weak self] preparation in
            Task { @MainActor in
                guard let self, self.download?.id == id else { return }
                self.download?.preparation = preparation; self.onChange?()
            }
        }
        downloadTask = Task { [weak self, neural] in
            do {
                try await neural.fetch(voice, progress: report)
                guard !Task.isCancelled, let self, let download = self.download, download.id == id else { return }
                self.download = nil; self.unproven.remove(voice.identifier)
                if download.isWanted, !download.isRepair { self.findVoices(); self.use(voice.identifier, language: language) } else { self.refreshVoices() }
            } catch {
                guard !Task.isCancelled, let self, let download = self.download, download.id == id else { return }
                self.download = nil
                // Nobody waits for this voice anymore.
                guard download.isWanted, language == self.document.language else { self.onChange?(); return }
                self.failedDownload = (voice, download.isRepair)
                self.playbackError = Problem(summary: "\(voice.name) couldn’t be downloaded.", detail: error.localizedDescription)
                self.onChange?()
            }
        }
        onChange?()
    }
    func cancelDownload() { downloadTask?.cancel(); downloadTask = nil; download = nil; onChange?() }
    func retry() {
        playbackError = nil
        if let failed = failedDownload { fetch(failed.voice, isRepair: failed.isRepair) } else { start(at: cursor.restartOffset) }
    }

    private(set) var selectedVoice: AVSpeechSynthesisVoice?
    private func chooseVoice() -> AVSpeechSynthesisVoice? {
        let matches = matchingVoices
        if let preferredVoiceID, let voice = matches.first(where: { $0.identifier == preferredVoiceID }) { return voice }
        return matches.first(where: { $0.quality == .premium })
            ?? matches.first(where: { $0.quality == .enhanced })
            ?? AVSpeechSynthesisVoice(language: document.language) ?? matches.first
    }
    override convenience init() { self.init(preferences: .standard) }
    init(preferences: UserDefaults, neural: NeuralReader = NeuralReader()) {
        self.preferences = preferences; self.neural = neural
        let stored = preferences.float(forKey: "native.rate")
        rate = Self.snappedRate(stored >= 0.5 ? stored : 1)
        super.init(); synthesizer.delegate = self
        findVoices()
        neural.onWaiting = { [weak self] waiting in
            guard let self, self.isStarting != waiting else { return }
            self.isStarting = waiting; self.onChange?()
        }
        neural.onWord = { [weak self] range in
            guard let self, !self.isPreviewing else { return }
            guard let range else { self.onClearWord?(); return }
            let relative = NSRange(location: range.location - self.cursor.base, length: range.length)
            if let token = self.token, let accepted = self.cursor.accept(relative, session: token) { self.onWord?(accepted) }
        }
        neural.onSentence = { [weak self] range in
            guard let self, !self.isPreviewing else { return }
            // The place is the word people would click, not the quote or bullet before it.
            if let first = self.document.words.first(where: { $0.location >= range.location }) { self.cursor.reach(first.location) }
            self.onSentence?(range)
        }
        neural.onFinish = { [weak self] in
            guard let self else { return }
            self.isStarting = false
            if self.isPreviewing { self.isPreviewing = false; self.state = self.previewReturnState }
            else { self.state = .finished }
            self.onChange?()
        }
        neural.onDeviceLost = { [weak self] in self?.pauseForSystem() }
        neural.onError = { [weak self] error in
            guard let self else { return }
            let voice = self.isPreviewing ? self.naturalVoices.first { $0.identifier == self.previewedVoiceID } : self.naturalVoice
            self.failPlayback("\(voice?.name ?? self.activeVoiceName) stopped.", detail: error.localizedDescription)
            // Its files were damaged and are gone. Retry shows the download, and Automatic has another voice until then.
            if let voice, !self.neural.isInstalled(voice) { self.findVoices(); self.failedDownload = (voice, true); self.onChange?() }
        }
    }
    func load(_ document: ReadingDocument, position: Int = 0) {
        stop(); self.document = document
        findVoices()
        _ = cursor.begin(length: document.utf16Count, offset: document.wordStart(near: position)); cursor.invalidate()
        onChange?()
    }
    /// Loads the voice people used last, so the first reading starts like the tenth.
    func warmLastVoice() {
        let language = preferences.string(forKey: "native.lastNaturalLanguage") ?? preferences.string(forKey: "native.lastPocketLanguage") ?? Locale.current.language.languageCode?.identifier ?? "en"
        let ready = NaturalVoice.voices(for: language).filter(neural.isInstalled)
        let identifier = preferences.string(forKey: "native.voice.\(language)")
        if let identifier, AVSpeechSynthesisVoice(identifier: identifier) != nil { return }
        if let voice = ready.first(where: { $0.identifier == identifier }) ?? ready.first { neural.warm(voice) }
    }
    /// The Mac goes to sleep or the headphones are gone: whatever plays or is about to, stands still.
    func pauseForSystem() {
        resumesAfterChoice = false
        guard state == .speaking else { return }
        toggle()
        // An Apple voice that hasn't started can't be paused. It starts again from here.
        guard state == .speaking else { return }
        invalidateUtterance(); restartOnResume = true; state = .paused; onChange?()
    }
    func toggle() {
        if isPreviewing {
            invalidateUtterance(); isPreviewing = false; resumesAfterChoice = false; state = previewReturnState
            onChange?(); return
        }
        switch state {
        case .speaking:
            if naturalVoice != nil { neural.pause(); isStarting = false; state = .paused; onChange?(); return }
            if synthesizer.pauseSpeaking(at: .immediate) { confirmedPlayback(); state = .paused; onChange?() }
        case .paused:
            if restartOnResume { start(at: cursor.restartOffset) }
            else if naturalVoice != nil {
                // A device that refuses reports it right here, so the state has to be set before.
                state = .speaking; isStarting = !neural.audible
                neural.resume(); onChange?()
            }
            else if synthesizer.continueSpeaking() { state = .speaking; onChange?() }
        case .idle: start(at: cursor.restartOffset)
        case .finished: start(at: 0)
        }
    }
    func start(at offset: Int = 0) {
        guard !document.words.isEmpty else { return }
        guard canSpeak else {
            playbackError = Problem(summary: "No voice for this language yet.", detail: "Open Voices to download one."); onChange?(); return
        }
        // The reader itself knows which running speech is still useful after a jump.
        invalidateUtterance(stopsReader: naturalVoice == nil)
        isPreviewing = false; resumesAfterChoice = false
        let position = document.wordStart(near: min(offset, max(0, document.utf16Count - 1)))
        if let voice = naturalVoice {
            preferences.set(document.language, forKey: "native.lastNaturalLanguage")
            token = cursor.begin(length: document.utf16Count, offset: position)
            state = .speaking; isStarting = true; restartOnResume = false; playbackError = nil
            neural.rate = rate
            showDestination(position)
            neural.start(document: document, offset: position, voice: voice)
            onChange?(); return
        }
        let speech = AVSpeechUtterance(string: (document.text as NSString).substring(from: position))
        speech.voice = selectedVoice
        // A speed change creates a fresh utterance at the current word. No timer or delayed restart.
        speech.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * rate))
        token = cursor.begin(length: document.utf16Count, offset: position)
        utterance = speech; restartOnResume = false; state = .speaking
        showDestination(position)
        beginSpeaking(speech)
    }
    private func showDestination(_ position: Int) {
        if let range = document.words.first(where: { $0.location >= position }) { onDestination?(range) }
    }
    /// Plays a short sample. The chosen voice and the reading position stay as they are.
    func previewVoice(_ identifier: String? = nil) {
        let natural = identifier == nil ? naturalVoice : naturalVoices.first { $0.identifier == identifier && installed.contains($0.identifier) }
        let apple = identifier == nil ? selectedVoice : matchingVoices.first { $0.identifier == identifier }
        guard natural != nil || apple != nil else { return }
        let returning = isPreviewing ? previewReturnState : state
        invalidateUtterance()
        if returning == .speaking { resumesAfterChoice = true }
        previewReturnState = returning == .speaking ? .paused : returning
        isPreviewing = true; restartOnResume = true; previewedVoiceID = identifier ?? natural?.identifier ?? apple?.identifier
        let samples = [
            "en": "Hello. This is the voice I will use to read your text.",
            "de": "Hallo. Mit dieser Stimme lese ich dir deinen Text vor.",
            "fr": "Bonjour. Voici la voix que je vais utiliser pour lire votre texte.",
            "es": "Hola. Esta es la voz que usaré para leer tu texto.",
            "it": "Ciao. Questa è la voce che userò per leggere il tuo testo.",
            "pt": "Olá. Esta é a voz que vou usar para ler o seu texto.",
            "ja": "こんにちは。この声で文章を読み上げます。",
            "zh": "你好。我会用这个声音朗读你的文字。"
        ]
        let language = document.language
        let sample = document.sentences.first.map { (document.text as NSString).substring(with: $0) }
        let previewText = sample ?? samples[language] ?? activeVoiceName
        if let voice = natural {
            let previewDocument = ReadingDocument(attributedText: NSAttributedString(string: previewText))
            state = .speaking; isStarting = true; playbackError = nil
            neural.rate = 1
            neural.start(document: previewDocument, offset: 0, voice: voice, preview: true)
            onChange?(); return
        }
        let speech = AVSpeechUtterance(string: previewText)
        speech.voice = apple; speech.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance = speech; state = .speaking
        beginSpeaking(speech)
    }
    private func beginSpeaking(_ speech: AVSpeechUtterance) {
        // A stopped synthesizer can still be cancelling its queue. Start a clean
        // engine so changing voices/rate cannot enqueue behind that cancellation.
        synthesizer.delegate = nil
        synthesizer = AVSpeechSynthesizer(); synthesizer.delegate = self
        if EngineOutput.isSilenced { speech.volume = 0 }
        playbackError = nil; isStarting = true
        let work = DispatchWorkItem { [weak self, weak speech] in
            guard let self, let speech, self.utterance === speech, self.isStarting else { return }
            self.failPlayback("\(speech.voice.map(Self.shortName) ?? "This voice") couldn’t start.", detail: "Try another voice, or finish its download in System Settings.")
        }
        startupWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
        onChange?(); synthesizer.speak(speech)
    }
    private func confirmedPlayback() {
        startupWatchdog?.cancel(); startupWatchdog = nil
        if isStarting { isStarting = false; onChange?() }
    }
    private func failPlayback(_ summary: String, detail: String) {
        // Stay where the voice stopped: Retry continues there.
        invalidateUtterance(); isPreviewing = false; restartOnResume = true; failedDownload = nil
        state = .paused
        playbackError = Problem(summary: summary, detail: detail); onChange?()
    }
    private func invalidateUtterance(stopsReader: Bool = true) {
        // Invalidate BEFORE stopping: cancelled/queued callbacks must not mutate a newer reading.
        startupWatchdog?.cancel(); startupWatchdog = nil; isStarting = false
        utterance = nil; token = nil; cursor.invalidate()
        synthesizer.stopSpeaking(at: .immediate)
        if stopsReader { neural.stop() }
    }
    func stop() { invalidateUtterance(); resumesAfterChoice = false; isPreviewing = false; playbackError = nil; state = .idle; restartOnResume = false; _ = cursor.begin(length: document.utf16Count, offset: 0); cursor.invalidate(); onChange?() }
    func setRate(_ value: Float) {
        guard value.isFinite else { return }
        rate = Self.snappedRate(value); preferences.set(rate, forKey: "native.rate")
        if naturalVoice != nil { neural.rate = rate }
        else { restartIfNeeded() }
        onChange?()
    }
    private func restartIfNeeded() {
        let position = cursor.restartOffset
        if isPreviewing { return }
        if state == .speaking { start(at: position) }
        else if state == .paused { invalidateUtterance(); restartOnResume = true }
    }
    func seek(to offset: Int) {
        let position = document.wordStart(near: offset)
        if state == .speaking { start(at: position) }
        else {
            invalidateUtterance(); _ = cursor.begin(length: document.utf16Count, offset: position); cursor.invalidate()
            restartOnResume = true; resumesAfterChoice = false; state = .paused
            onChange?()
        }
        if state != .speaking { showDestination(position) }
    }
    func skip(_ direction: Int) {
        let position = document.sentenceStart(from: cursor.restartOffset, direction: direction)
        if position >= document.utf16Count { invalidateUtterance(); state = .finished; onChange?() }
        else { seek(to: position) }
    }
    // AVFoundation owns and mutates utterances. Across the callback boundary we
    // compare identity only; retaining the object prevents address reuse by a new utterance.
    nonisolated private final class UtteranceIdentity: @unchecked Sendable {
        private let retained: AVSpeechUtterance
        let id: ObjectIdentifier
        init(_ utterance: AVSpeechUtterance) { retained = utterance; id = ObjectIdentifier(utterance) }
    }
    nonisolated private func withCurrent(_ candidate: AVSpeechUtterance, _ body: @escaping @MainActor @Sendable (SpeechController) -> Void) {
        let identity = UtteranceIdentity(candidate)
        DispatchQueue.main.async { [weak self] in
            guard let self, let current = self.utterance, ObjectIdentifier(current) == identity.id else { return }; body(self)
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
        withCurrent(utterance) { controller in
            controller.confirmedPlayback()
            if controller.isPreviewing { controller.onChange?(); return }
            guard let token = controller.token, let word = controller.cursor.accept(range, session: token) else { return }
            controller.onWord?(word)
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        withCurrent(utterance) { controller in
            controller.confirmedPlayback()
            if controller.isPreviewing {
                controller.isPreviewing = false; controller.state = controller.previewReturnState
            } else { controller.state = .finished }
            controller.onChange?()
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        withCurrent(utterance) { controller in
            controller.failPlayback("Playback was interrupted.", detail: "Press Retry to go on from the same word.")
        }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {
        withCurrent(utterance) { controller in controller.state = .paused; controller.onChange?() }
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance) {
        withCurrent(utterance) { controller in controller.state = .speaking; controller.onChange?() }
    }
}
