import SwiftUI

struct PromptPillView: View {
    let isRecording: Bool
    let audioLevel: Float
    let shortcut: KeyboardShortcutModel
    /// Push-to-talk is on and the shortcut dictates: a lone-modifier
    /// shortcut is then held ("Hold Right ⌥") rather than tapped.
    var holdToTalk = false
    var onStart: () -> Void
    var onStop: () -> Void

    @State private var isHovered = false

    var body: some View {
        ZStack {
            // Idle label
            Text("\(shortcut.startPrompt(holdToTalk: holdToTalk)) to start recording")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.45))
                .scaleEffect(isRecording ? 0.5 : 1)
                .opacity(isRecording ? 0 : 1)
                .blur(radius: isRecording ? 3 : 0)
                // The pill starts recording from a tap gesture, not a Button —
                // expose it as one so VoiceOver can find and press it.
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onStart() }
                .accessibilityHidden(isRecording)

            // Recording controls
            HStack(spacing: 10) {
                Button(action: onStop) {
                    ZStack {
                        Circle()
                            .fill(Color.primary)
                            .frame(width: 20, height: 20)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(colorScheme == .dark ? Color.black : Color.white)
                            .frame(width: 8, height: 8)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop recording")
                .accessibilityHidden(!isRecording)
                .scaleEffect(isRecording ? 1 : 0.5)
                .opacity(isRecording ? 0.999 : 0)
                .blur(radius: isRecording ? 0 : 3)
                .allowsHitTesting(isRecording)

                WaveformBarsView(level: audioLevel)
                    .frame(height: 20)
                    .scaleEffect(isRecording ? 1 : 0.5)
                    .opacity(isRecording ? 1 : 0)
                    .blur(radius: isRecording ? 0 : 3)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
        .frame(height: PanelStyle.ControlGlass.height)
        .controlGlass(isHighlighted: isRecording || isHovered, quiet: true)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            if !isRecording { onStart() }
        }
        .padding(.horizontal, 16)
    }

    @Environment(\.colorScheme) private var colorScheme
}
