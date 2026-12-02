import Combine
import Foundation

/// Settings' pages, listed in its sidebar under their groups (Lilt's `SettingsPage`,
/// Lilt/Views/SettingsPages.swift). The page last looked at is kept, so Settings opens where it
/// was left.
enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
    case general
    case recording, afterDictation, prompt, capture, dictionary, history
    case shortcuts, integrations, about

    /// Where the page last looked at is kept, in the standard defaults beside every setting.
    static let key = "settingsPage"

    var id: Self { self }

    /// The sidebar's groups, in order, untitled, the gaps between them saying where one ends, as
    /// Lilt's are: Relay itself first; then a dictation's way through it, from the recording to
    /// what's done with it after, what it's turned into, what's captured with it, the words it's
    /// corrected with and what's been captured so far; then how Relay is reached (its keys, other
    /// apps) and Relay's own page.
    static let groups: [(title: String?, pages: [SettingsPage])] = [
        (nil, [.general]),
        (nil, [.recording, .afterDictation, .prompt, .capture, .dictionary, .history]),
        (nil, [.shortcuts, .integrations, .about]),
    ]

    /// Every page in the sidebar's order.
    static var ordered: [SettingsPage] { groups.flatMap(\.pages) }

    /// The page a name typed in the sidebar leads to: the first whose name starts with it; or,
    /// one letter typed again and again that no name starts with, the next page after `selection`
    /// starting with that letter, round to the first, as Finder steps through names.
    static func typed(_ typed: String, from selection: SettingsPage) -> SettingsPage? {
        let pages = ordered
        func starts(_ page: SettingsPage, with prefix: String) -> Bool { page.title.lowercased().hasPrefix(prefix) }
        if let match = pages.first(where: { starts($0, with: typed) }) { return match }
        guard let letter = typed.first, typed.allSatisfy({ $0 == letter }) else { return nil }
        let matching = pages.filter { starts($0, with: String(letter)) }
        guard let index = matching.firstIndex(of: selection) else { return matching.first }
        return matching[(index + 1) % matching.count]
    }

    /// The page `stored` names: a page, or one of the popover's old section names, opening on the
    /// page its rows went to; anything else (nothing stored yet) on the first page.
    static func stored(_ stored: String?) -> SettingsPage {
        guard let stored else { return .general }
        if let page = SettingsPage(rawValue: stored) { return page }
        return legacy[stored.lowercased()] ?? .general
    }

    /// The sections the popover's settings page had, by name, and the page each one's rows are on
    /// now, so an old name in a link still lands somewhere sensible.
    static let legacy: [String: SettingsPage] = [
        "application": .general,
        "behavior": .recording,
        "voice": .recording,
        "annotation": .capture,
        "integration": .integrations,
    ]

    var title: String {
        switch self {
        case .general: "General"
        case .recording: "Recording"
        case .afterDictation: "After Dictation"
        case .prompt: "Prompt"
        case .capture: "Capture"
        case .dictionary: "Dictionary"
        case .history: "History"
        case .shortcuts: "Shortcuts"
        case .integrations: "Integrations"
        case .about: "About"
        }
    }

    /// The page's symbol, in white on its icon's square.
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .recording: "mic.fill"
        case .afterDictation: "doc.on.clipboard.fill"
        case .prompt: "text.bubble.fill"
        case .capture: "camera.fill"
        case .dictionary: "character.book.closed.fill"
        case .history: "clock.fill"
        case .shortcuts: "command"
        case .integrations: "puzzlepiece.extension.fill"
        case .about: "info.circle.fill"
        }
    }
}

/// A page inside one of Settings' pages, reached from a row on it, as the deeper settings are.
enum SettingsSubpage: String, Hashable, CaseIterable, Sendable {
    case audio, annotation

    var parent: SettingsPage {
        switch self {
        case .audio: .recording
        case .annotation: .capture
        }
    }

    var title: String {
        switch self {
        case .audio: "Audio"
        case .annotation: "Annotation"
        }
    }

    var symbol: String {
        switch self {
        case .audio: "waveform"
        case .annotation: "scribble"
        }
    }
}

/// A link to a page of Settings (or a page inside one), as Lilt's footers link their
/// cross-references: `relay-settings://<page>/<Subpage>`, which Settings opens itself.
enum SettingsLink {
    static let scheme = "relay-settings"

    static func url(_ page: SettingsPage, _ subpage: SettingsSubpage? = nil) -> String {
        "\(scheme)://\(page.rawValue)" + (subpage.map { "/\($0.title)" } ?? "")
    }

    /// The page `url` names and the page inside it, if it names one of that page's; nil for
    /// anything that isn't a Settings link. A subpage of another page is left out, so the link
    /// still lands on the page it names.
    static func target(_ url: URL) -> (page: SettingsPage, subpage: SettingsSubpage?)? {
        guard url.scheme == scheme, let host = url.host() else { return nil }
        let page = SettingsPage(rawValue: host) ?? SettingsPage.legacy[host.lowercased()]
        guard let page else { return nil }
        let name = url.pathComponents.dropFirst().first
        return (page, SettingsSubpage.allCases.first { $0.title == name && $0.parent == page })
    }
}

/// A page of Settings asked for from somewhere else in Relay (the status item's right-click, a
/// link): Settings opens on it, or, already open, shows it (Lilt's `SettingsRoute`).
@MainActor
final class SettingsRoute: ObservableObject {
    /// How many pages have been asked for, which Settings watches.
    @Published private(set) var asks = 0
    private var asked: (page: SettingsPage, path: [SettingsSubpage])?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The page Settings opens on: the one it was left on.
    var storedPage: SettingsPage { SettingsPage.stored(defaults.string(forKey: SettingsPage.key)) }

    /// Keeps `page` as the one Settings opens on.
    func remember(_ page: SettingsPage) {
        defaults.set(page.rawValue, forKey: SettingsPage.key)
    }

    /// `page`, inside `path`, for Settings to show, and kept as the page it opens on. A path that
    /// isn't inside `page` is dropped, so the page itself still shows.
    func ask(_ page: SettingsPage, _ path: [SettingsSubpage] = []) {
        remember(page)
        asked = (page, path.allSatisfy { $0.parent == page } ? path : [])
        asks += 1
    }

    /// The page asked for, once.
    func take() -> (page: SettingsPage, path: [SettingsSubpage])? {
        defer { asked = nil }
        return asked
    }
}
