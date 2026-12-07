import MysyncCore
import SwiftUI

/// One line or one group of a search. This is only the form, in the shape
/// the core reads (see app-web/src/notes/search.js); what it finds is the core's
/// to say.
final class QueryNode: Identifiable {
    let isGroup: Bool
    var op = "and"
    var not = false
    var field = "any"
    /// How a counting line compares: eq, lt, gt, le or ge.
    var cmp = "eq"
    var value = ""
    var items: [QueryNode] = []

    private init(isGroup: Bool) {
        self.isGroup = isGroup
    }

    static func condition(_ value: String = "") -> QueryNode {
        let node = QueryNode(isGroup: false)
        node.value = value
        return node
    }

    static func group(_ items: [QueryNode]? = nil) -> QueryNode {
        let node = QueryNode(isGroup: true)
        node.items = items ?? [condition()]
        return node
    }

    init?(json: Any?) {
        guard let fields = json as? [String: Any], let kind = fields["kind"] as? String else { return nil }
        isGroup = kind == "group"
        not = fields["not"] as? Bool ?? false
        op = fields["op"] as? String ?? "and"
        field = fields["field"] as? String ?? "any"
        cmp = fields["cmp"] as? String ?? "eq"
        value = fields["value"] as? String ?? ""
        items = (fields["items"] as? [Any] ?? []).compactMap { QueryNode(json: $0) }
    }

    convenience init?(text: String?) {
        guard let data = text?.data(using: .utf8) else { return nil }
        self.init(json: try? JSONSerialization.jsonObject(with: data))
    }

    /// Whether the line compares a number (of tags, of characters in the title).
    var counts: Bool { countNames[field] != nil }

    private var fields: [String: Any] {
        if isGroup { return ["kind": "group", "op": op, "not": not, "items": items.map(\.fields)] }
        var fields: [String: Any] = ["kind": "cond", "field": field, "not": not, "value": value]
        if counts { fields["cmp"] = cmp }
        return fields
    }

    var json: String {
        String(data: (try? JSONSerialization.data(withJSONObject: fields)) ?? Data(), encoding: .utf8) ?? "{}"
    }
}

/// The form a search is put together in, and where it is saved as a view.
struct SearchView: View {
    @ObservedObject var notes: NotesModel
    /// The view being edited, if any.
    let editing: SavedView?
    /// Called with the search to show, or with the id of the view just saved.
    let done: (_ queryJson: String?, _ viewId: String?) -> Void

    @State private var root: QueryNode
    @State private var revision = 0
    @State private var name: String
    @State private var confirmingDelete = false
    @Environment(\.dismiss) private var dismiss

    init(notes: NotesModel, editing: SavedView?, start: String?, done: @escaping (String?, String?) -> Void) {
        self.notes = notes
        self.editing = editing
        self.done = done
        _root = State(initialValue: QueryNode(text: editing?.queryJson ?? start) ?? .group())
        _name = State(initialValue: editing?.name ?? "")
    }

    private var info: QueryInfo? { try? describeQuery(queryJson: root.json) }
    private var blank: Bool { info?.blank ?? true }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    QueryGroupView(node: root, parent: nil, tags: notes.tags.map(\.tag), revision: revision) { revision += 1 }

                    if !blank, let info {
                        let count = notes.matching(root.json).count
                        VStack(alignment: .leading, spacing: 4) {
                            Text(info.description).font(.subheadline)
                            Text("\(count) note\(count == 1 ? "" : "s")").font(.footnote).foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text(editing == nil ? "Keep this search" : "View").font(.headline)
                        TextField("Name of the view", text: $name)
                            .textFieldStyle(.roundedBorder)
                        HStack {
                            Button(editing == nil ? "Save as view" : "Save view") {
                                let id = notes.saveView(editing?.id, name: name.trimmingCharacters(in: .whitespaces), queryJson: root.json)
                                done(nil, id)
                                dismiss()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || blank)
                            if editing != nil {
                                Spacer()
                                Button("Delete view", role: .destructive) { confirmingDelete = true }
                            }
                        }
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(editing == nil ? "Search" : "Edit view")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Show") {
                        done(root.json, nil)
                        dismiss()
                    }
                    .disabled(blank)
                }
            }
            .confirmationDialog("Delete the view “\(editing?.name ?? "")”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete view", role: .destructive) {
                    if let editing { notes.deleteView(editing.id) }
                    done(nil, nil)
                    dismiss()
                }
            } message: {
                Text("The notes it shows are not touched.")
            }
        }
    }
}

private let fieldNames = [
    ("any", "Anywhere"), ("title", "Title"), ("content", "Content"), ("tag", "Tag"),
    ("tagcount", "Tag count"), ("titlelength", "Title length"),
]
/// The fields that compare a number, each with what the number counts.
private let countNames = ["tagcount": "Number of tags", "titlelength": "Number of characters"]
private let comparisons = [("eq", "=", "Exactly"), ("lt", "<", "Fewer than"), ("gt", ">", "More than"), ("le", "≤", "At most"), ("ge", "≥", "At least")]

private struct QueryGroupView: View {
    let node: QueryNode
    let parent: QueryNode?
    let tags: [String]
    /// Only so that the form is drawn again after a change.
    let revision: Int
    let changed: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if parent != nil { NotButton(node: node, changed: changed) }
                Picker("How the lines combine", selection: Binding(get: { node.op }, set: { node.op = $0; changed() })) {
                    Text("All of these").tag("and")
                    Text("Any of these").tag("or")
                }
                .pickerStyle(.segmented)
                if let parent { RemoveButton(node: node, parent: parent, changed: changed) }
            }
            ForEach(node.items) { item in
                if item.isGroup {
                    QueryGroupView(node: item, parent: node, tags: tags, revision: revision, changed: changed)
                } else {
                    QueryConditionView(node: item, parent: node, tags: tags, revision: revision, changed: changed)
                }
            }
            HStack(spacing: 16) {
                Button { node.items.append(.condition()); changed() } label: { Label("Condition", systemImage: "plus") }
                Button { node.items.append(.group()); changed() } label: { Label("Group", systemImage: "plus.rectangle.on.rectangle") }
            }
            .font(.subheadline.weight(.medium))
        }
        .padding(parent == nil ? 16 : 12)
        .background(
            parent == nil ? Color(.secondarySystemGroupedBackground) : Color.mysync.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }
}

private struct QueryConditionView: View {
    let node: QueryNode
    let parent: QueryNode
    let tags: [String]
    let revision: Int
    let changed: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            NotButton(node: node, changed: changed)
            Picker("Where to look", selection: Binding(get: { node.field }, set: { node.field = $0; node.value = ""; node.cmp = "eq"; changed() })) {
                ForEach(fieldNames, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden()
            .fixedSize()
            if node.counts {
                Picker("How to compare", selection: Binding(get: { node.cmp }, set: { node.cmp = $0; changed() })) {
                    ForEach(comparisons, id: \.0) { Text($0.1).accessibilityLabel($0.2).tag($0.0) }
                }
                .labelsHidden()
                .fixedSize()
                // Only digits: anything else would make the line say nothing.
                TextField("Number", text: Binding(get: { node.value }, set: { node.value = $0.filter { "0123456789".contains($0) }; changed() }))
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 44)
                    .accessibilityLabel(countNames[node.field] ?? "Number")
            } else if node.field == "tag" {
                // A tag the search names stays offered when no note has it any more.
                let known = (node.value.isEmpty || tags.contains(node.value) ? [] : [node.value]) + tags
                Picker("Tag", selection: Binding(get: { node.value }, set: { node.value = $0; changed() })) {
                    Text(known.isEmpty ? "No tags yet" : "Choose a tag…").tag("")
                    ForEach(known, id: \.self) { Text("#\($0)").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Text", text: Binding(get: { node.value }, set: { node.value = $0; changed() }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
            }
            RemoveButton(node: node, parent: parent, changed: changed)
        }
    }
}

/// Matches the notes the line or group does not match.
private struct NotButton: View {
    let node: QueryNode
    let changed: () -> Void

    var body: some View {
        Button { node.not.toggle(); changed() } label: {
            Text("NOT")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .foregroundStyle(node.not ? Color(.systemBackground) : .secondary)
                .background(node.not ? Color.orange : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(node.not ? "Not: on" : "Not: off")
    }
}

private struct RemoveButton: View {
    let node: QueryNode
    let parent: QueryNode
    let changed: () -> Void

    var body: some View {
        Button { parent.items.removeAll { $0 === node }; changed() } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove")
    }
}
