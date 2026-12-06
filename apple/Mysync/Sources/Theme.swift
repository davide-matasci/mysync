import SwiftUI
import UIKit

extension UIColor {
    /// The web app's green, lighter in the dark.
    static let mysync = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.50, green: 0.77, blue: 0.68, alpha: 1)
            : UIColor(red: 0.18, green: 0.36, blue: 0.31, alpha: 1)
    }
}

extension Color {
    static let mysync = Color(UIColor.mysync)
}

/// A tag as a small capsule.
struct TagChip: View {
    let text: String
    var systemImage: String?
    var selected = false

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.footnote.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(selected ? Color(.systemBackground) : Color.mysync)
        .background(selected ? Color.mysync : Color.mysync.opacity(0.12), in: Capsule())
    }
}

/// When a note last changed: the time if that was today, else the date.
func when(_ milliseconds: Int64) -> String {
    let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    return date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: Calendar.current.isDateInToday(date) ? .shortened : .omitted)
}

/// What a screen says when it has nothing to show.
struct EmptyState: View {
    let systemImage: String
    let title: String
    var hint = ""

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(Color.mysync.opacity(0.7))
            Text(title).font(.title3.weight(.semibold))
            if !hint.isEmpty {
                Text(hint).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(32)
    }
}

/// "1 note", "3 notes".
func howMany(_ count: some BinaryInteger) -> String {
    "\(count) note\(count == 1 ? "" : "s")"
}
