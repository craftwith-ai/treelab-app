public import SwiftUI
public import TreelabTheme

/// "Treelab account" at the bottom of the sidebar, under Ginkgo: the trial or the plan on a
/// second line. A click opens Treelab's own settings window on "Account and subscription"
/// (⌘, keeps the terminal's settings).
public struct AccountBarEntry: View {
    private let center: TreelabAccountCenter
    private var palette: HUDPalette { .current }
    private let text = AccountText()

    /// The entry's height, reserved at the bottom of the sidebar.
    public static let height: CGFloat = 54

    /// Lines the second line (trial or plan) may take before it is cut.
    public static let subtitleLineLimit = 2

    /// Font size of the second line.
    public static let subtitleFontSize: CGFloat = 10

    /// The theme role drawn under the entry's text, as under Ginkgo's entry above it: cmux's sidebar
    /// behind keeps its own dark color whatever the theme (seen 2026-11-29 in Douce light, the title in
    /// dark ink on the dark sidebar). Drawn opaque, so the contrast checked by the theme reader is the one seen.
    public static let surface: ThemeRole? = .card

    /// Width left to the second line in a sidebar of `sidebarWidth` points: outer and inner
    /// paddings, the Treelab mark, the gear and the spacings between them.
    public static func subtitleWidth(sidebarWidth: CGFloat) -> CGFloat {
        sidebarWidth - 2 * 8 - 2 * 12 - 20 - 10 - 10 - 13
    }

    /// The second line as the entry shows it: the separator "·" held to the word before it by a
    /// no-break space, so a line never opens on it ("Essai gratuit ·" then "9 jours restants").
    nonisolated static func shownLine(_ line: String) -> String {
        line.replacingOccurrences(of: #"\s+·"#, with: "\u{00A0}·", options: .regularExpression)
    }

    /// Creates the entry.
    /// - Parameter center: the account's windows and model.
    public init(center: TreelabAccountCenter) {
        self.center = center
    }

    public var body: some View {
        let line = AccountPresentation().barLine(center.model.status)
        Button {
            center.showSettings(.account)
        } label: {
            HStack(spacing: 10) {
                TreelabMark(side: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text.accountBarTitle).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.text)
                    Text(Self.shownLine(line))
                        .font(.system(size: Self.subtitleFontSize))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(Self.subtitleLineLimit)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: Self.height - 8, maxHeight: Self.height - 8, alignment: .leading)
            .background {
                if let surface = Self.surface {
                    RoundedRectangle(cornerRadius: palette.radius(6)).fill(palette.color(surface))
                    RoundedRectangle(cornerRadius: palette.radius(6)).stroke(palette.line)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(text.accountBarOpen)
        .accessibilityLabel(text.accountBarTitle)
        .accessibilityValue(line)
        .accessibilityHint(text.accountBarOpen)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
