import SwiftUI

/// A key label such as `esc`, `1`, `↵`.
struct KeyCap: View {
    let label: String
    init(_ label: String) { self.label = label }
    var body: some View {
        Text(verbatim: label)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(HUDPalette.current.textSecondary)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: HUDPalette.current.radius(3)).stroke(HUDPalette.current.lineBright))
    }
}
