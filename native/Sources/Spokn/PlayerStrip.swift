import AppKit

/// The one fixed row of controls below the page. It never moves the text.
final class PlayerStrip: NSView {
    struct Action { let title: String; let run: () -> Void }
    /// A message takes the place of the transport until it's dealt with.
    struct Message { let text: String; var isError = false; var detail: String?; var actions: [Action] = [] }

    let voice = StripButton(frame: .zero)
    let follow = StripButton(frame: .zero)
    let previous: StripButton, play: StripButton, next: StripButton
    let speed = StripButton(frame: .zero)
    let close: StripButton
    let progress = ProgressLine()
    private let status = Design.label("", size: 13, weight: .medium, color: Palette.quiet)
    private let messageLabel = Design.label("", size: 13, weight: .medium)
    private let messageIcon = NSImageView()
    private let transport: NSStackView
    private let messageRow: NSStackView
    private let actionStack = Design.stack([], orientation: .horizontal, spacing: 8)
    private var actions: [Action] = []
    private(set) var message: Message?

    init(target: AnyObject, back: Selector, toggle: Selector, forward: Selector, dismiss: Selector, voices: Selector, speeds: Selector, follow followAction: Selector) {
        previous = StripButton(symbol: "backward.end.fill", label: "Previous sentence   ←", target: target, action: back)
        next = StripButton(symbol: "forward.end.fill", label: "Next sentence   →", target: target, action: forward)
        play = StripButton(symbol: "play.fill", label: "Play   Space", target: target, action: toggle)
        close = StripButton(symbol: "xmark", label: "Close   Esc", size: 14, target: target, action: dismiss)
        transport = Design.stack([previous, play, next], orientation: .horizontal, spacing: 6)
        messageRow = Design.stack([messageIcon, messageLabel, actionStack], orientation: .horizontal, spacing: 8)
        super.init(frame: .zero)
        wantsLayer = true; translatesAutoresizingMaskIntoConstraints = false
        play.isFilled = true; play.contentTintColor = Palette.onAccent; play.layer?.cornerRadius = 18; play.layer?.cornerCurve = .circular
        for constraint in play.constraints where constraint.constant == 32 { constraint.constant = 36 }
        close.contentTintColor = Palette.quiet

        voice.target = target; voice.action = voices
        voice.image = Design.wave(height: 18); voice.imagePosition = .imageLeading; voice.imageHugsTitle = true
        voice.contentTintColor = Palette.accent
        follow.target = target; follow.action = followAction; follow.isHidden = true
        follow.describe("Follow the voice again   ⌘L")
        speed.target = target; speed.action = speeds
        speed.widthAnchor.constraint(equalToConstant: 54).isActive = true
        messageIcon.contentTintColor = Palette.error
        messageIcon.image = Design.symbol("exclamationmark.triangle.fill", "Problem", size: 13)
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        messageLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        messageRow.distribution = .fill
        messageRow.isHidden = true; status.isHidden = true
        voice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for button in [voice, follow] { (button.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail }

        let left = Design.stack([voice, follow, status], orientation: .horizontal, spacing: 8)
        let right = Design.stack([speed, close], orientation: .horizontal, spacing: 8)
        for view in [progress, left, transport, right, messageRow] { addSubview(view) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 56),
            progress.topAnchor.constraint(equalTo: topAnchor), progress.heightAnchor.constraint(equalToConstant: 3),
            progress.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), progress.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), left.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: transport.leadingAnchor, constant: -8),
            transport.centerXAnchor.constraint(equalTo: centerXAnchor), transport.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), right.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            messageRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20), messageRow.centerYAnchor.constraint(equalTo: transport.centerYAnchor),
            messageRow.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -10)
        ])
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func showVoice(_ name: String) {
        voice.attributedTitle = Self.title(name, chevron: bounds.width == 0 || bounds.width > 460)
        voice.describe("Voice: \(name)   ⌘⇧V")
    }
    func showSpeed(_ text: String) {
        speed.attributedTitle = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: Palette.ink])
        speed.describe("Reading speed \(text)   ⌘R")
    }
    func showPlaying(_ playing: Bool, finished: Bool) {
        let (symbol, label) = finished ? ("arrow.counterclockwise", "Read again   Space") : playing ? ("pause.fill", "Pause   Space") : ("play.fill", "Play   Space")
        play.image = Design.symbol(symbol, label, size: 16, weight: finished ? .semibold : .regular); play.describe(label)
    }
    /// The left slot: the voice, a way back to the current line, or what Spokn is waiting for.
    func showFollow(_ direction: Int?) {
        follow.isHidden = direction == nil || message != nil
        guard let direction else { return }
        follow.attributedTitle = NSAttributedString(string: (direction > 0 ? "↓ " : direction < 0 ? "↑ " : "") + "Follow", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: Palette.accent])
    }
    func showStatus(_ text: String?) {
        status.stringValue = text ?? ""; status.isHidden = text == nil || message != nil
        voice.isHidden = message != nil || (follow.isHidden == false) || text != nil
    }
    func show(_ message: Message?) {
        self.message = message
        transport.isHidden = message != nil; speed.isHidden = message != nil
        messageRow.isHidden = message == nil
        guard let message else { return }
        for view in [voice, follow, status] { view.isHidden = true }
        messageIcon.isHidden = !message.isError
        messageLabel.stringValue = message.text; messageLabel.textColor = message.isError ? Palette.error : Palette.ink
        messageLabel.toolTip = message.detail ?? message.text
        guard actions.map(\.title) != message.actions.map(\.title) else { actions = message.actions; return }
        actions = message.actions
        for view in actionStack.arrangedSubviews { view.removeFromSuperview() }
        for (index, action) in actions.enumerated() {
            let button = Design.bordered(action.title, target: self, action: #selector(runAction(_:)))
            button.controlSize = .small; button.tag = index
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            actionStack.addArrangedSubview(button)
        }
    }
    @objc private func runAction(_ sender: NSButton) { if actions.indices.contains(sender.tag) { actions[sender.tag].run() } }
    private static func title(_ name: String, chevron: Bool) -> NSAttributedString {
        let title = NSMutableAttributedString(string: " " + name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: Palette.ink])
        if chevron, let image = Design.symbol("chevron.down", "", size: 9, weight: .semibold) {
            let attachment = NSTextAttachment(); attachment.image = image.tinted(Palette.quiet)
            attachment.bounds = NSRect(x: 0, y: 1, width: image.size.width, height: image.size.height)
            title.append(NSAttributedString(string: "  ")); title.append(NSAttributedString(attachment: attachment))
        }
        return title
    }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Palette.footer.cgColor }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
}

extension NSImage {
    func tinted(_ color: NSColor) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect); color.set(); rect.fill(using: .sourceAtop); return true
        }
    }
}

/// Speed, 0.5× to 2× in quarter steps.
final class SpeedPopover: NSViewController {
    let slider = NSSlider(value: 1, minValue: 0.5, maxValue: 2, target: nil, action: nil)
    var onChange: ((Float) -> Void)?
    override func loadView() {
        slider.numberOfTickMarks = 7; slider.allowsTickMarkValuesOnly = true; slider.tickMarkPosition = .below
        slider.trackFillColor = Palette.accent
        slider.isContinuous = true; slider.target = self; slider.action = #selector(moved)
        slider.setAccessibilityLabel("Reading speed"); slider.translatesAutoresizingMaskIntoConstraints = false
        let scale = NSView(); scale.translatesAutoresizingMaskIntoConstraints = false; scale.setAccessibilityElement(false)
        for (text, position) in [("0.5×", 0.0), ("1×", 1.0 / 3), ("2×", 1.0)] {
            let label = Design.label(text == "0.5×" ? Self.text(0.5) : text, size: 11, weight: position == 1.0 / 3 ? .semibold : .regular, color: Palette.quiet)
            scale.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: scale.leadingAnchor, constant: 10 + position * 196),
                label.topAnchor.constraint(equalTo: scale.topAnchor)
            ])
        }
        view = NSView(frame: NSRect(x: 0, y: 0, width: 248, height: 76))
        view.addSubview(slider); view.addSubview(scale)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 248), view.heightAnchor.constraint(equalToConstant: 76),
            slider.widthAnchor.constraint(equalToConstant: 216), slider.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            slider.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            scale.leadingAnchor.constraint(equalTo: slider.leadingAnchor), scale.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            scale.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 4), scale.heightAnchor.constraint(equalToConstant: 16)
        ])
    }
    @objc private func moved() {
        let value = SpeechController.snappedRate(slider.floatValue)
        slider.setAccessibilityValueDescription(Self.text(value)); onChange?(value)
    }
    static func text(_ value: Float) -> String {
        let format = NumberFormatter(); format.locale = Design.locale; format.minimumFractionDigits = 0; format.maximumFractionDigits = 2; format.minimumIntegerDigits = 1
        return (format.string(from: NSNumber(value: value)) ?? "\(value)") + "×"
    }
}
