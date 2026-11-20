import Foundation

/// Where the recording overlay appears when a recording starts.
enum RecordingOverlayPosition: String, CaseIterable, Identifiable {
    /// By the text cursor of the app being typed into, through Accessibility (positions only;
    /// see `FocusedTextLocator`). Falls back to the field, the window, then the status item.
    case nextToText
    /// Under the menu bar icon, where the user may drag it and leave it.
    case underMenuBarIcon

    var id: String { rawValue }
    var label: String {
        switch self {
        case .nextToText: "Next to Text"
        case .underMenuBarIcon: "Under Menu Bar Icon"
        }
    }
}
