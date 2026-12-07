import MysyncCore
import SwiftUI
import UIKit

/// One line of a list in the form: a number, an email address or a website.
private struct Line: Identifiable, Equatable {
    let id = UUID()
    var label = ""
    var value = ""

    static func == (a: Line, b: Line) -> Bool { a.label == b.label && a.value == b.value }
}

/// One address in the form.
private struct Place: Identifiable, Equatable {
    let id = UUID()
    var label = ""
    var street = ""
    var city = ""
    var region = ""
    var postcode = ""
    var country = ""

    var filled: Bool { ![street, city, region, postcode, country].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

    static func == (a: Place, b: Place) -> Bool {
        a.label == b.label && a.street == b.street && a.city == b.city && a.region == b.region && a.postcode == b.postcode && a.country == b.country
    }
}

/// What is in the form, in a shape the form can hold.
private struct Draft: Equatable {
    var given = ""
    var family = ""
    var middle = ""
    var nickname = ""
    var company = ""
    var job = ""
    var phones: [Line] = []
    var emails: [Line] = []
    var websites: [Line] = []
    var addresses: [Place] = []
    var birthday = ""
    var notes = ""

    init() {}

    init(_ typed: TypedContact) {
        (given, family, middle, nickname) = (typed.given, typed.family, typed.middle, typed.nickname)
        (company, job) = (typed.company, typed.job)
        phones = typed.phones.map { Line(label: $0.label, value: $0.value) }
        emails = typed.emails.map { Line(label: $0.label, value: $0.value) }
        websites = typed.websites.map { Line(label: $0.label, value: $0.value) }
        addresses = typed.addresses.map {
            Place(label: $0.label, street: $0.street, city: $0.city, region: $0.region, postcode: $0.postcode, country: $0.country)
        }
        (birthday, notes) = (typed.birthday, typed.notes)
    }

    /// As the core takes it. A line with nothing typed in it is left out, so
    /// that adding an empty one is no change.
    var typed: TypedContact {
        let entries = { (lines: [Line]) in
            lines.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }.map { ContactEntry(label: $0.label, value: $0.value) }
        }
        return TypedContact(
            given: given, family: family, middle: middle, nickname: nickname, company: company, job: job,
            phones: entries(phones), emails: entries(emails), websites: entries(websites),
            addresses: addresses.filter(\.filled).map {
                ContactAddress(label: $0.label, street: $0.street, city: $0.city, region: $0.region, postcode: $0.postcode, country: $0.country)
            },
            birthday: birthday, notes: notes
        )
    }
}

/// The form a contact is filled in on: a new one, or one being changed.
struct ContactEditView: View {
    @ObservedObject var contacts: ContactsModel
    /// The contact being changed; nil for a new one.
    let id: String?
    /// Called with the contact's id once it is stored.
    let saved: (String) -> Void

    @State private var draft = Draft()
    /// What the form started with, to tell whether anything was typed.
    @State private var before = Draft().typed
    @State private var problem = ""
    @State private var confirmingDiscard = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("First name", text: $draft.given).textContentType(.givenName)
                    TextField("Last name", text: $draft.family).textContentType(.familyName)
                    TextField("Company", text: $draft.company).textContentType(.organizationName)
                    TextField("Job title", text: $draft.job).textContentType(.jobTitle)
                }
                .textInputAutocapitalization(.words)
                Section("Phone") {
                    ForEach($draft.phones) { $line in
                        LineRow(line: $line, prompt: "Number", keyboard: .phonePad, labels: ["mobile", "home", "work", "main", "other"])
                    }
                    .onDelete { draft.phones.remove(atOffsets: $0) }
                    Button { draft.phones.append(Line(label: "mobile")) } label: { Label("Add phone number", systemImage: "plus.circle.fill") }
                }
                Section("Email") {
                    ForEach($draft.emails) { $line in
                        LineRow(line: $line, prompt: "Email address", keyboard: .emailAddress, labels: ["home", "work", "other"])
                    }
                    .onDelete { draft.emails.remove(atOffsets: $0) }
                    Button { draft.emails.append(Line(label: "home")) } label: { Label("Add email address", systemImage: "plus.circle.fill") }
                }
                Section("Address") {
                    ForEach($draft.addresses) { $place in
                        PlaceRow(place: $place)
                    }
                    .onDelete { draft.addresses.remove(atOffsets: $0) }
                    Button { draft.addresses.append(Place(label: "home")) } label: { Label("Add address", systemImage: "plus.circle.fill") }
                }
                Section("Website") {
                    ForEach($draft.websites) { $line in
                        LineRow(line: $line, prompt: "example.org", keyboard: .URL, labels: ["home", "work", "other"])
                    }
                    .onDelete { draft.websites.remove(atOffsets: $0) }
                    Button { draft.websites.append(Line(label: "home")) } label: { Label("Add website", systemImage: "plus.circle.fill") }
                }
                Section {
                    TextField("Middle name", text: $draft.middle)
                        .textContentType(.middleName)
                        .textInputAutocapitalization(.words)
                    TextField("Nickname", text: $draft.nickname)
                        .textInputAutocapitalization(.words)
                    TextField("Birthday", text: $draft.birthday, prompt: Text("Birthday, as 1990-05-17"))
                        .keyboardType(.numbersAndPunctuation)
                } footer: {
                    Text("A birthday without its year is written --05-17.")
                }
                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...)
                        .textInputAutocapitalization(.sentences)
                }
                if !problem.isEmpty {
                    Section { Text(problem).foregroundStyle(.red) }
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(id == nil ? "New contact" : "Edit contact")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft.typed == before { dismiss() } else { confirmingDiscard = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(draft.typed == before)
                }
            }
            .confirmationDialog("Discard what you typed?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
        }
        // A slip of the finger must not lose what was typed.
        .interactiveDismissDisabled(draft.typed != before)
        .onAppear {
            if let id, let contact = contacts.contact(id) {
                draft = Draft(contact.typed)
            }
            before = draft.typed
        }
    }

    private func save() {
        do {
            let stored = try contacts.save(id, draft.typed)
            contacts.say(id == nil ? "Contact added." : "Contact saved.")
            saved(stored)
            dismiss()
        } catch {
            // What the core will not store, such as a birthday that is no day.
            problem = words(error).prefix(1).uppercased() + words(error).dropFirst() + "."
        }
    }
}

/// What a line is: one of the usual labels, one of the user's own, or none.
private struct LabelMenu: View {
    @Binding var label: String
    let labels: [String]
    @State private var naming = false
    @State private var custom = ""

    var body: some View {
        Menu {
            ForEach(labels, id: \.self) { name in
                Button(name) { label = name }
            }
            Button("Custom label…") {
                custom = labels.contains(label) ? "" : label
                naming = true
            }
            if !label.isEmpty {
                Button("No label", role: .destructive) { label = "" }
            }
        } label: {
            HStack(spacing: 2) {
                Text(label.isEmpty ? "label" : label).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline)
            .foregroundStyle(label.isEmpty ? Color.secondary : Color.mysync)
            .frame(width: 84, alignment: .leading)
        }
        .alert("Label", isPresented: $naming) {
            TextField("Such as “boat”", text: $custom)
            Button("OK") { label = custom.trimmingCharacters(in: .whitespaces) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

private struct LineRow: View {
    @Binding var line: Line
    let prompt: String
    let keyboard: UIKeyboardType
    let labels: [String]

    var body: some View {
        HStack {
            LabelMenu(label: $line.label, labels: labels)
            TextField(prompt, text: $line.value)
                .keyboardType(keyboard)
        }
    }
}

private struct PlaceRow: View {
    @Binding var place: Place

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabelMenu(label: $place.label, labels: ["home", "work", "other"])
            TextField("Street", text: $place.street, axis: .vertical)
                .lineLimit(1...4)
            HStack {
                TextField("Postcode", text: $place.postcode)
                    .textInputAutocapitalization(.characters)
                    .frame(maxWidth: 110)
                TextField("City", text: $place.city)
            }
            TextField("State or region", text: $place.region)
            TextField("Country", text: $place.country)
        }
        .textInputAutocapitalization(.words)
        .padding(.vertical, 2)
    }
}
