import AppKit

/// Shows a "Lock Anyway" warning with an OK button and waits for it to close.
func presentErrorAlert(_ message: String) {
    let alert = NSAlert()
    alert.messageText = "Lock Anyway"
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.runModal()
}
