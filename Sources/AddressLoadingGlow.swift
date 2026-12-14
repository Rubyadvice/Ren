import SwiftUI

struct AddressLoadingGlow: View {
    let waiting: Bool
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            if visible {
                if reduceMotion || reduceTransparency || contrast == .increased || TurboPower.shared.reduceEffects {
                    Capsule().fill(Color.accentColor).frame(height: 2)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                        GeometryReader { geometry in
                            let width = geometry.size.width
                            let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                            let streak = width * 0.5
                            ZStack(alignment: .leading) {
                                Capsule().fill(.tint.opacity(0.24))
                                Capsule()
                                    .fill(.linearGradient(colors: [.clear, .cyan.opacity(0.85), .white, .cyan.opacity(0.85), .clear],
                                                          startPoint: .leading, endPoint: .trailing))
                                    .frame(width: streak)
                                    .offset(x: -streak + (width + streak) * phase)
                            }
                            .clipped()
                        }
                        .frame(height: 2)
                    }
                }
            }
        }
        .frame(height: 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: visible)
        .task(id: waiting) {
            if waiting {
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled else { return }
            }
            visible = waiting
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
