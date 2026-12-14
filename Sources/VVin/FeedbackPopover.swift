import AppKit

// The feedback box drops down from the menu bar icon, like the system's own menu bar popovers.
final class FeedbackPopover: NSObject, NSPopoverDelegate, NSTextFieldDelegate {
    private static var current: FeedbackPopover?

    private let popover = NSPopover()
    private let note = NSTextField()
    private let save = NSButton(title: "Save", target: nil, action: nil)
    private let requiresNote: Bool
    private let onSave: (String) -> Void

    static func show(from anchor: NSView, title: String, quote: String?, placeholder: String, requiresNote: Bool, onSave: @escaping (String) -> Void) {
        current?.popover.close()
        let box = FeedbackPopover(title: title, quote: quote, placeholder: placeholder, requiresNote: requiresNote, onSave: onSave)
        current = box
        NSApp.activate(ignoringOtherApps: true)
        box.popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        box.popover.contentViewController!.view.window?.makeFirstResponder(box.note)
    }

    private init(title: String, quote: String?, placeholder: String, requiresNote: Bool, onSave: @escaping (String) -> Void) {
        self.onSave = onSave
        self.requiresNote = requiresNote
        super.init()

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)

        var rows: [NSView] = [heading]
        if let quote {
            let label = NSTextField(wrappingLabelWithString: quote)
            label.textColor = .secondaryLabelColor
            label.maximumNumberOfLines = 3
            label.preferredMaxLayoutWidth = 288
            label.cell?.truncatesLastVisibleLine = true
            rows.append(label)
        }

        note.placeholderString = placeholder
        note.bezelStyle = .roundedBezel
        note.usesSingleLineMode = false
        note.cell?.wraps = true
        note.cell?.isScrollable = false
        note.heightAnchor.constraint(equalToConstant: 52).isActive = true
        rows.append(note)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        save.target = self
        save.action = #selector(savePressed)
        save.isEnabled = !requiresNote
        note.delegate = self
        save.keyEquivalent = "\r"
        save.bezelColor = Style.violet
        let buttons = NSStackView(views: [NSView(), cancel, save])
        rows.append(buttons)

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
    }

    func controlTextDidChange(_ notification: Notification) {
        save.isEnabled = !requiresNote || !note.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func savePressed() {
        onSave(note.stringValue)
        popover.close()
    }

    @objc private func cancelPressed() {
        popover.close()
    }

    func popoverDidClose(_ notification: Notification) {
        if Self.current === self { Self.current = nil }
    }
}
