import Combine
import AdamlonCore
import SwiftUI

/// The small window with the words being read. It never takes the keyboard away from the app in front.
@MainActor
final class PlayerPanel {
    private let panel: NSPanel
    private var closing: AnyCancellable?
    private static let size = NSSize(width: 580, height: 340)

    init(speaker: Speaker, settings: Settings) {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = PlayerView(speaker: speaker, settings: settings) { [weak self] in
            speaker.stop()
            self?.panel.orderOut(nil)
        }
        panel.contentView = FirstClickView(rootView: view)
        // Closes by itself after the last word. Playing again in that moment keeps it open.
        closing = speaker.$state.map { state in
            state == .finished ? Just(()).delay(for: .seconds(1), scheduler: RunLoop.main).eraseToAnyPublisher()
                : Empty().eraseToAnyPublisher()
        }.switchToLatest().sink { [weak self] in self?.hide() }
    }

    /// Shows the panel beside a rectangle, or over its lower end when there is no room around it.
    func show(beside rect: NSRect, on screen: NSScreen) {
        let area = screen.visibleFrame, gap: CGFloat = 12, size = Self.size
        let x = min(max(rect.midX - size.width / 2, area.minX + gap), area.maxX - size.width - gap)
        let y = if rect.minY - gap - size.height > area.minY { rect.minY - gap - size.height }
            else if rect.maxY + gap + size.height < area.maxY { rect.maxY + gap }
            else { area.minY + gap }
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

/// Buttons work with the first click although the app is not in front.
private final class FirstClickView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct PlayerView: View {
    @ObservedObject var speaker: Speaker
    @ObservedObject var settings: Settings
    let close: () -> Void
    @State private var heights: [Int: CGFloat] = [:]

    var body: some View {
        VStack(spacing: 0) {
            words.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            controls.padding(12)
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.orange.opacity(0.6), lineWidth: 2))
        .overlay(alignment: .topTrailing) {
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                .buttonStyle(.plain).padding(8).help("Stop and close").accessibilityLabel("Stop and close")
        }
    }

    @ViewBuilder private var words: some View {
        switch speaker.state {
        case .reading:
            ProgressView("Looking for words…")
        case .failed(let message):
            Label(message, systemImage: "questionmark.bubble").font(.title3).multilineTextAlignment(.center).padding(24)
        default:
            GeometryReader { window in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(Array(speaker.scripts.enumerated()), id: \.offset) { i, script in
                                let isCurrent = i == speaker.current && speaker.state != .finished
                                ScriptText(script: script, part: isCurrent ? speaker.part : nil)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(isCurrent ? .orange.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 10))
                                    .contentShape(Rectangle())
                                    .onTapGesture { speaker.speak(from: i) }
                                    .help("Click to hear this")
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights[i] = $0 }
                                    .id(i)
                            }
                        }
                        .padding(.horizontal, 12).padding(.top, 34).padding(.bottom, 10)
                    }
                    .onChange(of: Spot(script: speaker.current, part: speaker.part)) { _, now in
                        // A sentence taller than the window moves up along with the reading.
                        let isTall = heights[now.script] ?? 0 > window.size.height - 20
                        guard isTall || now.part == nil else { return }
                        let anchor = isTall ? UnitPoint(x: 0.5, y: progress(now)) : .center
                        withAnimation { scroll.scrollTo(now.script, anchor: anchor) }
                    }
                }
            }
        }
    }

    private struct Spot: Equatable { let script: Int, part: Int? }

    private func progress(_ spot: Spot) -> Double {
        guard let part = spot.part, speaker.scripts.indices.contains(spot.script) else { return 0 }
        let script = speaker.scripts[spot.script]
        return Double(script.parts[part].letters.lowerBound) / Double(max(script.text.count, 1))
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { speaker.togglePause() } label: {
                Image(systemName: speaker.state == .speaking ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 38)).foregroundStyle(.orange)
            }
            .accessibilityLabel(speaker.state == .speaking ? "Pause" : "Play")
            Button { speaker.speak(from: 0) } label: { Image(systemName: "arrow.counterclockwise.circle").font(.system(size: 26)) }
                .help("Start again").accessibilityLabel("Start again")
            Spacer()
            SpeedSlider(speed: $settings.speed).frame(width: 190)
        }
        .buttonStyle(.plain)
        .disabled(speaker.scripts.isEmpty)
    }
}

struct SpeedSlider: View {
    @Binding var speed: Double

    var body: some View {
        Slider(value: $speed, in: 0.6...1.5) { Text("Speed") } minimumValueLabel: {
            Image(systemName: "tortoise.fill")
        } maximumValueLabel: {
            Image(systemName: "hare.fill")
        }
        .labelsHidden()
        .help("How fast to read. The next sentences change.")
    }
}
