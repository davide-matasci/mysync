import SwiftUI
import UIKit

/// A plain text view for Markdown, shown as it is. SwiftUI's own TextEditor
/// cannot switch off smart dashes and quotes, which turn `---` into `—-` and
/// so break tables and code.
struct MarkdownTextView: UIViewRepresentable {
    /// What to show. It only replaces what is in the view when it differs.
    let text: String
    /// Called at once for every change the user makes.
    let changed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(changed: changed)
    }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.smartInsertDeleteType = .no
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.changed = changed
        guard view.text != text else { return }
        // The text changed underneath (a sync): keep the cursor where it was.
        let selection = view.selectedRange
        view.text = text
        let length = (text as NSString).length
        view.selectedRange = NSRange(location: min(selection.location, length), length: 0)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var changed: (String) -> Void

        init(changed: @escaping (String) -> Void) {
            self.changed = changed
        }

        func textViewDidChange(_ view: UITextView) {
            changed(view.text)
        }
    }
}
