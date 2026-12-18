import SwiftUI

struct VoiceOverlayView: View {
    @ObservedObject var appState: AppState
    let status: VoiceOverlayStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let capsuleHeight: CGFloat = 36
    /// Room for the waveform and about 17 full-width characters: enough to see that the newest words
    /// were heard, without a bar of text across the screen.
    static let maximumCapsuleWidth: CGFloat = 300
    /// The capsule draws its own shadow, so the transparent panel leaves room for it.
    static let shadowMargin: CGFloat = 12
    static let size = CGSize(
        width: maximumCapsuleWidth + 2 * shadowMargin,
        height: capsuleHeight + 2 * shadowMargin
    )

    /// What leaves goes at once and what replaces it fades in: fading both drew the old words through
    /// the new ones.
    private static let replacement = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)

    /// What has been heard so far. It stays after stop, dimmed, until the outcome replaces it, so the
    /// wait for the transcript does not look as if the words were lost.
    private var liveText: String? {
        guard appState.showsLiveTranscript, status == .recording || status == .transcribing else { return nil }
        return appState.liveTranscriptPreview
    }

    private var accent: Color {
        if status.isFailure { return Color(red: 0.96, green: 0.51, blue: 0.45) }
        if status == .inserted || status == .copied { return Color(red: 0.48, green: 0.81, blue: 0.63) }
        return Color(red: 0.24, green: 0.60, blue: 1)
    }

    var body: some View {
        HStack(spacing: 10) {
            indicator
                .transition(Self.replacement)
            // The moving waveform already says "listening" and the spinner "working", so neither needs
            // a label beside the live text. The waveform needs none on its own either.
            if let liveText {
                LiveTranscriptText(text: liveText)
                    .opacity(status == .recording ? 1 : 0.55)
                    .transition(Self.replacement)
            } else if status != .recording {
                Text(status.text)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .transition(Self.replacement)
            }
        }
        .padding(.horizontal, 16)
        .frame(minWidth: Self.capsuleHeight, minHeight: Self.capsuleHeight, maxHeight: Self.capsuleHeight)
        .foregroundStyle(Color(white: 0.94))
        // The 1 pt accent ring is a filled capsule behind an inset one rather than a stroke: a
        // stroked capsule rendered stray vertical segments at its ends in native captures.
        .background {
            ZStack {
                Capsule().fill(accent.opacity(0.9))
                Capsule().fill(Color(red: 0.10, green: 0.11, blue: 0.14)).padding(1)
            }
        }
        .clipShape(Capsule())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: status)
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 6, y: 2)
        // Proposing the maximum width lets short content hug while long live text loses its start.
        .padding(Self.shadowMargin)
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(appState.liveTranscriptPreview.map { "\(status.text): \($0)" } ?? status.text)
    }

    @ViewBuilder
    private var indicator: some View {
        if status == .recording {
            if reduceMotion {
                Image(systemName: "waveform")
                    .font(.system(size: 14, weight: .semibold))
            } else {
                HStack(spacing: 3) {
                    ForEach(0..<5) { index in
                        Capsule()
                            .frame(width: 3, height: 4 + 16 * appState.voiceAudioLevels[index])
                    }
                }
                .frame(height: 20)
                .animation(.easeOut(duration: 0.10), value: appState.voiceAudioLevels)
            }
        } else if !status.isTransient && status != .hidden {
            if reduceMotion {
                Image(systemName: "ellipsis")
            } else {
                ProcessingIndicator()
            }
        } else {
            Image(systemName: resultSymbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(accent)
        }
    }

    private var resultSymbol: String {
        if status.isFailure { return "exclamationmark" }
        return switch status {
        case .noSpeech: "mic.slash"
        case .cancelled: "xmark"
        default: "checkmark"
        }
    }
}

/// The newest words of what is being said, on one line. A new batch is typed out, and once the line
/// is full the oldest words fade out at its leading edge.
private struct LiveTranscriptText: View {
    let text: String
    @State private var shown = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// About three characters fade, so the line does not end in a hard cut or an ellipsis.
    private static let fadeWidth: CGFloat = 36

    var body: some View {
        // The first that fits: the whole text, or else its end across all the room there is.
        ViewThatFits(in: .horizontal) {
            line
            line
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
                .clipped()
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: Self.fadeWidth)
                        Color.black
                    }
                }
        }
        .task(id: text) { await typeOut() }
    }

    private var line: some View {
        Text(reduceMotion ? text : shown)
            .font(.system(size: 13))
            .lineLimit(1)
            .fixedSize()
    }

    private func typeOut() async {
        let reveal = LiveTranscriptReveal(shown: shown.count, total: text.count)
        shown = String(text.prefix(reveal.start))
        for count in reveal.counts {
            // A newer batch cancels this one and carries on from what is on show.
            do { try await Task.sleep(for: reveal.pause) } catch { return }
            shown = String(text.prefix(count))
        }
    }
}

private struct ProcessingIndicator: View {
    @State private var spinning = false

    var body: some View {
        Circle()
            .trim(from: 0.05, to: 0.78)
            .stroke(style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spinning)
            .onAppear { spinning = true }
    }
}
