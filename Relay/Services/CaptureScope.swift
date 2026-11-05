import Foundation

/// What region a finished annotation captures.
enum CaptureScope: String, CaseIterable, Identifiable {
    case crop        // crop to the drawn marks (per-shape padding)
    case window      // the app window drawn on, with the marks burned in
    case fullScreen  // the entire display, with the marks burned in

    var id: String { rawValue }
    var label: String {
        switch self {
        case .crop: "Crop to mark"
        case .window: "Window"
        case .fullScreen: "Full screen"
        }
    }
}
