import CoreGraphics

struct FloatingToolbarLayout {
    static let height: CGFloat = 44
    static let compactWidth: CGFloat = 282
    static let maxCompactMultiTabWidth: CGFloat = 480
    static let bottomCenter = CGPoint(x: 0.5, y: 1)

    let width: CGFloat
    let maxWidth: CGFloat
    private let horizontal: ClosedRange<CGFloat>
    private let vertical: ClosedRange<CGFloat>

    init(
        viewport: CGSize,
        expanded: Bool,
        slotCount: Int = 2,
        tabCount: Int = 1,
        isStartPage: Bool = false,
        measuredWidth: CGFloat? = nil
    ) {
        let sideInset: CGFloat = 16
        let topInset: CGFloat = 48
        let bottomInset: CGFloat = 16

        let targetWidth: CGFloat = if !expanded {
            tabCount <= 1 ? Self.compactWidth : Self.maxCompactMultiTabWidth
        } else if isStartPage && slotCount <= 1 {
            Self.compactWidth
        } else if slotCount <= 1 {
            436
        } else if slotCount == 2 {
            540
        } else {
            620
        }
        maxWidth = max(0, min(targetWidth, viewport.width - sideInset * 2))
        if !expanded && tabCount >= 2, let measuredWidth, measuredWidth > 0 {
            width = min(measuredWidth, maxWidth)
        } else {
            width = maxWidth
        }
        let left = sideInset + width / 2
        let top = topInset + Self.height / 2
        horizontal = left...max(left, viewport.width - left)
        vertical = top...max(top, viewport.height - bottomInset - Self.height / 2)
    }

    func center(for anchor: CGPoint, translation: CGSize = .zero) -> CGPoint {
        CGPoint(
            x: clamped(horizontal.lowerBound + (horizontal.upperBound - horizontal.lowerBound) * anchor.x
                + translation.width, to: horizontal),
            y: clamped(vertical.lowerBound + (vertical.upperBound - vertical.lowerBound) * anchor.y
                + translation.height, to: vertical)
        )
    }

    func destination(from anchor: CGPoint, translation: CGSize, predicted: CGSize, usesMomentum: Bool) -> CGPoint {
        let release = usesMomentum
            ? CGSize(width: translation.width + (predicted.width - translation.width) * 0.65,
                     height: translation.height + (predicted.height - translation.height) * 0.65)
            : translation
        let end = center(for: anchor, translation: release)
        let snapDistance: CGFloat = 28
        let y = snap(end.y, to: [vertical.lowerBound, vertical.upperBound], within: snapDistance)
        let middle = (horizontal.lowerBound + horizontal.upperBound) / 2
        let x = snap(end.x, to: [horizontal.lowerBound, middle, horizontal.upperBound], within: snapDistance)
        return CGPoint(x: fraction(x, in: horizontal, fallback: anchor.x),
                       y: fraction(y, in: vertical, fallback: anchor.y))
    }

    private func clamped(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private func snap(_ value: CGFloat, to stops: [CGFloat], within distance: CGFloat) -> CGFloat {
        guard let nearest = stops.min(by: { abs($0 - value) < abs($1 - value) }),
              abs(nearest - value) <= distance else { return value }
        return nearest
    }

    private func fraction(_ value: CGFloat, in range: ClosedRange<CGFloat>, fallback: CGFloat) -> CGFloat {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? (value - range.lowerBound) / span : fallback
    }
}
