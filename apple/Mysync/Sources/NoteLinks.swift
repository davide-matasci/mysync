import UIKit

/// What connects the editor to the other notes, as in the web app's editor.
struct NoteLinks {
    /// The notes that can be linked to.
    var targets: () -> [(id: String, title: String)] = { [] }
    /// A note's current title; nil if the note is gone.
    var title: (String) -> String? = { _ in nil }
    /// Makes a note with this title; gives back its id.
    var create: (String) -> String? = { _ in nil }
    /// Called when a link is tapped.
    var open: (String) -> Void = { _ in }
}

/// A link to another note, as the editor shows it. The note's text keeps the
/// other note's id in double square brackets, so the link survives a rename;
/// in its place the editor shows that note's current title. To the text
/// view it is one character: the cursor steps over it, Backspace removes it.
final class NoteLink: NSTextAttachment {
    static let pattern = try! NSRegularExpression(pattern: "\\[\\[([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\\]\\]")
    /// How many characters the link is in the note's text.
    static let length = 40

    let id: String
    private var drawn: String?

    init(id: String) {
        self.id = id
        super.init(data: nil, ofType: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    var text: String { "[[\(id)]]" }

    /// Draws the link with this title. False if it already looks like that.
    func draw(title: String?, traits: UITraitCollection) -> Bool {
        let key = "\(title ?? "\u{0}") \(traits.userInterfaceStyle.rawValue) \(MarkdownStyle.body.pointSize)"
        if key == drawn { return false }
        drawn = key
        let font = MarkdownStyle.body
        var shown = title ?? "deleted note"
        if shown.count > 40 { shown = shown.prefix(39) + "…" }
        var look: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: title == nil ? UIColor.secondaryLabel : UIColor.mysync]
        if title == nil { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let label = NSAttributedString(string: shown, attributes: look)
        let size = label.size()
        let box = CGSize(width: ceil(size.width) + 12, height: ceil(font.lineHeight))
        image = UIGraphicsImageRenderer(size: box).image { _ in
            traits.performAsCurrent {
                if title != nil {
                    UIColor.mysync.withAlphaComponent(0.12).setFill()
                    UIBezierPath(roundedRect: CGRect(origin: .zero, size: box), cornerRadius: 6).fill()
                }
                label.draw(at: CGPoint(x: 6, y: (box.height - size.height) / 2))
            }
        }
        bounds = CGRect(x: 0, y: font.descender, width: box.width, height: box.height)
        return true
    }
}

/// What the row above the keyboard offers for formatting, and what typing
/// "/" offers: the same list as the web app's. `prefix` commands mark the
/// whole line; the others put `before` and `after` around the cursor (or
/// around `sample`, selected so that typing replaces it).
struct SlashCommand {
    let label: String
    var prefix: String?
    var before = ""
    var sample = ""
    var after = ""
    var noteLink = false
    var table = false

    static let all: [SlashCommand] = [
        .init(label: "Heading 1", prefix: "# "),
        .init(label: "Heading 2", prefix: "## "),
        .init(label: "Heading 3", prefix: "### "),
        .init(label: "Bold", before: "**", after: "**"),
        .init(label: "Italic", before: "*", after: "*"),
        .init(label: "Strikethrough", before: "~~", after: "~~"),
        .init(label: "Bullet list", prefix: "- "),
        .init(label: "Numbered list", prefix: "1. "),
        .init(label: "Checklist", prefix: "- [ ] "),
        .init(label: "Quote", prefix: "> "),
        .init(label: "Link to a note", noteLink: true),
        .init(label: "Web link", before: "[", sample: "text", after: "](https://)"),
        .init(label: "Code", before: "`", after: "`"),
        .init(label: "Code block", before: "```\n", after: "\n```"),
        .init(label: "Divider", before: "---\n"),
        .init(label: "Table", table: true),
    ]

    /// The heading, list or quote mark a line already starts with.
    static let mark = try! NSRegularExpression(pattern: #"^(#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+\. |> )"#)
}
