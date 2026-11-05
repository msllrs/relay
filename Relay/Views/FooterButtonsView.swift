import SwiftUI

let successGreen = Color(nsColor: NSColor(name: nil) { appearance in
    if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        NSColor(red: 0, green: 0.788, blue: 0.471, alpha: 1)
    } else {
        NSColor(red: 0, green: 0.60, blue: 0.36, alpha: 1)
    }
})

// MARK: - Footer

/// Always-visible footer with action buttons.
struct FooterView: View {
    let hasContent: Bool
    let showCopiedConfirmation: Bool
    var onCopy: () -> Void
    var onClear: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if showCopiedConfirmation || hasContent {
                Rectangle()
                    .fill(Color(white: 0.624).opacity(0.14))
                    .frame(height: 1)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 16)
                    .transition(.opacity)

                FooterButtonsView(
                    showCopied: showCopiedConfirmation,
                    hasContent: hasContent,
                    onCopy: onCopy,
                    onClear: onClear
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(.opacity.combined(with: .scale(0.95)).combined(with: .blurReplace))
            }
        }
    }
}

/// Animated footer buttons: Clear Stack collapses while Copy Prompt expands to "Copied!".
struct FooterButtonsView: View {
    let showCopied: Bool
    let hasContent: Bool
    var onCopy: () -> Void
    var onClear: () -> Void

    private static let copiedColor = successGreen

    /// Internal animated state, driven via `withAnimation` to be immune to parent transaction overrides.
    @State private var collapsed = false
    @State private var checkmarkTrim: CGFloat = 0
    @State private var clearHovered = false
    @State private var copyHovered = false

    var body: some View {
        HStack(spacing: 0) {
            // Clear Stack — collapses horizontally on copy
            Button(action: onClear) {
                Text("Clear Stack")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary.opacity(clearHovered ? 0.95 : 0.8))
                    .fixedSize()
                    .scaleEffect(collapsed ? 0.5 : 1)
                    .opacity(collapsed ? 0 : 1)
                    .blur(radius: collapsed ? 4 : 0)
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: collapsed ? 0 : nil)
            .frame(maxWidth: collapsed ? 0 : .infinity)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.primary.opacity(clearHovered ? 0.14 : 0.1))
                    .opacity(collapsed ? 0 : 1)
            )
            .clipped()
            .onHover { clearHovered = $0 }
            .allowsHitTesting(!collapsed)

            // Gap between buttons
            Color.clear
                .frame(width: collapsed ? 0 : 8)

            // Copy Prompt / Copied! — expands to fill
            Button(action: onCopy) {
                ZStack {
                    Text("Copy Prompt")
                        .scaleEffect(collapsed ? 0.5 : 1)
                        .opacity(collapsed ? 0 : 1)
                        .blur(radius: collapsed ? 4 : 0)
                    HStack(spacing: 6) {
                        CheckmarkStroke(trim: checkmarkTrim)
                            .stroke(Self.copiedColor, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                            .frame(width: 8, height: 8)
                        Text("Copied!")
                    }
                    .foregroundStyle(Self.copiedColor)
                    .scaleEffect(collapsed ? 1 : 0.5)
                    .opacity(collapsed ? 1 : 0)
                    .blur(radius: collapsed ? 0 : 4)
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary.opacity(copyHovered ? 0.95 : 0.8))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(collapsed ? Self.copiedColor.opacity(0.12) : Color.primary.opacity(copyHovered ? 0.14 : 0.1))
            )
            .onHover { copyHovered = $0 }
        }
        .onChange(of: showCopied) { _, newValue in
            if newValue {
                checkmarkTrim = 0
                withAnimation(.snappy(duration: 0.35)) {
                    collapsed = true
                }
                withAnimation(.easeOut(duration: 0.2).delay(0.08)) {
                    checkmarkTrim = 1
                }
            } else if hasContent {
                // Content still visible — animate the buttons back
                withAnimation(.snappy(duration: 0.35)) {
                    collapsed = false
                }
                checkmarkTrim = 0
            } else {
                // Footer is being removed — skip animation to avoid racing the exit transition
                collapsed = false
                checkmarkTrim = 0
            }
        }
    }
}

/// A checkmark path that can be drawn progressively via `.trim(from:to:)`.
private struct CheckmarkStroke: Shape {
    var trim: CGFloat

    var animatableData: CGFloat {
        get { trim }
        set { trim = newValue }
    }

    func path(in rect: CGRect) -> Path {
        // Two-segment checkmark: down-stroke then up-stroke
        let start = CGPoint(x: rect.minX, y: rect.midY)
        let corner = CGPoint(x: rect.width * 0.35, y: rect.maxY)
        let end = CGPoint(x: rect.maxX, y: rect.minY)

        var full = Path()
        full.move(to: start)
        full.addLine(to: corner)
        full.addLine(to: end)

        return full.trimmedPath(from: 0, to: trim)
    }
}
