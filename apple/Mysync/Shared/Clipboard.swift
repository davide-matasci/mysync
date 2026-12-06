import UIKit
import UniformTypeIdentifiers

/// How long something copied stays on the clipboard.
private let clipboardSeconds = 60.0

/// Puts a secret on the clipboard, for a minute and for this device only: it
/// is not handed to the user's other devices.
func copy(_ value: String) {
    UIPasteboard.general.setItems(
        [[UTType.utf8PlainText.identifier: value]],
        options: [.expirationDate: Date().addingTimeInterval(clipboardSeconds), .localOnly: true]
    )
}
