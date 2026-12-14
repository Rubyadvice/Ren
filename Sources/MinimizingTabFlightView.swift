import SwiftUI

struct MinimizingTabFlight: Equatable {
    let tabID: UUID
    let title: String
    let image: PlatformImage?
    let startRect: CGRect
    let startCornerRadius: CGFloat
    var targetRect: CGRect?
    var landed = false
    let tileCornerRadius: CGFloat

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tabID == rhs.tabID
            && lhs.startRect == rhs.startRect
            && lhs.targetRect == rhs.targetRect
            && lhs.landed == rhs.landed
    }
}

struct MinimizingTabFlightView: View {
    let flight: MinimizingTabFlight
    let contrast: ColorSchemeContrast
    @Environment(\.colorScheme) private var colorScheme

    private var activeRect: CGRect {
        flight.landed ? (flight.targetRect ?? flight.startRect) : flight.startRect
    }

    private var cornerRadius: CGFloat {
        flight.landed ? flight.tileCornerRadius : flight.startCornerRadius
    }

    private var pillFill: Color {
        colorScheme == .dark
            ? Color(red: 0.20, green: 0.20, blue: 0.22)
            : Color(red: 0.90, green: 0.90, blue: 0.92)
    }

    var body: some View {
        let rect = activeRect
        ZStack {
            // Destination tab-pill chrome that cross-fades in as the webpage lands in the tab bar.
            HStack(spacing: 4) {
                Text(flight.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(pillFill)
            .opacity(flight.landed ? 1 : 0)

            // Live webpage snapshot that shrinks and dissolves into the tab pill.
            if let image = flight.image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: rect.width, height: rect.height)
                    .clipped()
                    .opacity(flight.landed ? 0 : 1)
            }
        }
        .frame(width: max(1, rect.width), height: max(1, rect.height))
        .clipShape(.rect(cornerRadius: cornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(.primary.opacity(contrast == .increased ? 0.55 : (flight.landed ? 0.14 : 0.22)))
        }
        .shadow(color: .black.opacity(flight.landed ? 0.08 : 0.28), radius: flight.landed ? 4 : 24, y: flight.landed ? 2 : 12)
        .position(x: rect.midX, y: rect.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
