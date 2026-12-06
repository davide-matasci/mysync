import MysyncCore
import SwiftUI
import UIKit

/// The editor for a note's text. The text stays plain Markdown; the view
/// shows it styled and lines up its tables, as the web app's editor does.
/// SwiftUI's own TextEditor cannot do that, nor switch off smart dashes and
/// quotes, which turn `---` into `—-` and so break tables and code.
struct MarkdownTextView: UIViewRepresentable {
    /// What to show. It only replaces what is in the view where it differs.
    let text: String
    /// Called at once for every change the user makes.
    let changed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(changed: changed)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = EditorTextView()
        view.delegate = context.coordinator
        view.typingAttributes = MarkdownStyle.typing
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.smartInsertDeleteType = .no
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.backgroundColor = .clear
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.changed = changed
        context.coordinator.show(text)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var changed: (String) -> Void
        private weak var view: UITextView?
        private let placeholder = UILabel()
        private let bar = EditorBar()
        /// The tables in the text, as the core laid them out at the last change.
        private var tables: [TextTable] = []
        private var sent: String?

        init(changed: @escaping (String) -> Void) {
            self.changed = changed
        }

        func attach(to view: UITextView) {
            self.view = view
            placeholder.text = "Write something…"
            placeholder.font = MarkdownStyle.body
            placeholder.textColor = .placeholderText
            placeholder.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(placeholder)
            NSLayoutConstraint.activate([
                placeholder.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
                placeholder.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 17),
            ])
            bar.hide = { [weak view] in view?.resignFirstResponder() }
            view.inputAccessoryView = bar
            // Whether a table fits depends on how wide the view is.
            (view as? EditorTextView)?.resized = { [weak self] in self?.restyle() }
            restyle()
        }

        /// Brings in a text from outside: the note being opened, or a sync.
        /// Only the part that differs is replaced, so the cursor stays put.
        func show(_ text: String) {
            guard let view, view.text != text else { return }
            let (old, new) = (view.text as NSString, text as NSString)
            var start = 0
            let limit = min(old.length, new.length)
            while start < limit, old.character(at: start) == new.character(at: start) { start += 1 }
            var (oldEnd, newEnd) = (old.length, new.length)
            while oldEnd > start, newEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
                oldEnd -= 1
                newEnd -= 1
            }
            let insert = new.substring(with: NSRange(location: start, length: newEnd - start))
            var cursor = view.selectedRange.location
            if old.length == 0 {
                cursor = 0
            } else if cursor >= oldEnd {
                cursor += newEnd - oldEnd
            } else if cursor > start {
                cursor = newEnd
            }
            view.textStorage.replaceCharacters(in: NSRange(location: start, length: oldEnd - start), with: NSAttributedString(string: insert, attributes: MarkdownStyle.typing))
            view.selectedRange = NSRange(location: cursor, length: 0)
            sent = text
            restyle()
        }

        private func restyle() {
            guard let view else { return }
            placeholder.isHidden = !view.text.isEmpty
            // Not in the middle of composing a character: that would end it.
            if view.markedTextRange != nil { return }
            tables = tableLayout(text: view.text)
            let width = view.bounds.width - view.textContainerInset.left - view.textContainerInset.right - 2 * view.textContainer.lineFragmentPadding
            MarkdownStyle.apply(to: view.textStorage, tables: tables, width: width > 0 ? width : .greatestFiniteMagnitude)
            view.typingAttributes = MarkdownStyle.typing
            updateBar()
        }

        func textViewDidChange(_ view: UITextView) {
            if view.text != sent {
                sent = view.text
                changed(view.text)
            }
            restyle()
        }

        func textViewDidChangeSelection(_ view: UITextView) {
            updateBar()
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if text == "\n" { return !newTableRow() }
            if text == "\t" { return !moveCell(1) }
            return true
        }

        // ---------------------------------------------------------- tables
        // What Tab and Enter do in a table is the same as in the web app.

        private struct Place {
            let table: TextTable
            let row: Int
            let line: NSRange
            var cells: [TableCell] { table.rows[row] }
        }

        /// The table row the cursor is in, if it is in one.
        private func place() -> Place? {
            guard let view, view.selectedRange.length == 0 else { return nil }
            let lines = MarkdownStyle.lines(of: view.text as NSString)
            let cursor = view.selectedRange.location
            guard let index = lines.firstIndex(where: { cursor >= $0.location && cursor <= NSMaxRange($0) }) else { return nil }
            for table in tables {
                let row = index - Int(table.line)
                if row >= 0, row < table.rows.count { return Place(table: table, row: row, line: lines[index]) }
            }
            return nil
        }

        private func line(_ index: Int) -> NSRange? {
            guard let view else { return nil }
            let lines = MarkdownStyle.lines(of: view.text as NSString)
            return index >= 0 && index < lines.count ? lines[index] : nil
        }

        /// Goes to the next cell, and past the last one starts a new row;
        /// with -1 goes back. False when the cursor is not in a table.
        @discardableResult
        private func moveCell(_ step: Int) -> Bool {
            guard let view, let here = place() else { return false }
            let table = here.table
            let offset = view.selectedRange.location - here.line.location
            var row = here.row
            var cell = (here.cells.firstIndex { offset <= Int($0.to) } ?? here.cells.count - 1) + step
            // Off the end of a row: on to the next one, over the line of dashes.
            while cell < 0 || cell >= table.rows[row].count {
                row += step
                if row == 1 { row += step }
                if row < 0 { return true }
                if row >= table.rows.count {
                    guard let last = line(Int(table.line) + table.rows.count - 1) else { return true }
                    let end = NSMaxRange(last)
                    edit(NSRange(location: end, length: 0), "\n" + tableRow(columns: UInt32(table.rows[0].count)), cursor: end + 3)
                    return true
                }
                cell = step > 0 ? 0 : table.rows[row].count - 1
            }
            guard let target = line(Int(table.line) + row) else { return true }
            view.selectedRange = NSRange(location: target.location + Int(table.rows[row][cell].textTo), length: 0)
            view.scrollRangeToVisible(view.selectedRange)
            return true
        }

        /// Enter in a table starts a new row below rather than breaking the
        /// row in two. In a last row that is still empty it ends the table.
        @discardableResult
        private func newTableRow() -> Bool {
            guard let view, let here = place(), view.selectedRange.location != here.line.location else { return false }
            let table = here.table
            let blank = here.cells.allSatisfy { $0.textFrom == $0.textTo }
            if blank, here.row > 1, here.row == table.rows.count - 1 {
                edit(here.line, "", cursor: here.line.location)
                return true
            }
            // Under the heading, the new row goes below the line of dashes.
            guard let after = line(Int(table.line) + max(here.row, 1)) else { return false }
            let end = NSMaxRange(after)
            edit(NSRange(location: end, length: 0), "\n" + tableRow(columns: UInt32(table.rows[0].count)), cursor: end + 3)
            return true
        }

        /// A change the editor makes itself; it can be undone like typing.
        private func edit(_ range: NSRange, _ text: String, cursor: Int) {
            guard let view,
                  let from = view.position(from: view.beginningOfDocument, offset: range.location),
                  let to = view.position(from: from, offset: range.length),
                  let span = view.textRange(from: from, to: to) else { return }
            view.replace(span, withText: text)
            view.selectedRange = NSRange(location: cursor, length: 0)
            textViewDidChange(view)
            view.scrollRangeToVisible(view.selectedRange)
        }

        /// The row above the keyboard: what helps where the cursor is.
        private func updateBar() {
            if place() == nil {
                bar.show([])
            } else {
                bar.show([
                    .init(title: "Previous cell", image: "arrow.left.to.line") { [weak self] in self?.moveCell(-1) },
                    .init(title: "Next cell", image: "arrow.right.to.line") { [weak self] in self?.moveCell(1) },
                    .init(title: "New row", image: "plus") { [weak self] in self?.newTableRow() },
                ])
            }
        }
    }
}

/// A text view that says when its width changes.
final class EditorTextView: UITextView {
    var resized: () -> Void = {}
    private var width: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.width != width {
            width = bounds.width
            resized()
        }
    }
}

/// The row of buttons above the keyboard.
final class EditorBar: UIInputView {
    struct Item {
        let title: String
        var image: String?
        let action: () -> Void
    }

    var hide: () -> Void = {}
    private let stack = UIStackView()
    private var titles: [String] = []

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 48), inputViewStyle: .keyboard)
        let scroll = UIScrollView()
        scroll.showsHorizontalScrollIndicator = false
        stack.axis = .horizontal
        stack.spacing = 8
        var down = UIButton.Configuration.plain()
        down.image = UIImage(systemName: "keyboard.chevron.compact.down")
        let close = UIButton(configuration: down, primaryAction: UIAction { [weak self] _ in self?.hide() })
        close.accessibilityLabel = "Hide keyboard"
        close.tintColor = .mysync
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [scroll, stack, close] { view.translatesAutoresizingMaskIntoConstraints = false }
        scroll.addSubview(stack)
        addSubview(scroll)
        addSubview(close)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: close.leadingAnchor),
            close.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            scroll.contentLayoutGuide.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func show(_ items: [Item]) {
        // The same buttons again: leave them, so that a tap in progress lands.
        if items.map(\.title) == titles { return }
        titles = items.map(\.title)
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            var look = UIButton.Configuration.gray()
            look.title = item.title
            look.image = item.image.flatMap { UIImage(systemName: $0) }
            look.imagePadding = 5
            look.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(scale: .small)
            look.cornerStyle = .capsule
            look.buttonSize = .small
            look.baseForegroundColor = .mysync
            stack.addArrangedSubview(UIButton(configuration: look, primaryAction: UIAction { _ in item.action() }))
        }
    }
}
