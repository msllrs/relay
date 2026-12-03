import AppKit
import SwiftUI

// Settings' form and the rows inside it, ported from Lilt (Lilt/Views/SettingsWindow.swift's
// form style and components, Lilt/Views/SettingsPages.swift's icon, surfaces and hairline) without
// what only Lilt's pages need (stages, picture-card pickers, the developer dials).

// MARK: - Page icon

/// A page's icon: its symbol in white on a rounded square of the page's own colour, lighter at the
/// top as the system's are.
///
/// Lilt draws the symbol through `CentredSymbol`, which renders it to a bitmap and centres its ink
/// to a fraction of a pixel; here it's a plain centred symbol, as Relay's icons are few and its
/// symbols sit near enough to centre at this size.
struct SettingsIcon: View {
    let symbol: String
    let shade: SettingsShade
    var size: CGFloat = SettingsStyle.Size.settingsIcon

    init(page: SettingsPage, size: CGFloat = SettingsStyle.Size.settingsIcon) {
        self.init(symbol: page.symbol, shade: SettingsPalette.shade(for: page), size: size)
    }

    init(subpage: SettingsSubpage, size: CGFloat = SettingsStyle.Size.settingsIcon) {
        self.init(symbol: subpage.symbol, shade: SettingsPalette.shade(for: subpage), size: size)
    }

    init(symbol: String, shade: SettingsShade, size: CGFloat = SettingsStyle.Size.settingsIcon) {
        self.symbol = symbol
        self.shade = shade
        self.size = size
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.iconCorner(size), style: .continuous)
        shape
            .fill(shade.gradient)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * SettingsMetrics.iconSymbolFraction, weight: .semibold))
                    .foregroundStyle(.white)
            }
            // A hairline just inside the edge, light in the dark and dark in the light, so each
            // square has a crisp edge on the glass whatever is behind it.
            .overlay { shape.strokeBorder(Color.settingsIconEdge, lineWidth: SettingsMetrics.iconRim) }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - Hairline

/// A line between Settings' parts, the sidebar and the page, or one card's rows, in the cards' own
/// hairline colour rather than the system's separator grey, which stood out harder on the glass.
/// One pixel, wherever the display's scale puts it, along the leading (or top) edge of the point a
/// divider takes, so nothing it divides moves.
struct SettingsHairline: View {
    /// Along which the line runs: across a card between its rows, or down the window.
    var axis: Axis = .horizontal
    static let slot = SettingsMetrics.hairlineSlot
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let pixel = 1 / displayScale
        Color.settingsInset
            .frame(width: axis == .vertical ? pixel : nil, height: axis == .horizontal ? pixel : nil)
            .frame(
                maxWidth: axis == .horizontal ? .infinity : nil, maxHeight: axis == .vertical ? .infinity : nil,
                alignment: .topLeading
            )
            .frame(width: axis == .vertical ? Self.slot : nil, height: axis == .horizontal ? Self.slot : nil, alignment: .topLeading)
            .accessibilityHidden(true)
    }
}

// MARK: - Surfaces

extension View {
    /// A card's edge on the window's glass, as `SettingsCardLook` has it. In the light, a faint
    /// line just outside, a white highlight just inside along the top, and a shadow a point deep
    /// under it, so the card stands up off the glass; in the dark two lines, black just outside
    /// and white just inside.
    func settingsSurface<S: InsettableShape>(_ shape: S) -> some View {
        modifier(SettingsSurface(shape: shape))
    }

    /// A Settings button's face in `shape`, as `SettingsButtonLook` has it.
    func settingsButtonSurface<S: InsettableShape>(_ shape: S) -> some View {
        background { SettingsButtonFace(shape: shape) }
    }

    /// A small fill inside a row in `shape` (a menu's chevron).
    func settingsInlineSurface<S: InsettableShape>(_ shape: S) -> some View {
        background {
            shape.fill(Color.settingsInlineFill)
            shape.strokeBorder(Color.settingsInlineEdge, lineWidth: SettingsMetrics.surfaceLine)
        }
    }

    /// Greyed as a control that can't be changed just now is, on the state spring the switch
    /// that greys it moves on.
    func settingsDimmed(_ dimmed: Bool) -> some View {
        opacity(dimmed ? SettingsStyle.Emphasis.disabled : 1)
            .animation(SettingsStyle.Motion.state, value: dimmed)
    }
}

private struct SettingsSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let look = SettingsCardLook.edges(dark: colorScheme == .dark)
        content
            .overlay {
                shape.strokeBorder(.black.opacity(look.edgeIsBlack ? look.edge : 0), lineWidth: SettingsMetrics.surfaceLine)
                shape.strokeBorder(.white.opacity(look.edgeIsBlack ? 0 : look.edge), lineWidth: SettingsMetrics.surfaceLine)
                // The highlight a line in from the edge, fading out down the top corners, so
                // only the top is lit.
                shape.inset(by: SettingsMetrics.surfaceLine)
                    .strokeBorder(.white.opacity(look.highlight), lineWidth: SettingsMetrics.surfaceLine)
                    .mask {
                        VStack(spacing: 0) {
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: SettingsMetrics.cardCorner)
                            Spacer(minLength: 0)
                        }
                    }
            }
            // Outside the card, so it doesn't eat into the rows' room.
            .overlay {
                shape.inset(by: -SettingsMetrics.surfaceLine)
                    .strokeBorder(.black.opacity(look.outer), lineWidth: SettingsMetrics.surfaceLine)
                    .allowsHitTesting(false)
            }
            .background {
                // The shadow alone, cut out under the card, so the card's own translucent fill
                // isn't darkened under it. The shape that casts it sits a card's height and the
                // mask's reach above, past the mask, and the shadow is thrown back down under the
                // card: cast in place, the shape's antialiased curve and the cut-out's each half
                // covered the same pixels, leaving black round the corners.
                GeometryReader { proxy in
                    let away = proxy.size.height + (SettingsMetrics.cardCorner + look.shadowRadius) * 2
                    shape.fill(.black)
                        .offset(y: -away)
                        .shadow(color: .black.opacity(look.shadow), radius: look.shadowRadius, y: look.shadowY + away)
                }
                .mask {
                    Rectangle()
                        .padding(-SettingsMetrics.cardCorner - look.shadowRadius)
                        .overlay { shape.fill(.black).blendMode(.destinationOut) }
                        .compositingGroup()
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
    }
}

/// A button's face in `shape`, as `SettingsButtonLook` has it for the light or the dark.
private struct SettingsButtonFace<S: InsettableShape>: View {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        shape.fill(.white.opacity(dark ? SettingsButtonLook.darkFillOpacity : SettingsButtonLook.lightFillOpacity))
            .shadow(color: .black.opacity(dark ? 0 : SettingsButtonLook.lightShadow), radius: dark ? 0 : SettingsMetrics.surfaceShadow, y: dark ? 0 : SettingsMetrics.surfaceShadow)
        // In the light the black edge lies just outside the face, on the shadow, so the two stack
        // into one rim; in the dark the white edge stays just inside, the button's own lip.
        if dark {
            shape.strokeBorder(Color.white.opacity(SettingsButtonLook.darkEdge), lineWidth: SettingsMetrics.surfaceLine)
        } else {
            shape.inset(by: -SettingsMetrics.surfaceLine)
                .strokeBorder(Color.black.opacity(SettingsButtonLook.lightEdge), lineWidth: SettingsMetrics.surfaceLine)
        }
        shape.inset(by: SettingsMetrics.surfaceLine)
            .strokeBorder(.white.opacity(dark ? 0 : SettingsButtonLook.lightHighlight), lineWidth: SettingsMetrics.surfaceLine)
            .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center) }
    }
}

/// A card's fill, as `SettingsCardLook` has it for the light or the dark.
struct SettingsCardFill: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SettingsCardLook.fill(dark: colorScheme == .dark)
    }
}

/// The window's background colour over Settings' glass: the glass is drawn by the window server,
/// so it's made more solid by covering it rather than by fading it.
struct SettingsWindowFill: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(SettingsCardLook.windowFill(dark: colorScheme == .dark))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Form

/// Settings' form: its sections as solid cards on the window's glass, each card's rows divided by
/// hairlines, the section's title over it and its footer under it, in the page's rhythm
/// (`SettingsMetrics`). The system's grouped form draws its cards translucent whatever it's told,
/// and spaces its titles as it likes; this is the same sections, laid out as Settings wants them.
struct SettingsFormStyle: FormStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsFormBody(content: configuration.content)
    }
}

private struct SettingsFormBody: View {
    let content: FormStyleConfiguration.Content
    @Environment(\.settingsTopInset) private var top
    @Environment(\.settingsScrolled) private var scrolled
    @Environment(\.settingsScrollOffset) private var reportOffset
    @Environment(\.settingsRestoredOffset) private var restored
    @State private var position = ScrollPosition(edge: .top)
    @ObservedObject private var disclosure = SettingsDisclosure.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group(sections: content) { sections in
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                        // A card that comes and goes with a switch fades where it stands, the
                        // cards under it moved by the layout on the same spring.
                        SettingsCard(section: section)
                            .padding(.top, index == 0 ? 0 : section.header.isEmpty ? SettingsMetrics.sectionGap : SettingsMetrics.titledSectionGap)
                            .transition(.disclosed)
                    }
                }
            }
            .padding(.horizontal, SettingsMetrics.pageInset)
            .padding(.top, top)
            .padding(.bottom, SettingsMetrics.pageBottom)
            // What a disclosing switch or picker changes, on the disclosure spring, whether or not
            // its transaction reached the page (`Binding.disclosing`).
            .animation(SettingsStyle.Motion.disclose, value: disclosure.count)
        }
        .modifier(SettingsTopEdgeEffectHidden())
        .modifier(SettingsScrollBounce())
        // The scroll bar starts under the title bar, so the title bar's blur never lies over it;
        // the page still scrolls under the bar.
        .contentMargins(.top, top, for: .scrollIndicators)
        .scrollPosition($position)
        // Only while the page is within the blur's fade of its top: further down it's whole, and
        // the column isn't told again on every step.
        .onScrollGeometryChange(for: CGFloat.self) {
            PanelScrollEdges.visibility(forScrollOffset: $0.contentOffset.y + $0.contentInsets.top)
        } action: { _, under in
            scrolled(under)
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            reportOffset(y)
        }
        // Come back to, where it was left.
        .onAppear { if let restored { position.scrollTo(y: restored) } }
        .toggleStyle(SettingsToggleStyle())
        .labeledContentStyle(SettingsRowStyle())
    }
}

/// A page that fits neither scrolls nor gives under a swipe; one that doesn't gives at its ends, as
/// the system's pages do. `.basedOnSize` alone takes the give from a long page too on macOS (its
/// scroll view's elasticity is none whatever the content), so the page says which it is.
private struct SettingsScrollBounce: ViewModifier {
    @State private var overflows = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height > $0.containerSize.height } action: { _, overflows in
                self.overflows = overflows
            }
            .scrollBounceBehavior(overflows ? .always : .basedOnSize, axes: .vertical)
    }
}

/// macOS 26's soft edge under a bar the page scrolls under reaches well past the bar, fading the
/// first card at rest; the title bar draws its own blur instead.
private struct SettingsTopEdgeEffectHidden: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

/// One section: its title, its rows on a solid card, its footer.
private struct SettingsCard: View {
    let section: SectionConfiguration

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !section.header.isEmpty {
                section.header
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.bottom, SettingsMetrics.titleGap)
            }
            if section.content.first?.containerValues.settingsBare == true {
                section.content
            } else if !section.content.isEmpty {
                let shape = RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(section.content.enumerated()), id: \.element.id) { index, row in
                        // A row a switch shows or hides fades where it stands, inside the card's
                        // clip, so the card's edge, growing or shrinking on the same spring,
                        // uncovers or covers it rather than it sliding in or out.
                        if index > 0 { SettingsHairline().transition(.disclosed) }
                        row
                            .padding(.vertical, SettingsMetrics.rowPadding)
                            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowHeight, alignment: .leading)
                            .padding(.horizontal, SettingsMetrics.rowInset)
                            .transition(.disclosed)
                    }
                }
                .background { SettingsCardFill() }
                // A link row's fill rounds with the card at its first and last rows, and rows
                // coming and going are cut by its edge as it grows and shrinks.
                .clipShape(shape)
                .settingsSurface(shape)
            }
            if !section.footer.isEmpty {
                section.footer
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsMetrics.rowInset)
                    .padding(.top, SettingsMetrics.footerGap)
                    .transition(.disclosed)
            }
        }
    }
}

extension Binding {
    /// For a switch or picker in Settings that shows or hides rows (or a card): the change made
    /// on the disclosure spring, so the rows and the card move as one.
    ///
    /// The binding's own animation isn't enough: a switch or a menu picker is an AppKit control,
    /// and what it writes as it's clicked comes without the binding's transaction. So the write is
    /// also counted (`SettingsDisclosure`), and Settings' form animates whatever changes with the
    /// count on the spring.
    @MainActor
    var disclosing: Binding<Value> {
        let binding = self
        return Binding(get: { binding.wrappedValue }, set: { value in
            binding.wrappedValue = value
            SettingsDisclosure.shared.changed()
        })
        .animation(SettingsStyle.Motion.disclose)
    }
}

/// How many times a disclosing switch or picker in Settings has been changed (`Binding.disclosing`).
@MainActor
final class SettingsDisclosure: ObservableObject {
    static let shared = SettingsDisclosure()
    @Published private(set) var count = 0
    func changed() { count &+= 1 }
}

extension ContainerValues {
    /// A row Settings' form draws as it is, with no card or inset round it (About's header).
    @Entry var settingsBare: Bool = false
}

extension AnyTransition {
    /// A row or card a switch in Settings shows or hides: it fades where it stands, on the spring
    /// the change came with; the card round it grows or shrinks and its edge uncovers or covers
    /// it (`SettingsCard`).
    static var disclosed: AnyTransition { .opacity }
}

/// A section of a Settings page under a semibold title in the label colour, as the system's
/// settings title their groups.
struct SettingsSection<Content: View, Footer: View>: View {
    let title: String
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    init(_ title: String, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    var body: some View {
        Section { content } header: { SettingsSectionTitle(title) } footer: { footer }
    }
}

extension SettingsSection where Footer == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, content: content, footer: { EmptyView() })
    }
}

struct SettingsSectionTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.body.weight(.semibold))
            // The label colour: in the footers' grey the two read as one level on the glass.
            .foregroundStyle(.primary)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Rows

/// A switch on a row: the name (and any info mark) leading, the small switch trailing. Greyed, the
/// name greys with it.
struct SettingsToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsToggleRow(configuration: configuration)
    }
}

private struct SettingsToggleRow: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    /// The name and info a `SettingsLabel` in the label gives, for the switch to carry.
    @State private var named: SettingsLabelText?

    var body: some View {
        HStack(spacing: SettingsMetrics.rowInset) {
            // For sight: VoiceOver hears the name on the switch itself, and its info as the
            // switch's hint, rather than a loose name beside a "switch, off".
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .settingsDimmed(!isEnabled)
                .accessibilityHidden(true)
            // The small switch, as the system's settings rows carry.
            Toggle(isOn: configuration.$isOn) {
                if let named { Text(named.title) } else { configuration.label }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .accessibilityHint(named?.info ?? "")
        }
        .onPreferenceChange(SettingsLabelText.Key.self) { named = $0 }
    }
}

/// A row of a name and a value or control: the name leading, the rest trailing. Greyed, the name
/// greys with its control.
struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsRow(configuration: configuration)
    }
}

private struct SettingsRow: View {
    let configuration: LabeledContentStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        // The name first, so a long value is cut short on one line rather than wrapping or
        // squeezing the name, and the row keeps its 44.
        HStack(spacing: 0) {
            configuration.label
                .settingsDimmed(!isEnabled)
                .layoutPriority(1)
            Spacer(minLength: SettingsMetrics.rowInset)
            configuration.content
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

/// A row that's a button as a whole (a page further in, somewhere outside Settings): a soft fill
/// across the row under the pointer, firmer as it's pressed, out to the card's edges.
struct SettingsRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsRowButton(configuration: configuration)
    }
}

private struct SettingsRowButton: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    var body: some View {
        configuration.label
            // The row's height inside its padding, so the fill, padded back out, is the row's.
            .frame(minHeight: SettingsMetrics.rowHeight - SettingsMetrics.rowPadding * 2)
            .contentShape(Rectangle())
            .background {
                Rectangle()
                    .fill(configuration.isPressed ? Color.settingsRowPressed : isHovered ? Color.settingsRowHover : .clear)
                    .padding(.horizontal, -SettingsMetrics.rowInset)
                    .padding(.vertical, -SettingsMetrics.rowPadding)
            }
            .onHover { isHovered = $0 }
            .animation(SettingsStyle.Motion.hover, value: isHovered)
            .animation(SettingsStyle.Motion.hover, value: configuration.isPressed)
    }
}

/// A row that opens a page inside this one: its icon, its name, what it's set to, and the chevron
/// that says it goes further in.
struct SettingsSubpageLink: View {
    let subpage: SettingsSubpage
    var value: String = ""
    @Environment(\.settingsPush) private var push
    @Environment(\.settingsReturningFrom) private var returningFrom
    /// Come back out of this row's page, VoiceOver lands on the row, as it left from it.
    @AccessibilityFocusState private var isFocused: Bool

    var body: some View {
        Button { push(subpage) } label: {
            HStack(spacing: SettingsStyle.Space.sm) {
                SettingsIcon(subpage: subpage)
                Text(subpage.title)
                    .layoutPriority(1)
                Spacer(minLength: SettingsStyle.Space.sm)
                Text(value)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(value)
                Image(systemName: "chevron.forward")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.leading, SettingsMetrics.iconRowLeading)
        }
        .buttonStyle(SettingsRowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityFocused($isFocused)
        .onAppear {
            if returningFrom == subpage { Task { @MainActor in isFocused = true } }
        }
    }
}

/// A row that leaves Settings for somewhere else (a web page, System Settings): its name, and the
/// arrow out that says so.
struct SettingsExternalLink: View {
    let title: String
    var value: String?
    let action: () -> Void

    init(_ title: String, value: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.value = value
        self.action = action
    }

    /// A row opening `url` in its own app (the browser).
    init(_ title: String, value: String? = nil, url: URL) {
        self.init(title, value: value) { NSWorkspace.shared.open(url) }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: SettingsStyle.Space.sm) {
                Text(title)
                Spacer(minLength: SettingsStyle.Space.sm)
                if let value {
                    Text(value)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "arrow.up.forward")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(SettingsRowButtonStyle())
    }
}

// MARK: - Label and info

/// A row's name and info as its `SettingsLabel` gives them, handed up to the row's control so
/// VoiceOver hears them on the switch or menu itself.
struct SettingsLabelText: Equatable, Sendable {
    var title: String
    var info: String?

    struct Key: PreferenceKey {
        static let defaultValue: SettingsLabelText? = nil
        static func reduce(value: inout SettingsLabelText?, nextValue: () -> SettingsLabelText?) {
            value = value ?? nextValue()
        }
    }
}

/// A setting's name, and when it needs explaining an info mark beside it, rather than a line under
/// every name: most settings say what they do by their name. The mark opens a popover that says
/// how with the pointer resting on it (`SettingsInfoHover`), and a click (or Space, from the
/// keyboard) pins it open.
struct SettingsLabel: View {
    let title: String
    var info: String? = nil
    /// Whether VoiceOver reads the name here: not where a control beside it carries the name.
    var speaksTitle = true
    @State private var showsInfo = false
    @State private var hover = SettingsInfoHover()

    init(_ title: String, info: String? = nil, speaksTitle: Bool = true) {
        self.title = title
        self.info = info
        self.speaksTitle = speaksTitle
    }

    var body: some View {
        // The mark 8 past the name, its target reaching back over the gap.
        HStack(spacing: SettingsStyle.Space.sm - SettingsGlyphButton.overhang) {
            Text(title)
                .accessibilityHidden(!speaksTitle)
            if let info {
                // Brighter while its popover is open, as under the pointer.
                SettingsGlyphButton(symbol: "info.circle.fill", isLit: showsInfo) { hover.click(showing: &showsInfo) }
                    .onHover { hover.overMark = $0; hover.settle(into: $showsInfo) }
                    .popover(isPresented: Binding(get: { showsInfo }, set: { showsInfo = $0; if !$0 { hover.dismissed() } }), arrowEdge: .bottom) {
                        Text(info)
                            .font(.callout)
                            .frame(width: SettingsMetrics.infoWidth, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(SettingsStyle.Space.md)
                            .onHover { hover.overPopover = $0; hover.settle(into: $showsInfo) }
                    }
                    .accessibilityLabel("More Info")
                    .accessibilityHint(info)
            }
        }
        .preference(key: SettingsLabelText.Key.self, value: SettingsLabelText(title: title, info: info))
    }
}

/// When an info mark's popover shows: while the pointer rests on the mark or on the popover, or
/// once a click has pinned it. A click on an open one closes it, and the pointer still on the mark
/// doesn't open it again until it has left. Opening waits a beat, so passing over a row doesn't
/// flash it, and closing as long, to cross the gap onto the popover.
struct SettingsInfoHover {
    static let openDelay: Duration = .milliseconds(240)
    static let closeDelay: Duration = .milliseconds(240)

    var overMark = false
    var overPopover = false
    var pinned = false
    var suppressed = false
    private var pending: Task<Void, Never>?

    static func wants(overMark: Bool, overPopover: Bool, pinned: Bool, suppressed: Bool) -> Bool {
        pinned || (!suppressed && (overMark || overPopover))
    }

    var wants: Bool { Self.wants(overMark: overMark, overPopover: overPopover, pinned: pinned, suppressed: suppressed) }

    mutating func click(showing: inout Bool) {
        pending?.cancel()
        pinned = !showing
        suppressed = showing
        showing = pinned
    }

    mutating func dismissed() {
        pinned = false
        if overMark { suppressed = true }
    }

    /// Moves `showing` toward what's wanted after the wait, or at once if it's already there.
    @MainActor
    mutating func settle(into showing: Binding<Bool>) {
        if !overMark && !overPopover { suppressed = false }
        pending?.cancel()
        let wants = wants
        guard wants != showing.wrappedValue else { return }
        let delay = wants ? Self.openDelay : Self.closeDelay
        pending = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            showing.wrappedValue = wants
        }
    }
}

/// A small glyph that's a button, a row's info mark: in the secondary colour at rest and the
/// primary under the pointer (or while `isLit`), dimming as it's pressed. Its target is 24 square
/// round the glyph, so a click a point or two off still lands rather than falling through.
struct SettingsGlyphButton: View {
    let symbol: String
    var weight: Font.Weight = .regular
    var isLit = false
    let action: () -> Void
    @State private var isHovered = false

    /// How far the target stands out past the glyph either side, about the callout size it's
    /// drawn at: what's beside it stands that much nearer, so the glyph stays where it was.
    static let overhang = (SettingsMetrics.glyphTarget - NSFont.preferredFont(forTextStyle: .callout).pointSize) / 2

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.callout.weight(weight))
                .foregroundStyle(isHovered || isLit ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .animation(SettingsStyle.Motion.hover, value: isHovered || isLit)
                .frame(width: SettingsMetrics.glyphTarget, height: SettingsMetrics.glyphTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(SettingsPressDimStyle())
        .onHover { isHovered = $0 }
    }
}

/// A glyph button's press: dimmed, as the title bar's buttons dim.
private struct SettingsPressDimStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? SettingsStyle.Emphasis.pressed : 1)
            .animation(SettingsStyle.Motion.hover, value: configuration.isPressed)
    }
}

// MARK: - Buttons

/// Settings' buttons: a capsule on the buttons' own fill, edge, highlight and shadow, rather than
/// the system's bezel, which sits heavily on the page's cards. Pressed, it dims.
struct SettingsButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, SettingsStyle.Space.md)
            .padding(.vertical, SettingsStyle.Space.xs)
            .settingsButtonSurface(Capsule())
            .opacity(configuration.isPressed ? SettingsButtonLook.pressedOpacity : isEnabled ? 1 : SettingsStyle.Emphasis.disabled)
            .contentShape(Capsule())
            .animation(SettingsStyle.Motion.hover, value: configuration.isPressed)
    }
}

/// A button in Settings' title bar (a crumb back): a soft fill under the pointer, as the system's
/// toolbar buttons have, dimming as it's pressed.
struct SettingsTitleBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsTitleBarButton(configuration: configuration)
    }
}

private struct SettingsTitleBarButton: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.titleBarButtonCorner, style: .continuous)
        configuration.label
            .background(shape.fill(isHovered ? Color.settingsRowPressed : .clear))
            .opacity(configuration.isPressed ? SettingsStyle.Emphasis.pressed : 1)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .animation(SettingsStyle.Motion.hover, value: isHovered)
            .animation(SettingsStyle.Motion.hover, value: configuration.isPressed)
    }
}

// MARK: - Select

/// A setting chosen from a menu: its name leading, and trailing what it's set to beside a small
/// round up-and-down chevron, as the system's settings show theirs. A click opens the choices as a
/// pop-up button does, over the field with the chosen one where the value was.
struct SettingsSelect<Value: Hashable, Options: View>: View {
    let name: String
    var info: String?
    @Binding var selection: Value
    let title: (Value) -> String
    @ViewBuilder var options: Options

    init(_ name: String, info: String? = nil, selection: Binding<Value>, title: @escaping (Value) -> String, @ViewBuilder options: () -> Options) {
        self.name = name
        self.info = info
        _selection = selection
        self.title = title
        self.options = options()
    }

    var body: some View {
        LabeledContent {
            SettingsSelectMenu(name: name, info: info, selection: $selection, title: title) { options }
        } label: {
            // For sight only: the menu carries the name.
            SettingsLabel(name, info: info, speaksTitle: false)
        }
    }
}

extension SettingsSelect where Options == ForEach<[Value], Value, SettingsSelectChoice<Value>> {
    /// A select of `choices`, each named by `title`.
    init(_ name: String, info: String? = nil, selection: Binding<Value>, choices: [Value], title: @escaping (Value) -> String) {
        self.init(name, info: info, selection: selection, title: title) {
            ForEach(choices, id: \.self) { SettingsSelectChoice(value: $0, title: title($0)) }
        }
    }
}

/// The select's menu on its own, for a row that sets something else beside it (the engine's
/// download button).
struct SettingsSelectMenu<Value: Hashable, Options: View>: View {
    let name: String
    var info: String?
    @Binding var selection: Value
    let title: (Value) -> String
    @ViewBuilder var options: Options
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.font) private var font

    init(name: String, info: String? = nil, selection: Binding<Value>, title: @escaping (Value) -> String, @ViewBuilder options: () -> Options) {
        self.name = name
        self.info = info
        _selection = selection
        self.title = title
        self.options = options()
    }

    var body: some View {
        // The system's menu picker, which is a real pop-up button only while it keeps the plain
        // button style. The pop-up button draws its face as one title and one image, and the
        // chevron's capsule is lost in that, so the face is handed it as a picture. Greyed, the
        // pop-up button greys the picture itself.
        Picker(selection: $selection) { options } label: {
            Text(name)
        } currentValueLabel: {
            Image(nsImage: face)
        }
        .pickerStyle(.menu)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .labelsHidden()
        .fixedSize()
        .padding(.horizontal, -SettingsMetrics.popUpFaceInset)
        .accessibilityHint(info ?? "")
        .accessibilityValue(title(selection))
    }

    /// The face as a picture, drawn in the page's light or dark, scale and type.
    private var face: NSImage {
        let renderer = ImageRenderer(content: SettingsSelectFace(value: title(selection))
            .font(font)
            .environment(\.colorScheme, colorScheme))
        renderer.scale = displayScale
        return renderer.nsImage ?? NSImage()
    }
}

/// What a select shows it's set to: the value, and a step beside it a small up-and-down chevron in
/// an upright capsule on Settings' inline fill and edge, as the system's settings draw a menu's.
struct SettingsSelectFace: View {
    let value: String

    var body: some View {
        HStack(spacing: SettingsStyle.Space.sm) {
            Text(value)
                .foregroundStyle(.primary)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: SettingsMetrics.selectChevron, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: SettingsMetrics.selectBadge.width, height: SettingsMetrics.selectBadge.height)
                .settingsInlineSurface(Capsule())
        }
    }
}

/// One choice in a select's menu, tagged with its value.
struct SettingsSelectChoice<Value: Hashable>: View {
    let value: Value
    let title: String

    var body: some View {
        Text(title).tag(value)
    }
}

// MARK: - Environment

extension EnvironmentValues {
    /// How far down the page starts, under the title bar laid over it.
    @Entry var settingsTopInset: CGFloat = 0
    /// Goes into a page inside the one shown.
    @Entry var settingsPush: (SettingsSubpage) -> Void = { _ in }
    /// Says how far the page has scrolled up under the title bar, as how much of the bar's blur
    /// shows: none at its top, all of it once `PanelStyle.EdgeBlur.fadeInDistance` under.
    @Entry var settingsScrolled: (CGFloat) -> Void = { _ in }
    /// Says how far the page has scrolled, for going back to it.
    @Entry var settingsScrollOffset: (CGFloat) -> Void = { _ in }
    /// Where the page arrives scrolled to, come back to; nil at its top.
    @Entry var settingsRestoredOffset: CGFloat? = nil
    /// The page inside this one just come back out of.
    @Entry var settingsReturningFrom: SettingsSubpage? = nil
}
