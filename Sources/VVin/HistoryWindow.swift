import AppKit
import AVFoundation

// A plain native list of past dictations: search, copy, replay the recording while it's still kept.
final class HistoryWindow: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate, NSWindowDelegate {
    private static var shared: HistoryWindow?

    private let window: NSWindow
    private let table = NSTableView()
    private let search = NSSearchField()
    private let footer = NSTextField(labelWithString: "")
    private var all: [History.Entry] = []
    private var shown: [History.Entry] = []
    private var player: AVAudioPlayer?

    static func show() {
        let history = shared ?? HistoryWindow()
        shared = history
        history.reload()
        NSApp.activate(ignoringOtherApps: true)
        history.window.makeKeyAndOrderFront(nil)
    }

    static func reloadIfOpen() {
        shared?.reload()
    }

    private override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "VVin History"
        window.minSize = NSSize(width: 380, height: 300)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("History")
        if !window.setFrameUsingName("History") { window.center() }

        search.placeholderString = "Search dictations"
        search.delegate = self

        let column = NSTableColumn(identifier: .init("entry"))
        table.addTableColumn(column)
        table.headerView = nil
        table.usesAutomaticRowHeights = true
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(copyText)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [search, scroll, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 10, right: 12)
        for view in [search, scroll] { view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true }
        window.contentView = stack
        window.initialFirstResponder = search
    }

    private func reload() {
        all = History.entries()
        filter()
    }

    private func filter() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        shown = query.isEmpty ? all : all.filter { $0.text.localizedCaseInsensitiveContains(query) }
        table.reloadData()
        let count = query.isEmpty ? "\(all.count) dictations" : "\(shown.count) of \(all.count) dictations"
        footer.stringValue = "\(count) · recordings are kept for 30 days"
    }

    func controlTextDidChange(_ notification: Notification) {
        filter()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        shown.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = shown[row]
        let cell = tableView.makeView(withIdentifier: .init("cell"), owner: nil) as? EntryCell ?? EntryCell()
        cell.identifier = .init("cell")
        cell.show(entry)
        return cell
    }

    // MARK: Actions

    private var clicked: History.Entry? {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        return row >= 0 && row < shown.count ? shown[row] : nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let entry = clicked else { return }
        menu.addItem(withTitle: "Copy Text", action: #selector(copyText), keyEquivalent: "").target = self
        let hasRecording = entry.recordingURL != nil
        let playing = player?.isPlaying == true
        let play = menu.addItem(withTitle: playing ? "Stop Playing" : "Play Recording", action: #selector(togglePlayback), keyEquivalent: "")
        play.target = self
        play.isEnabled = hasRecording || playing
        let reveal = menu.addItem(withTitle: "Show Recording in Finder", action: #selector(revealRecording), keyEquivalent: "")
        reveal.target = self
        reveal.isEnabled = hasRecording
    }

    @objc func copy(_ sender: Any?) {
        copyText()
    }

    @objc private func copyText() {
        guard let entry = clicked else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.text, forType: .string)
    }

    @objc private func togglePlayback() {
        if player?.isPlaying == true {
            player?.stop()
            return
        }
        guard let url = clicked?.recordingURL else { return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.play()
    }

    @objc private func revealRecording() {
        guard let url = clicked?.recordingURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func windowWillClose(_ notification: Notification) {
        player?.stop()
    }
}

private final class EntryCell: NSTableCellView {
    private let meta = NSTextField(labelWithString: "")
    private let body = NSTextField(wrappingLabelWithString: "")

    private static let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .short
        format.doesRelativeDateFormatting = true
        return format
    }()

    init() {
        super.init(frame: .zero)
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        body.maximumNumberOfLines = 4
        body.cell?.truncatesLastVisibleLine = true
        body.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [meta, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ entry: History.Entry) {
        var parts = [Self.dateFormat.string(from: entry.date)]
        if let app = entry.app { parts.append(app) }
        parts.append(String(format: "%.0f s", entry.audioSeconds.rounded(.up)))
        meta.stringValue = parts.joined(separator: " · ")
        body.stringValue = entry.text.isEmpty ? "Nothing heard" : entry.text
        // Rows are reused, so the colour is set either way.
        body.textColor = entry.text.isEmpty ? .tertiaryLabelColor : .labelColor
        toolTip = entry.text.isEmpty ? nil : entry.text
    }
}
