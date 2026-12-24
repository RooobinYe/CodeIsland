import SwiftUI

// MARK: - Concentric panel geometry

/// Single source of truth for the notch panel's corner radii, insets, and
/// hairlines. Every inner highlight corner is derived from
/// `expandedCornerRadius - listInset` so inner and outer curves stay
/// mathematically concentric (Apple continuous squircle).
enum IslandGeometry {
    /// Bottom corner radius of the expanded panel shell.
    static let expandedCornerRadius: CGFloat = 22
    /// Bottom corner radius of the collapsed bar.
    static let collapsedCornerRadius: CGFloat = 12
    /// Uniform leading, trailing, and bottom inset around the session list.
    static let listInset: CGFloat = 8
    /// Breathing room between the header divider and the first row.
    static let listTopPadding: CGFloat = 6
    /// Strictly concentric inner corner radius for hovered / highlighted rows.
    static var rowCornerRadius: CGFloat { expandedCornerRadius - listInset }
    /// Native macOS hairline thickness for dividers and subtle borders.
    static let hairline: CGFloat = 0.5
    /// Comfortable row inner padding.
    static let rowHorizontalPadding: CGFloat = 10
    static let rowVerticalPadding: CGFloat = 10
    /// Compact row inner horizontal padding.
    static let compactHorizontalPadding: CGFloat = 10
}

// MARK: - Width & hover constants

/// Shared bounds for the collapsed-width scale setting — keeps the settings
/// slider and the width math in lockstep. Percent of the (simulated) notch width.
enum NotchWidthScale {
    static let min = 50
    static let max = 100
    static let step = 1
}

enum NotchWidthMetrics {
    /// Applies on notched displays too: below 100% the wings move in over the
    /// physical notch, so the visible island narrows.
    static func effectiveNotchWidth(notchW: CGFloat, collapsedWidthScale: Int) -> CGFloat {
        let clampedScale = Swift.max(NotchWidthScale.min, Swift.min(collapsedWidthScale, NotchWidthScale.max))
        return notchW * CGFloat(clampedScale) / 100.0
    }
}

/// Zen-style edge reveal: the island opens only when the pointer is pushed
/// against the top edge of the screen over it — passing through the bar on
/// the way somewhere else does nothing. Leaving closes it after Zen's
/// sidebar keep-hover (`zen.view.compact.sidebar-keep-hover.duration`):
/// just long enough that a pointer slipping off and straight back in
/// doesn't flicker it shut.
enum NotchHoverInteraction {
    static let collapseDelay: TimeInterval = 0.15
    /// Points from the top of the island (= the top of the screen) that count
    /// as "at the edge". The pointer stops on the screen's top row; the band
    /// leaves room for that row landing at 0 or 1 depending on rounding.
    static let topEdgeBand: CGFloat = 2

    static func isAtTopEdge(y: CGFloat) -> Bool { y < topEdgeBand }
}

enum ToolNameDisplay {
    static let compactMaxCharacters = 24

    static func compact(_ tool: String, maxCharacters: Int = compactMaxCharacters) -> String {
        let trimmed = tool.trimmingCharacters(in: .whitespacesAndNewlines)
        guard maxCharacters > 3, trimmed.count > maxCharacters else { return trimmed }

        let components = trimmed.components(separatedBy: "__")
        let meaningfulSuffix: String?
        if components.count > 1, let last = components.last, !last.isEmpty {
            meaningfulSuffix = last
        } else {
            meaningfulSuffix = nil
        }
        let minimumPrefixCount = max(1, min(4, maxCharacters - 4))
        let suffixBudget = max(1, maxCharacters - minimumPrefixCount - 3)
        let suffixCount = meaningfulSuffix.map { min($0.count, suffixBudget) } ?? max(4, maxCharacters / 2)
        let prefixCount = max(1, maxCharacters - suffixCount - 3)
        return "\(trimmed.prefix(prefixCount))...\(trimmed.suffix(suffixCount))"
    }
}

// MARK: - Collapsed right wing layout

/// The collapsed bar hangs off the notch's right: a lip on the left (so the
/// bar's rounded corner sits clear of the notch), the notch (physical or
/// simulated), then the right wing — quiet-hours moon, completion dot,
/// question badge, session count. The wing grows to fit its content clear of
/// the notch, so nothing slides under it.
enum CompactRightWingLayout {
    /// Bar visible left of the notch: the collapsed bottom corner radius.
    static let leadingLip: CGFloat = IslandGeometry.collapsedCornerRadius
    /// Clearance between the wing's content and the notch edge.
    static let notchGap: CGFloat = 4

    /// - Parameter contentWidth: the right wing's laid-out width, trailing
    ///   padding included; 0 until it has been measured.
    static func room(contentWidth: CGFloat, minimum: CGFloat) -> CGFloat {
        Swift.max(minimum, contentWidth + notchGap)
    }
}

/// Reports the collapsed right wing's laid-out width up to the bar.
struct CompactRightWingWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = Swift.max(value, nextValue())
    }
}

// MARK: - Notch panel shape

/// Panel silhouette: concave inverse-radius shoulders at the top so the shell
/// melts into the physical notch / menu bar, and native Apple `.continuous`
/// squircle corners at the bottom so inner `RoundedRectangle(..., style: .continuous)`
/// highlights stay strictly concentric at every angle.
struct NotchPanelShape: Shape {
    var topExtension: CGFloat
    var bottomRadius: CGFloat
    /// Fixed minimum height — NOT animated, prevents spring overshoot from exposing the notch.
    var minHeight: CGFloat = 0
    /// Expanded panels use `.continuous` squircles so inner `rowCornerRadius`
    /// highlights stay strictly concentric; collapsed bars use `.circular` so
    /// the 12pt corner finishes cleanly within `CompactRightWingLayout.leadingLip`.
    var cornerStyle: RoundedCornerStyle = .continuous

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topExtension, bottomRadius) }
        set {
            topExtension = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ext = max(0, topExtension)
        let maxY = max(rect.maxY, rect.minY + minHeight)
        let height = maxY - rect.minY
        let br = min(bottomRadius, rect.width / 2, height / 2)

        // Main body uses Apple's native UnevenRoundedRectangle so bottom corners
        // match SwiftUI's RoundedRectangle(..., style: .continuous) exactly.
        let bodyRect = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: height)
        var path = UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: br,
            bottomTrailingRadius: br,
            topTrailingRadius: 0,
            style: cornerStyle
        ).path(in: bodyRect)

        guard ext > 0 else { return path }

        // Slight inward overlap avoids anti-aliasing seams where each flare meets the body.
        let overlap: CGFloat = min(1, rect.width / 4)

        // Left concave shoulder flare.
        path.move(to: CGPoint(x: rect.minX - ext, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + overlap, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + overlap, y: rect.minY + ext))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + ext))
        path.addCurve(
            to: CGPoint(x: rect.minX - ext, y: rect.minY),
            control1: CGPoint(x: rect.minX, y: rect.minY + ext * 0.35),
            control2: CGPoint(x: rect.minX - ext * 0.35, y: rect.minY)
        )
        path.closeSubpath()

        // Right concave shoulder flare.
        path.move(to: CGPoint(x: rect.maxX - overlap, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX + ext, y: rect.minY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + ext),
            control1: CGPoint(x: rect.maxX + ext * 0.35, y: rect.minY),
            control2: CGPoint(x: rect.maxX, y: rect.minY + ext * 0.35)
        )
        path.addLine(to: CGPoint(x: rect.maxX - overlap, y: rect.minY + ext))
        path.closeSubpath()

        return path
    }
}
