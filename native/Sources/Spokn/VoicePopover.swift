import AppKit

/// The voices for the language of the text: natural ones first, then Apple's.
final class VoicePopover: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum Row { case heading(String), voice(SpeechController.VoiceOption), more }
    private let speech: SpeechController
    let table = VoiceTable()
    private(set) var rows: [Row] = []
    var onClose: (() -> Void)?
    init(speech: SpeechController) { self.speech = speech; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let scroll = NSScrollView(); scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        table.headerView = nil; table.backgroundColor = .clear; table.style = .inset
        table.intercellSpacing = NSSize(width: 0, height: 2); table.floatsGroupRows = false
        table.addTableColumn(NSTableColumn(identifier: .init("voice"))); table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.target = self; table.action = #selector(choose); table.onReturn = { [weak self] in self?.choose() }
        table.setAccessibilityLabel("Voices")
        scroll.documentView = table
        view = NSView(); view.addSubview(scroll)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 340),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 4), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -4)
        ])
        reload()
        let height = rows.indices.reduce(CGFloat(24)) { $0 + tableView(table, heightOfRow: $1) + 2 }
        view.heightAnchor.constraint(equalToConstant: min(380, height)).isActive = true
    }
    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
        if table.selectedRow >= 0 { table.scrollRowToVisible(table.selectedRow) }
    }
    func reload() {
        let options = speech.voiceOptions
        let language = Design.locale.localizedString(forLanguageCode: speech.document.language) ?? speech.document.language
        let natural = options.filter { $0.kind == .natural }, apple = options.filter { $0.kind == .apple }
        rows = options.filter { $0.kind == .automatic }.map(Row.voice)
        if !natural.isEmpty { rows += [.heading("Natural voices · \(language)")] + natural.map(Row.voice) }
        if !apple.isEmpty { rows += [.heading("Apple voices · \(language)")] + apple.map(Row.voice) }
        rows.append(.more)
        guard isViewLoaded else { return }
        let origin = table.enclosingScrollView?.contentView.bounds.origin ?? .zero
        table.reloadData()
        table.enclosingScrollView?.contentView.scroll(to: origin)
        if let current = rows.firstIndex(where: { if case .voice(let option) = $0 { option.isChosen } else { false } }) {
            table.selectRowIndexes([current], byExtendingSelection: false)
        }
    }
    @objc private func choose() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .heading: return
        case .voice(let option):
            speech.selectVoice(option.identifier)
            if option.isReady { onClose?() } else { reload() }
        case .more:
            MacIntegration.openVoices(); onClose?()
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch rows[row] { case .heading: 30; case .voice: 46; case .more: 34 }
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { if case .heading = rows[row] { false } else { true } }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { VoiceRowBackground() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        func place(_ view: NSView, leading: CGFloat) {
            cell.addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: leading), view.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        }
        switch rows[row] {
        case .heading(let title): place(Design.label(title, size: 11, weight: .semibold, color: Palette.quiet), leading: 4)
        case .more: place(Design.label("Get more Apple voices…", size: 13), leading: 26)
        case .voice(let option):
            let name = Design.label(option.name, size: 14, weight: .medium), detail = Design.label(option.detail, size: 12, color: Palette.quiet)
            let words = Design.stack([name, detail], spacing: 1); place(words, leading: 26)
            if option.isChosen, let image = Design.symbol("checkmark", "Selected", size: 12, weight: .semibold) {
                let check = NSImageView(image: image); check.contentTintColor = Palette.accent; check.translatesAutoresizingMaskIntoConstraints = false
                place(check, leading: 4)
            }
            let trailing: NSView
            if option.isReady {
                let button = StripButton(symbol: option.isPreviewing ? "stop.circle" : "play.circle", label: option.isPreviewing ? "Stop the sample" : "Play a sample of \(option.name)", size: 17, target: self, action: #selector(preview(_:)))
                button.contentTintColor = Palette.quiet; button.tag = row; trailing = button
            } else {
                trailing = Design.label(option.progress.map { "\(Int($0 * 100)) %" } ?? (option.isDownloading ? "Preparing…" : "Download"), size: 12, weight: .semibold, color: Palette.accent)
            }
            cell.addSubview(trailing)
            NSLayoutConstraint.activate([
                trailing.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4), trailing.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                words.trailingAnchor.constraint(lessThanOrEqualTo: trailing.leadingAnchor, constant: -8)
            ])
            cell.setAccessibilityLabel("\(option.name), \(option.detail)\(option.isReady ? "" : ", not downloaded")")
        }
        return cell
    }
    @objc private func preview(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag), case .voice(let option) = rows[sender.tag] else { return }
        if option.isPreviewing { speech.toggle() } else { speech.previewVoice(option.identifier) }
        reload()
    }
}

final class VoiceTable: NSTableView {
    var onReturn: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if [36, 76, 49].contains(event.keyCode) { onReturn?() } else { super.keyDown(with: event) }
    }
}

final class VoiceRowBackground: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        Palette.hover.setFill(); NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 0.5), xRadius: 8, yRadius: 8).fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
}
