// Standalone test harness for the Settings window's pages and links (SettingsPage, SettingsSubpage,
// SettingsLink, SettingsRoute). Run with:
//   cat Relay/Models/SettingsPage.swift RelayTests/settings-page-harness.swift > /tmp/sp-test.swift \
//       && swiftc -parse-as-library -swift-version 6 /tmp/sp-test.swift -o /tmp/sp-test && /tmp/sp-test
// Exits non-zero on failure.
//
// What has to hold: Settings opens on the page it was left on, whatever was stored (nothing yet,
// a page, an old section name from the popover's settings, something unknown); every page is in
// the sidebar once; a link names a page and the page inside it and parses back to them, and a
// link to a page inside another page still lands on the page it names; a page asked for from
// elsewhere (the status item's right-click, a link) is kept as the page Settings opens on and
// handed over once; and typing a page's name in the sidebar goes to it.

import Foundation

@main
struct Harness {
    static func main() {
        MainActor.assumeIsolated { run() }
    }

    @MainActor
    static func run() {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            print(ok ? "PASS  \(name)" : "FAIL  \(name)\(detail().isEmpty ? "" : ": \(detail())")")
            if !ok { failures += 1 }
        }

        // The stored page, and what an unknown or old one opens on.
        check("nothing stored opens on General", SettingsPage.stored(nil) == .general)
        for page in SettingsPage.allCases {
            check("stored \(page.rawValue) opens on it", SettingsPage.stored(page.rawValue) == page)
        }
        check("the popover's Behavior section opens Recording", SettingsPage.stored("behavior") == .recording)
        check("an old name in another case still opens its page", SettingsPage.stored("Annotation") == .capture)
        check("the popover's Application section opens General", SettingsPage.stored("application") == .general)
        check("an unknown page opens on General", SettingsPage.stored("wallpaper") == .general)
        check("every old name points at a page that exists", SettingsPage.legacy.values.allSatisfy { SettingsPage.allCases.contains($0) })

        // The sidebar.
        let listed = SettingsPage.groups.flatMap(\.pages)
        check("every page is in the sidebar once", listed.count == SettingsPage.allCases.count && Set(listed) == Set(SettingsPage.allCases),
              "\(listed.map(\.rawValue))")
        check("the sidebar opens on General", listed.first == .general)
        check("page titles are unique", Set(SettingsPage.allCases.map(\.title)).count == SettingsPage.allCases.count)
        check("pages inside a page have their own titles",
              Set(SettingsSubpage.allCases.map(\.title)).isDisjoint(with: SettingsPage.allCases.map(\.title)))

        // Links.
        for page in SettingsPage.allCases {
            let url = URL(string: SettingsLink.url(page))!
            let target = SettingsLink.target(url)
            check("link to \(page.title) parses back", target?.page == page && target?.subpage == nil, "\(url)")
        }
        for subpage in SettingsSubpage.allCases {
            let url = URL(string: SettingsLink.url(subpage.parent, subpage))!
            let target = SettingsLink.target(url)
            check("link to \(subpage.parent.title) ▸ \(subpage.title) parses back",
                  target?.page == subpage.parent && target?.subpage == subpage, "\(url)")
        }
        check("the link names the page inside by its title",
              SettingsLink.url(.recording, .audio) == "relay-settings://recording/Audio")
        let stray = SettingsLink.target(URL(string: "relay-settings://general/Audio")!)
        check("a page inside another page still lands on the page named", stray?.page == .general && stray?.subpage == nil)
        check("an old section name in a link lands on its page", SettingsLink.target(URL(string: "relay-settings://annotation")!)?.page == .capture)
        check("another scheme isn't a Settings link", SettingsLink.target(URL(string: "relay://start-recording")!) == nil)
        check("an unknown page isn't a Settings link", SettingsLink.target(URL(string: "relay-settings://wallpaper")!) == nil)

        // The route.
        let suite = "settings-page-harness-\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let route = SettingsRoute(defaults: defaults)
        check("a fresh route opens on General", route.storedPage == .general)
        check("nothing asked for yet", route.take() == nil)
        route.remember(.prompt)
        check("the page left on is kept", route.storedPage == .prompt && defaults.string(forKey: SettingsPage.key) == "prompt")
        let before = route.asks
        route.ask(.capture, [.annotation])
        check("asking counts", route.asks == before + 1)
        check("the page asked for is kept to open on", route.storedPage == .capture)
        let asked = route.take()
        check("the page asked for is handed over", asked?.page == .capture && asked?.path == [.annotation])
        check("and only once", route.take() == nil)
        route.ask(.general, [.audio])
        check("a page inside another page is dropped from the ask", route.take().map { $0.page == .general && $0.path.isEmpty } == true)
        check("a second route on the same defaults opens where the first left it",
              SettingsRoute(defaults: defaults).storedPage == .general)

        // Typing a page's name in the sidebar.
        check("typing a name goes to its page", SettingsPage.typed("dic", from: .general) == .dictionary)
        check("typing is case-blind", SettingsPage.typed("after", from: .general) == .afterDictation)
        check("a letter repeated steps through its pages", SettingsPage.typed("aa", from: .afterDictation) == .about)
        check("and round to the first", SettingsPage.typed("aa", from: .about) == .afterDictation)
        check("a name nothing starts with goes nowhere", SettingsPage.typed("zebra", from: .general) == nil)

        if failures > 0 {
            print("\(failures) failure(s)")
            exit(1)
        }
        print("All settings page checks passed")
    }
}
