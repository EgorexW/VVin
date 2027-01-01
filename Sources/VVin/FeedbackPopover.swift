import AppKit

// The feedback box drops down from the menu bar icon, like the system's own menu bar popovers.
// With a last dictation it asks how that one felt; without one it's just a note.
final class FeedbackPopover: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    private static var current: FeedbackPopover?
    private static let kinds: [Feedback.Kind] = [.right, .wrong, .general]

    private let popover = NSPopover()
    private let verdict = NSSegmentedControl(labels: ["Felt Right", "Felt Wrong", "Something Else"], trackingMode: .selectOne, target: nil, action: nil)
    private let note = NSTextField()
    private let save = NSButton(title: "Save", target: nil, action: nil)
    private let hasDictation: Bool
    private var previousApp: NSRunningApplication?
    private let onSave: (Feedback.Kind, String) -> Void

    static func show(from anchor: NSView, quote: String?, verdict: Feedback.Kind?, onSave: @escaping (Feedback.Kind, String) -> Void) {
        let replaced = current
        current = nil
        replaced?.popover.close()
        let box = FeedbackPopover(quote: quote, onSave: onSave)
        current = box
        if let verdict, let index = kinds.firstIndex(of: verdict) {
            box.verdict.selectedSegment = index
            box.updateSave()
        }
        let front = NSWorkspace.shared.frontmostApplication
        box.previousApp = front == .current ? replaced?.previousApp : front
        NSApp.activate(ignoringOtherApps: true)
        box.popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        box.popover.contentViewController!.view.window?.makeFirstResponder(box.note)
    }

    private init(quote: String?, onSave: @escaping (Feedback.Kind, String) -> Void) {
        self.onSave = onSave
        hasDictation = quote != nil
        super.init()

        let heading = NSTextField(labelWithString: hasDictation ? "How did the last dictation feel?" : "Feedback")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)

        var rows: [NSView] = [heading]
        if let quote {
            let label = NSTextField(wrappingLabelWithString: quote)
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 3
            label.preferredMaxLayoutWidth = 288
            label.cell?.truncatesLastVisibleLine = true
            rows.append(label)
            verdict.target = self
            verdict.action = #selector(updateSave)
            verdict.segmentDistribution = .fillEqually
            rows.append(verdict)
        }

        note.placeholderString = "Note (dictating works too)"
        note.bezelStyle = .roundedBezel
        note.usesSingleLineMode = false
        note.cell?.wraps = true
        note.cell?.isScrollable = false
        note.delegate = self
        note.heightAnchor.constraint(equalToConstant: 52).isActive = true
        rows.append(note)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        save.target = self
        save.action = #selector(savePressed)
        save.keyEquivalent = "\r"
        save.bezelColor = Style.violet
        rows.append(NSStackView(views: [NSView(), cancel, save]))

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: note)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.widthAnchor.constraint(equalToConstant: 320).isActive = true
        for row in rows.dropFirst() { row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true }

        let controller = NSViewController()
        controller.view = stack
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
        updateSave()
    }

    private var kind: Feedback.Kind {
        hasDictation && verdict.selectedSegment >= 0 ? Self.kinds[verdict.selectedSegment] : .general
    }

    // Felt right or wrong says something on its own; anything else needs a note.
    @objc private func updateSave() {
        let hasNote = !note.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        save.isEnabled = kind == .general ? hasNote : true
    }

    func controlTextDidChange(_ notification: Notification) {
        updateSave()
    }

    @objc private func savePressed() {
        onSave(kind, note.stringValue)
        popover.close()
    }

    @objc private func cancelPressed() {
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        guard Self.current === self else { return }
        Self.current = nil
        // Otherwise VVin stays in front with no window, and the next dictation is pasted nowhere (2026-12-31). When
        // the box closed because he clicked another app, that app is already in front.
        guard NSApp.isActive, let previousApp else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate()
    }
}
