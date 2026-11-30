public import SwiftUI
public import TreelabLanes

/// The shape of a status, readable without color: ● working, ◉ waiting for you, ○ stopped,
/// dashed circle outside the counter.
public struct StatusGlyph: View {
    private let status: LaneStatus
    private let size: CGFloat
    private let fixedPalette: HUDPalette?
    private var palette: HUDPalette { fixedPalette ?? .current }

    /// Creates the glyph.
    /// - Parameters:
    ///   - status: the status.
    ///   - size: the diameter in points, 8 by default.
    public init(_ status: LaneStatus, size: CGFloat = 8) {
        self.init(status, size: size, palette: nil)
    }

    /// The glyph drawn with `palette` instead of the chosen theme's (tests).
    init(_ status: LaneStatus, size: CGFloat, palette: HUDPalette?) {
        self.status = status
        self.size = size
        fixedPalette = palette
    }

    public var body: some View {
        ZStack {
            switch status {
            case .working:
                Circle().fill(palette.working)
            case .waitingForYou:
                Circle().stroke(palette.waiting, lineWidth: max(1, size / 6))
                Circle().fill(palette.waiting).padding(size * 0.28)
            case .stopped:
                Circle().stroke(palette.stopped, lineWidth: max(1, size / 7))
            case .offCounter:
                Circle().stroke(palette.stopped.opacity(0.8), style: StrokeStyle(lineWidth: max(1, size / 7), dash: [2, 2]))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The color of a status.
    public static func color(_ status: LaneStatus, _ palette: HUDPalette = .current) -> Color {
        switch status {
        case .working: palette.working
        case .waitingForYou: palette.waiting
        case .stopped, .offCounter: palette.stopped
        }
    }
}
