import AppKit

/// The panel's colours, resolved for light and dark.
nonisolated enum Palette {
    static let paper = pair(0xFFFCF6, 0x202224)
    static let ink = pair(0x272520, 0xF4F1EB)
    static let quiet = pair(0x635F57, 0xC3BEB6)
    static let sentence = pair(0xF6EDE1, 0x38302B)
    static let word = pair(0xFFCE96, 0x79421F)
    static let accent = pair(0xA44621, 0xFFAC7B)
    static let onAccent = pair(0xFFFFFF, 0x301B12)
    static let footer = pair(0xF7F4EE, 0x282A2D)
    static let hover = pair(0xEAE5DC, 0x3A3C3F)
    static let border = pair(0xDDD6CB, 0x494A4C)
    static let error = pair(0x9D3027, 0xFFA799)
    static let link = pair(0x165575, 0x9AD6FA)

    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light) }
    }
    static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    /// WCAG contrast of two opaque colours.
    static func contrast(_ first: NSColor, _ second: NSColor) -> CGFloat {
        func luminance(_ color: NSColor) -> CGFloat {
            guard let color = color.usingColorSpace(.sRGB) else { return 0 }
            func linear(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(color.redComponent) + 0.7152 * linear(color.greenComponent) + 0.0722 * linear(color.blueComponent)
        }
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

enum Design {
    /// The interface is English, so names and numbers in it are too.
    static let locale = Locale(identifier: "en")
    static func label(_ text: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = Palette.ink) -> NSTextField {
        let label = NSTextField(labelWithString: text); label.font = .systemFont(ofSize: size, weight: weight); label.textColor = color
        label.lineBreakMode = .byTruncatingTail; label.translatesAutoresizingMaskIntoConstraints = false; return label
    }
    static func symbol(_ name: String, _ description: String, size: CGFloat = 16, weight: NSFont.Weight = .regular) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: description)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
    }
    static func stack(_ views: [NSView], orientation: NSUserInterfaceLayoutOrientation = .vertical, spacing: CGFloat = 10) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = orientation; stack.spacing = spacing; stack.alignment = orientation == .vertical ? .leading : .centerY; stack.translatesAutoresizingMaskIntoConstraints = false; return stack
    }
    /// The Spokn wave, as a template image.
    static func wave(height: CGFloat) -> NSImage {
        let unit = height / 20
        let image = NSImage(size: NSSize(width: 21 * unit, height: height), flipped: false) { rect in
            NSColor.black.setFill()
            for (index, bar) in [6.0, 14, 20, 11, 5].enumerated() {
                NSBezierPath(roundedRect: NSRect(x: (CGFloat(index) * 4.5 + 0.5) * unit, y: rect.midY - bar * unit / 2, width: 2 * unit, height: bar * unit), xRadius: unit, yRadius: unit).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
    static func bordered(_ title: String, target: AnyObject?, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded; button.controlSize = .regular; button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }
}

/// A quiet button that tints when the pointer or the keyboard is on it.
final class StripButton: NSButton {
    private var area: NSTrackingArea?
    private var hovered = false { didSet { if hovered != oldValue { tint(hovered ? 0.09 : 0.12) } } }
    var isFilled = false { didSet { tint(0) } }
    convenience init(symbol: String, label: String, size: CGFloat = 16, target: AnyObject?, action: Selector) {
        self.init(frame: .zero)
        image = Design.symbol(symbol, label, size: size); imagePosition = .imageOnly
        self.target = target; self.action = action
        describe(label)
        widthAnchor.constraint(equalToConstant: 32).isActive = true
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false; bezelStyle = .regularSquare; setButtonType(.momentaryChange); title = ""
        wantsLayer = true; layer?.cornerRadius = 8; layer?.cornerCurve = .continuous
        contentTintColor = Palette.ink
        focusRingType = .exterior
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 32).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func describe(_ label: String) { toolTip = label; setAccessibilityLabel(label.components(separatedBy: "   ").first) }
    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.35 } }
    override func drawFocusRingMask() {
        let radius = layer?.cornerRadius ?? 8
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
    // The tint fills the frame, so the frame has to be the whole button.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(tracking); area = tracking
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func viewDidHide() { super.viewDidHide(); hovered = false }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); tint(0) }
    private func tint(_ duration: CFTimeInterval) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setAnimationDuration(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration)
            let base = isFilled ? Palette.accent.withAlphaComponent(hovered ? 0.88 : 1) : hovered && isEnabled ? Palette.hover : .clear
            layer?.backgroundColor = base.cgColor
            CATransaction.commit()
        }
    }
}

/// The opaque page with its hairline edge.
final class PanelSurface: NSView {
    var onAppearance: (() -> Void)?
    var onLayout: (() -> Void)?
    var onWillResize: (() -> Void)?
    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { onWillResize?(); needsLayout = true }
        super.setFrameSize(size)
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true; clipsToBounds = true
        layer?.cornerRadius = 18; layer?.cornerCurve = .continuous; layer?.masksToBounds = true
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.paper.cgColor; layer?.borderColor = Palette.border.cgColor
        }
        layer?.borderWidth = 1 / (window?.backingScaleFactor ?? 2)
    }
    override func layout() { super.layout(); onLayout?() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateColors() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors(); onAppearance?() }
}

/// A thin line that shows how far the reading or a download has come.
final class ProgressLine: NSView {
    private let fill = CALayer()
    private(set) var value = 0.0
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.cornerRadius = 1.5; layer?.masksToBounds = true; layer?.addSublayer(fill)
        fill.cornerRadius = 1.5
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true); setAccessibilityRole(.progressIndicator)
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func set(_ value: Double, label: String) {
        setAccessibilityLabel(label); setAccessibilityValue("\(Int((value * 100).rounded())) percent")
        guard value != self.value else { return }
        // Going back is a jump by the reader, so show it at once.
        place(animated: value > self.value && value - self.value < 0.1, to: value)
    }
    private func place(animated: Bool, to value: Double) {
        self.value = value
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        CATransaction.setAnimationDuration(0.25)
        fill.frame = NSRect(x: 0, y: 0, width: bounds.width * min(1, max(0, value)), height: bounds.height)
        CATransaction.commit()
    }
    override func layout() { super.layout(); place(animated: false, to: value) }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Palette.border.cgColor; fill.backgroundColor = Palette.accent.cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
}
