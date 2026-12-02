import AppKit
import SwiftUI

// Settings' window, ported from Lilt (Lilt/Views/SettingsWindow.swift) without its stages, their
// title-bar grounds, the wallpaper button, the sidebar's badges and the way back across a link
// followed (a link here simply opens the page it names).

/// Settings' window: one sheet of glass, a sidebar of pages down its left and the page picked on
/// the right, its title up in the title bar beside the window's buttons, the page scrolling under
/// it. A page inside a page (Recording ▸ Audio) slides in from the right, its title bar a
/// breadcrumb of the pages it's in, each a click back.
struct SettingsView: View {
    @ObservedObject var route: SettingsRoute
    @ObservedObject var chrome: SettingsChrome
    /// The page picked. Read from the route as Settings opens, written back as it changes, so
    /// Settings opens where it was left.
    @State private var page: SettingsPage
    @State private var path: [SettingsSubpage] = []
    /// How the page last changed, read by the pages' transition as it runs (`SettingsMoves`).
    @State private var moves = SettingsMoves()

    init(route: SettingsRoute, chrome: SettingsChrome) {
        self.route = route
        self.chrome = chrome
        // The page asked for (the right-click on the status item), else where it was left.
        let asked = route.take()
        _page = State(initialValue: asked?.page ?? route.storedPage)
        _path = State(initialValue: asked?.path ?? [])
    }

    var body: some View {
        let bar = chrome.titleCentre * 2
        HStack(spacing: 0) {
            SettingsSidebar(selection: page, top: bar, pick: { open($0, fromKeyboard: $1) })
                .frame(width: SettingsMetrics.sidebarWidth)
            // Over the page's column, whose title bar's blur reaches under it.
            SettingsHairline(axis: .vertical)
                .zIndex(1)
            SettingsDetail(page: page, path: path, moves: moves, bar: bar, goBack: goBack, back: back)
                .environment(\.settingsPush, push)
                // A link to another page (`SettingsLink`) opens it here.
                .environment(\.openURL, OpenURLAction { url in
                    guard let (page, subpage) = SettingsLink.target(url) else { return .systemAction }
                    show(page, subpage.map { [$0] } ?? [])
                    return .handled
                })
                .frame(width: SettingsMetrics.pageWidth)
        }
        // The whole window, title bar and all: its content runs up under the clear title bar.
        .frame(minHeight: SettingsMetrics.height, maxHeight: .infinity)
        .background {
            SettingsWindowFill()
                .ignoresSafeArea()
        }
        .ignoresSafeArea()
        // Escape goes back a page wherever the keyboard is: what the window's own
        // `cancelOperation` hears (`SettingsWindow`), and the sidebar's exit command.
        .onExitCommand { goBack() }
        .onChange(of: chrome.backRequests) { goBack() }
        .onAppear { chrome.setTitle(path.last?.title ?? page.title) }
        .onChange(of: path.last?.title ?? page.title) { _, title in chrome.setTitle(title) }
        .onChange(of: page) { _, page in route.remember(page) }
        // A page asked for from outside Settings while the window's open.
        .onChange(of: route.asks) { openAsked() }
    }

    /// The page asked for from outside Settings, there at once in place of whatever was shown.
    private func openAsked() {
        guard let asked = route.take() else { return }
        moves.replaced(instantly: true)
        moves.picked = true
        page = asked.page
        path = asked.path
    }

    /// A page from the sidebar: its top level, the sidebar's selection sliding to it. Clicked, it
    /// fades in; arrowed to, it's there at once, as the system's settings swap the page as the
    /// keys step through the sidebar, so with an arrow held there's always a page to read.
    private func open(_ picked: SettingsPage, fromKeyboard: Bool = false) {
        guard picked != page || !path.isEmpty else { return }
        moves.replaced(instantly: fromKeyboard)
        moves.picked = true
        withAnimation(SettingsMetrics.pushMotion) {
            page = picked
            path = []
        }
    }

    /// A link's page (or a page inside it) in place of this one, faded in as a page picked in the
    /// sidebar is.
    private func show(_ target: SettingsPage, _ targetPath: [SettingsSubpage]) {
        guard target != page || targetPath != path else { return }
        moves.replaced()
        moves.picked = true
        withAnimation(SettingsMetrics.pushMotion) {
            page = target
            path = targetPath
        }
    }

    /// Back one step, as ⌘[, Escape and the title's VoiceOver action go: out of a page gone into.
    private func goBack() {
        if !path.isEmpty { back(to: path.count - 1) }
    }

    /// Back to `depth` pages deep, 0 being the page's top level.
    private func back(to depth: Int) {
        guard depth < path.count else { return }
        moves.last = .pop
        moves.instant = false
        moves.picked = false
        moves.left = path[depth]
        withAnimation(SettingsMetrics.pushMotion) { path = Array(path.prefix(depth)) }
    }

    /// Into a page inside the one shown, sliding in from the right.
    private func push(_ subpage: SettingsSubpage) {
        moves.last = .push
        moves.instant = false
        moves.picked = false
        withAnimation(SettingsMetrics.pushMotion) { path.append(subpage) }
    }
}

// MARK: - Moves

/// How the page last changed: picked in the sidebar, gone into, or come back out of.
enum SettingsMove { case replace, push, pop }

/// The last move, kept by reference so the page leaving reads the move that removes it. A page
/// leaving keeps the transition it was last drawn with, so a transition chosen from a value
/// changed in the same update as the path gave the page leaving the move before. Read only by the
/// transition, never drawn, so it isn't observed.
@MainActor
final class SettingsMoves {
    var last = SettingsMove.replace
    /// Gone back, the page inside a page come back out of, for VoiceOver to land on its row.
    var left: SettingsSubpage?
    /// Whether the last move was a page picked in the sidebar, which forgets how far every page
    /// was scrolled.
    var picked = false
    /// How many times the page has been replaced, the title bar's crumbs new each time, so they
    /// fade in place with the page rather than sliding as though gone into.
    private(set) var replacements = 0
    /// Whether the page replaced lands at once, arrowed to in the sidebar, rather than fading.
    var instant = false

    func replaced(instantly: Bool = false) {
        last = .replace
        instant = instantly
        replacements += 1
    }
}

/// A Settings page arriving or leaving as the last move has it. Going in, the page inside slides
/// in from the right edge while the page it leaves drifts a third of the way left and fades,
/// behind it, as the system's settings go into a page; coming back is the same the other way. A
/// page picked in the sidebar fades in in place of the last. Under Reduce Motion every move is
/// that: the page fades in where it stands.
struct SettingsPageTransition: Transition {
    let moves: SettingsMoves

    /// The slide, and the fade on its own curve, for a page as `moves` has it now. The page
    /// underneath fades quicker than the slide, so two pages never read through each other at
    /// half strength on the cards.
    @MainActor
    static func make(_ moves: SettingsMoves) -> AnyTransition {
        let slide = AnyTransition(SettingsPageTransition(moves: moves))
        let fade = AnyTransition(SettingsPageFade(moves: moves))
        let arriving = !SettingsStyle.Motion.reducesMotion && moves.last == .pop
            ? fade.animation(SettingsStyle.Motion.pageEnter.delay(SettingsMetrics.popDelay))
            : fade
        return slide.combined(with: .asymmetric(insertion: arriving, removal: fade.animation(SettingsStyle.Motion.pageExit)))
    }

    func body(content: Content, phase: TransitionPhase) -> some View {
        let move = MainActor.assumeIsolated { SettingsStyle.Motion.reducesMotion ? .replace : moves.last }
        let width = SettingsMetrics.pageWidth
        let x: CGFloat = switch (move, phase) {
        case (_, .identity): 0
        case (.replace, _): 0
        case (.push, .willAppear): width
        case (.push, .didDisappear): -width / 3
        case (.pop, .willAppear): -width / 3
        case (.pop, .didDisappear): width
        }
        content.offset(x: x)
    }
}

/// A Settings page's fade as the last move has it: picked in the sidebar, the new page fades in
/// over nothing (arrowed to, it's simply there) and the old one is cut at once rather than two
/// forms cross-fading through each other; the page underneath a page gone into fades out, and
/// back in as it's come back to; the page on top stays whole.
private struct SettingsPageFade: Transition {
    let moves: SettingsMoves

    func body(content: Content, phase: TransitionPhase) -> some View {
        let (move, instant) = MainActor.assumeIsolated { (SettingsStyle.Motion.reducesMotion ? .replace : moves.last, moves.instant) }
        let opacity: Double = switch (move, phase) {
        case (_, .identity): 1
        case (.replace, .willAppear): instant ? 1 : 0
        case (.replace, .didDisappear): 0
        case (.push, .willAppear): 1
        case (.push, .didDisappear): 0
        case (.pop, .willAppear): 0
        case (.pop, .didDisappear): 1
        }
        let cut = move == .replace && phase == .didDisappear
        content
            .opacity(opacity)
            .transaction { if cut { $0.animation = nil } }
    }
}

/// A crumb, its chevron or the page's name coming or going in the title bar: growing from small
/// and sharpening, or shrinking and blurring away, toward `anchor`.
private struct SettingsCrumbTransition: Transition {
    var anchor: UnitPoint

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .scaleEffect(phase.isIdentity ? 1 : SettingsMetrics.crumbScale, anchor: anchor)
            .blur(radius: phase.isIdentity ? 0 : SettingsMetrics.crumbBlur)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

/// The title bar's row of crumbs coming and going as the page is replaced: fading, or, arrowed to
/// in the sidebar, swapped at once as the page is.
private struct SettingsCrumbsFade: Transition {
    let moves: SettingsMoves

    func body(content: Content, phase: TransitionPhase) -> some View {
        let instant = MainActor.assumeIsolated { moves.instant }
        content.opacity(phase.isIdentity || instant ? 1 : 0)
    }
}

// MARK: - Sidebar

/// Settings' sidebar: the pages under their groups, the one shown on a soft pill that slides to
/// the next as it's picked. It's one stop for the keyboard, which it has when the window opens: up
/// and down arrows step through the pages, Home and End go to the first and last, and typing a
/// page's name goes to it. The pill is the same soft grey whether the window is in front or not,
/// so the accent colour is left to the controls on the page.
struct SettingsSidebar: View {
    let selection: SettingsPage
    let top: CGFloat
    /// Picks a page, and whether it was with the keyboard.
    let pick: (SettingsPage, _ fromKeyboard: Bool) -> Void
    @Namespace private var pill
    @FocusState private var isFocused: Bool
    @State private var typed = ""
    @State private var typedAt = Date.distantPast

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(SettingsPage.groups.indices, id: \.self) { index in
                if index > 0 {
                    Color.clear.frame(height: SettingsMetrics.groupGap)
                }
                ForEach(SettingsPage.groups[index].pages) { page in row(page) }
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .topLeading) {
            pillShape.foregroundStyle(Color.settingsSelection)
        }
        .padding(.top, top)
        .padding(.horizontal, SettingsMetrics.sidebarInset)
        .focusable()
        .focused($isFocused)
        .defaultFocus($isFocused, true)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.home) { jump(to: SettingsPage.ordered.first) }
        .onKeyPress(.end) { jump(to: SettingsPage.ordered.last) }
        // Typing a page's name goes to it, as the system's sidebars jump.
        .onKeyPress(characters: .alphanumerics.union(.whitespaces), phases: .down) { typeAhead($0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings pages")
    }

    private func row(_ page: SettingsPage) -> some View {
        Button {
            // A click gives the sidebar the keyboard, so the arrows go on from the page.
            isFocused = true
            pick(page, false)
        } label: {
            HStack(spacing: SettingsStyle.Space.sm) {
                SettingsIcon(page: page)
                Text(page.title)
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SettingsMetrics.sidebarPadding)
            .frame(height: SettingsMetrics.sidebarRow)
            // Where the pill stands while this page is picked.
            .background { Color.clear.matchedGeometryEffect(id: page, in: pill) }
            .contentShape(RoundedRectangle(cornerRadius: SettingsMetrics.sidebarCorner, style: .continuous))
        }
        .buttonStyle(.plain)
        // The sidebar is the one stop; its rows aren't stops of their own.
        .focusable(false)
        .accessibilityAddTraits(page == selection ? .isSelected : [])
    }

    /// The pill on the picked page's row, sliding to the next as it's picked: one pill behind
    /// every row, rather than one in each row handed from row to row, which drew over the next
    /// row's name as it slid.
    private var pillShape: some View {
        RoundedRectangle(cornerRadius: SettingsMetrics.sidebarCorner, style: .continuous)
            .matchedGeometryEffect(id: selection, in: pill, isSource: false)
            .transaction { if SettingsStyle.Motion.reducesMotion { $0.animation = nil } }
            // On the state spring: the pill is the control answering the click, there before the
            // page has finished fading in.
            .animation(SettingsStyle.Motion.state, value: selection)
    }

    private func jump(to page: SettingsPage?) -> KeyPress.Result {
        guard let page else { return .ignored }
        if page != selection { pick(page, true) }
        return .handled
    }

    /// A key typed toward a page's name: added to what's been typed since the last pause, and the
    /// page it leads to picked. A key with ⌘, ⌃ or ⌥ is left for the menus.
    private func typeAhead(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let now = Date.now
        if now.timeIntervalSince(typedAt) > SettingsMetrics.typingPause { typed = "" }
        guard !(typed.isEmpty && press.characters.allSatisfy(\.isWhitespace)) else { return .ignored }
        typed += press.characters.lowercased()
        typedAt = now
        if let page = Self.page(typed: typed, from: selection), page != selection { pick(page, true) }
        return .handled
    }

    /// The page `typed` leads to: the first whose name starts with it; or, one letter typed again
    /// and again that no name starts with, the next page after `selection` starting with that
    /// letter, round to the first, as Finder steps through names.
    static func page(typed: String, from selection: SettingsPage) -> SettingsPage? {
        let pages = SettingsPage.ordered
        func starts(_ page: SettingsPage, with prefix: String) -> Bool { page.title.lowercased().hasPrefix(prefix) }
        if let match = pages.first(where: { starts($0, with: typed) }) { return match }
        guard let letter = typed.first, typed.allSatisfy({ $0 == letter }) else { return nil }
        let matching = pages.filter { starts($0, with: String(letter)) }
        guard let index = matching.firstIndex(of: selection) else { return matching.first }
        return matching[(index + 1) % matching.count]
    }

    private func step(_ by: Int) -> KeyPress.Result {
        let pages = SettingsPage.ordered
        guard let index = pages.firstIndex(of: selection), pages.indices.contains(index + by) else { return .ignored }
        pick(pages[index + by], true)
        return .handled
    }
}

// MARK: - Detail

/// The page side: the page (or the page inside it) as a grouped form, and over it the title bar,
/// which the form scrolls under, softly blurred.
struct SettingsDetail: View {
    let page: SettingsPage
    let path: [SettingsSubpage]
    let moves: SettingsMoves
    let bar: CGFloat
    let goBack: () -> Void
    let back: (Int) -> Void
    /// How much of the title bar's blur shows, from how far the page shown has scrolled up under
    /// the bar.
    @State private var barBlur: CGFloat = 0
    /// How far each page shown was scrolled, so going back lands where you were.
    @State private var offsets = SettingsScrollOffsets()

    var body: some View {
        let key = Self.key(page, path)
        // Come back out of a page, the one you were on where you left it; any other move arrives
        // at the top.
        let restored = moves.last == .pop ? offsets.byPage[key] : nil
        // The page runs the column's full height and scrolls up under the title bar laid over
        // it, kept clear of the bar at rest by a margin the bar's height.
        ZStack(alignment: .top) {
            ZStack {
                SettingsPageContent(page: page, subpage: path.last)
                    .environment(\.settingsScrollOffset) { [offsets] in offsets.byPage[key] = $0 }
                    .environment(\.settingsRestoredOffset, restored)
                    .environment(\.settingsReturningFrom, moves.last == .pop ? moves.left : nil)
                    .id(key)
                    .transition(SettingsPageTransition.make(moves))
                    // The page further in always draws over the one it came from.
                    .zIndex(Double(path.count))
            }
            .clipped()
            .environment(\.settingsTopInset, bar)
            SettingsTitleBar(page: page, path: path, moves: moves, goBack: goBack, back: back)
                .frame(height: bar)
                .padding(.horizontal, SettingsMetrics.pageInset)
                // Only once the page has scrolled under it: at rest the bar is the window's glass.
                // It comes in over the page's first points under the bar and goes out over its
                // last ones back to the top, following the page.
                .background(alignment: .top) {
                    SettingsTitleBarBlur(bar: bar)
                        // Back under the sidebar's divider, which is drawn over it.
                        .padding(.leading, -SettingsHairline.slot)
                        .opacity(barBlur)
                }
        }
        .environment(\.settingsScrolled) { barBlur = $0 }
        // A page arrives at its top, or where it was left when it's come back to, the blur easing
        // to that page's as the page changes.
        .onChange(of: key) {
            withAnimation(SettingsStyle.Motion.quick) { barBlur = PanelScrollEdges.visibility(forScrollOffset: restored ?? 0) }
        }
        // Picked in the sidebar, every page opens at its top again.
        .onChange(of: page) { if moves.picked { offsets.byPage = [:] } }
    }

    static func key(_ page: SettingsPage, _ path: [SettingsSubpage]) -> String {
        ([page.rawValue] + path.map(\.rawValue)).joined(separator: "/")
    }
}

/// How far each page has been scrolled, by `SettingsDetail.key`: written as the page scrolls,
/// read only as a page is come back to, so kept by reference rather than observed.
@MainActor
final class SettingsScrollOffsets {
    var byPage: [String: CGFloat] = [:]
}

/// What the page scrolls under at the top: a true progressive blur, as the panel's bars have
/// (`ProgressiveBlurBackdrop`, the panel's own `PanelStyle.EdgeBlur` values), full under the bar
/// and eased out over a reach below it, of Settings' own content only, so a row passing under the
/// title is blurred out rather than read through a thin material. Without the private classes, a
/// thin material on the same fade.
struct SettingsTitleBarBlur: View {
    let bar: CGFloat

    var body: some View {
        let reach = PanelStyle.EdgeBlur.reach
        let fadeStart = Double(bar / (bar + reach))
        Group {
            if ProgressiveBlurBackdrop.isAvailable {
                ProgressiveBlurBackdrop(
                    radius: PanelStyle.EdgeBlur.radius,
                    saturation: PanelStyle.EdgeBlur.saturation,
                    brightness: PanelStyle.EdgeBlur.brightness,
                    fadeStart: fadeStart,
                    ownContentOnly: true
                )
            } else {
                Rectangle()
                    .fill(.thinMaterial)
                    .mask {
                        LinearGradient(
                            stops: [.init(color: .black, location: 0), .init(color: .black, location: fadeStart), .init(color: .clear, location: 1)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
        }
        .frame(height: bar + reach)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Title bar

/// The page's title, in the title bar beside the window's buttons: on a page inside a page the
/// pages it's in first, each its icon alone and a click back to it, then its icon and its name. No
/// back button of its own: the crumb before the title is the way back by pointer, ⌘[ and Escape
/// from the keyboard, and VoiceOver hears each crumb as Back to its page and the title as offering
/// Back.
struct SettingsTitleBar: View {
    let page: SettingsPage
    let path: [SettingsSubpage]
    var moves = SettingsMoves()
    let goBack: () -> Void
    let back: (Int) -> Void
    @Namespace private var crumbs
    /// VoiceOver's place: on the page's title as a page arrives, as the system's settings put it.
    @AccessibilityFocusState private var titleFocused: Bool

    var body: some View {
        HStack(spacing: SettingsStyle.Space.sm) {
            HStack(spacing: SettingsStyle.Space.sm) {
                crumb(depth: 0, icon: SettingsIcon(page: page), title: page.title)
                ForEach(Array(path.enumerated()), id: \.element) { index, subpage in
                    Image(systemName: "chevron.forward")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                        .transition(crumbTransition(anchor: .center))
                    // The page gone into grows in and sharpens after the chevron as the name
                    // before it shrinks and blurs away, and back out the other way round.
                    crumb(depth: index + 1, icon: SettingsIcon(subpage: subpage), title: subpage.title)
                        .transition(crumbTransition(anchor: .leading))
                }
            }
            // Under Reduce Motion the crumbs are new for each page, the bar crossfading as a
            // whole, rather than the icon gliding between the title and a crumb. A page replaced
            // is the same, as its page fades in place. Kept across going in and out, which slide.
            .id(SettingsStyle.Motion.reducesMotion ? SettingsDetail.key(page, path) : "crumbs-\(moves.replacements)")
            .transition(SettingsCrumbsFade(moves: moves))
            Spacer(minLength: 0)
        }
        .frame(maxHeight: .infinity)
        .background {
            // Back one page, as the system's settings and Safari have it: a hidden button carries
            // ⌘[ with nothing drawn.
            if !path.isEmpty {
                Button("Back", action: goBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .hidden()
            }
        }
        // Gone into or picked, VoiceOver goes to the new page's title; come back out, to the row
        // of the page left (`SettingsSubpageLink`).
        .onChange(of: SettingsDetail.key(page, path)) {
            if moves.last != .pop || moves.left == nil { titleFocused = true }
        }
    }

    /// Whether the crumbs travel as the page changes: going in or out, and not under Reduce Motion.
    private var slides: Bool { !SettingsStyle.Motion.reducesMotion && moves.last != .replace }

    private func crumbTransition(anchor: UnitPoint) -> AnyTransition {
        slides ? AnyTransition(SettingsCrumbTransition(anchor: anchor)) : .opacity
    }

    /// The page at `depth`: the last its icon and name, the rest their icon, a click back.
    @ViewBuilder
    private func crumb(depth: Int, icon: SettingsIcon, title: String) -> some View {
        if depth == path.count {
            HStack(spacing: SettingsStyle.Space.sm) {
                icon.settingsCrumb(depth, in: crumbs, row: moves.replacements)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .transition(crumbTransition(anchor: .leading))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityActions {
                if !path.isEmpty { Button("Back", action: goBack) }
            }
            .accessibilityFocused($titleFocused)
        } else {
            Button { back(depth) } label: {
                icon.settingsCrumb(depth, in: crumbs, row: moves.replacements)
                    .frame(width: SettingsMetrics.titleBarButton, height: SettingsMetrics.titleBarButton)
            }
            .buttonStyle(SettingsTitleBarButtonStyle())
            .padding(.horizontal, -(SettingsMetrics.titleBarButton - SettingsStyle.Size.settingsIcon) / 2)
            .help("Back to \(title)")
            .accessibilityLabel("Back to \(title)")
        }
    }
}

extension View {
    /// A crumb's icon, one view moving between the title's place and the crumb's as pages are gone
    /// into and come back out of; under Reduce Motion left where it's drawn. Matched only within
    /// one `row` of crumbs: a page replaced brings a new row in, and its icon fades in place.
    @ViewBuilder
    func settingsCrumb(_ depth: Int, in namespace: Namespace.ID, row: Int) -> some View {
        if SettingsStyle.Motion.reducesMotion {
            self
        } else {
            matchedGeometryEffect(id: "\(row)/\(depth)", in: namespace)
        }
    }
}
