import AppKit
import SwiftUI
import TreelabTheme
import UniformTypeIdentifiers

// The theme choice, shared by the welcome's "Your style" step and Settings › Appearance (lot 16):
// one card per theme with a small preview drawn in that theme, the mode, the accents; then, in
// Appearance only, installing a theme file and removing an installed one.

/// Texts of the theme choice, localized from the package catalog.
struct ThemeText: Sendable {
    private func t(_ key: StaticString, _ value: String.LocalizationValue) -> String {
        String(localized: key, defaultValue: value, bundle: .module)
    }

    /// The language a theme's own names are read in.
    static var language: String {
        Bundle.main.preferredLocalizations.first ?? "en"
    }

    /// « Choisis ton style »
    var stepTitle: String { t("treelab.theme.step.title", "Choose your style") }
    /// « Tout l'écran change aussitôt. Tu pourras en changer dans Apparence. »
    var stepDetail: String { t("treelab.theme.step.detail", "Everything on screen changes at once. You can change it later in Appearance.") }
    /// « Tout l'écran change aussitôt. » (Apparence : on y est déjà, pas de renvoi vers elle)
    var settingsDetail: String { t("treelab.theme.settings.detail", "Everything on screen changes at once.") }
    /// « Ton style »
    var overviewStyle: String { t("treelab.welcome.overview.style", "Your style") }
    /// « Quatre thèmes, en clair ou en sombre. »
    var overviewStyleDetail: String { t("treelab.welcome.overview.style.detail", "Four themes, light or dark.") }
    /// « MODE »
    var modeTitle: String { t("treelab.theme.mode.title", "MODE") }
    /// « Clair »
    var modeLight: String { t("treelab.theme.mode.light", "Light") }
    /// « Sombre »
    var modeDark: String { t("treelab.theme.mode.dark", "Dark") }
    /// « Comme ton Mac »
    var modeSystem: String { t("treelab.theme.mode.system", "Like your Mac") }
    /// « Suit le réglage clair ou sombre du Mac. »
    var modeSystemDetail: String { t("treelab.theme.mode.system.detail", "Follows the Mac's light or dark setting.") }
    /// « Ce thème n'a qu'un mode : %@. »
    func modeOnly(_ mode: String) -> String {
        String(localized: "treelab.theme.mode.only", defaultValue: "This theme has only one mode: \(mode).", bundle: .module)
    }
    /// « ACCENT »
    var accentTitle: String { t("treelab.theme.accent.title", "ACCENT") }
    /// « La couleur de ce qui t'attend et de ce que tu choisis. »
    var accentDetail: String { t("treelab.theme.accent.detail", "The color of what waits for you and of what you choose.") }
    /// « · installé »
    var installedMark: String { t("treelab.theme.installed.mark", "· installed") }
    /// « INSTALLER UN THÈME »
    var installTitle: String { t("treelab.theme.install.title", "INSTALL A THEME") }
    /// « Un thème est un petit fichier .treelabtheme… »
    var installDetail: String {
        t("treelab.theme.install.detail",
          "A theme is a small .treelabtheme file of colors and shapes, with no code. Treelab checks that it reads well before installing it.")
    }
    /// « Installer un thème… »
    var installButton: String { t("treelab.theme.install.button", "Install a theme…") }
    /// « Retirer %@ »
    func removeButton(_ name: String) -> String {
        String(localized: "treelab.theme.remove.button", defaultValue: "Remove \(name)", bundle: .module)
    }
    /// « %@ est installé et choisi. »
    func installed(_ name: String) -> String {
        String(localized: "treelab.theme.installed.done", defaultValue: "\(name) is installed and chosen.", bundle: .module)
    }
    /// « Le thème que tu avais choisi n'est plus là : le HUD bleu le remplace. »
    var fellBack: String { t("treelab.theme.fallback", "The theme you chose is gone: the blue HUD stands in.") }
    /// « %@ n'est pas installé : %@ »
    func notInstalled(_ file: String, _ reason: String) -> String {
        String(localized: "treelab.theme.refused.file", defaultValue: "\(file) is not installed: \(reason)", bundle: .module)
    }
    /// « Aperçu de %@ »
    func preview(_ name: String) -> String {
        String(localized: "treelab.theme.preview", defaultValue: "Preview of \(name)", bundle: .module)
    }

    /// Why a theme file was refused, in plain words.
    func reason(_ refusal: ThemeRefusal) -> String {
        switch refusal {
        case .unreadable: t("treelab.theme.refusal.unreadable", "the file cannot be read.")
        case .tooLarge: t("treelab.theme.refusal.tooLarge", "the file is too large (64 KB at most).")
        case .notJSON: t("treelab.theme.refusal.notJSON", "it is not a theme file.")
        case .unsupportedFormat: t("treelab.theme.refusal.format", "this theme is made for another version of Treelab.")
        case let .unknownKey(path):
            String(localized: "treelab.theme.refusal.unknownKey", defaultValue: "it holds something Treelab does not know (\(path)).", bundle: .module)
        case let .missingKey(path):
            String(localized: "treelab.theme.refusal.missingKey", defaultValue: "something is missing (\(path)).", bundle: .module)
        case let .invalidValue(path):
            String(localized: "treelab.theme.refusal.invalidValue", defaultValue: "a value is not valid (\(path)).", bundle: .module)
        case let .lowContrast(problem):
            String(localized: "treelab.theme.refusal.lowContrast",
                   defaultValue: "some text would be hard to read (contrast \(Self.ratio(problem.ratio)):1, \(Self.ratio(problem.needed)):1 needed).",
                   bundle: .module)
        case let .sameIDAsBuiltIn(id):
            String(localized: "treelab.theme.refusal.builtIn", defaultValue: "a theme of Treelab already has this id (\(id)).", bundle: .module)
        case .notInstalled: t("treelab.theme.refusal.notInstalled", "this theme is not installed.")
        }
    }

    static func ratio(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }
}

/// Theme cards, then the mode and the accents of the chosen theme. A choice redraws every
/// Treelab screen at once (``TreelabThemeCenter``).
struct ThemePicker: View {
    var center: TreelabThemeCenter = .shared
    @Environment(\.accountScreenSize) private var size
    private var palette: HUDPalette { .current }
    private let text = ThemeText()
    private let account = AccountText()

    /// The narrowest a theme card gets: the welcome's step column holds the four built-in themes
    /// on one row at both sizes.
    static func cardMinimum(_ size: AccountScreenSize) -> CGFloat {
        size.isLarge ? 216 : 190
    }

    var body: some View {
        let chosen = center.resolved
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.cardMinimum(size)), spacing: size.cardSpacing, alignment: .top)],
                  alignment: .leading, spacing: size.cardSpacing) {
            ForEach(center.themes) { theme in
                ThemeCard(theme: theme, preview: preview(of: theme), isChosen: chosen?.theme.id == theme.id,
                          isInstalled: center.isInstalled(theme)) {
                    center.choose(ThemeChoice(themeID: theme.id, accentID: nil, mode: center.choice.mode))
                }
            }
        }
        if let chosen {
            modes(of: chosen)
            accents(of: chosen)
        }
    }

    @ViewBuilder
    private func modes(of chosen: ResolvedTheme) -> some View {
        HUDCard(title: text.modeTitle) {
            if chosen.theme.offeredModes.count > 1 {
                // Side by side, so the accents stay above the welcome's bottom bar at 1280×800.
                HStack(alignment: .top, spacing: 10) {
                    ForEach([ThemeModeChoice.system, .light, .dark], id: \.self) { mode in
                        HUDChoiceRow(name: name(of: mode), detail: mode == .system ? text.modeSystemDetail : "",
                                     isSelected: center.choice.mode == mode, fillsHeight: true) {
                            center.choose(ThemeChoice(themeID: chosen.theme.id, accentID: center.choice.accentID, mode: mode))
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                HUDNote(text: text.modeOnly(chosen.theme.principalMode == .dark ? text.modeDark : text.modeLight))
            }
        }
    }

    @ViewBuilder
    private func accents(of chosen: ResolvedTheme) -> some View {
        if !chosen.theme.accents.isEmpty {
            HUDCard(title: text.accentTitle) {
                HUDNote(text: text.accentDetail)
                // Top-aligned: a name on two lines must not lift its swatch above the others.
                HStack(alignment: .top, spacing: 10) {
                    ForEach(chosen.theme.accents) { accent in
                        AccentSwatch(name: accent.names.text(for: ThemeText.language),
                                     color: Color(chosen.theme.palette(mode: chosen.mode, accentID: accent.id)[.accent]),
                                     isChosen: chosen.accentID == accent.id) {
                            center.choose(ThemeChoice(themeID: chosen.theme.id, accentID: accent.id, mode: center.choice.mode))
                        }
                    }
                }
            }
        }
    }

    private func name(of mode: ThemeModeChoice) -> String {
        switch mode {
        case .light: text.modeLight
        case .dark: text.modeDark
        case .system: text.modeSystem
        }
    }

    /// The palette of `theme` as it would be drawn if chosen now (same mode choice; its accent if it is the chosen theme).
    private func preview(of theme: TreelabTheme) -> HUDPalette {
        let accent = center.choice.themeID == theme.id ? center.choice.accentID : nil
        let choice = ThemeChoice(themeID: theme.id, accentID: accent, mode: center.choice.mode)
        return ThemeResolver.resolve(choice, among: [theme], systemIsDark: center.systemIsDark).map(HUDPalette.init) ?? palette
    }
}

/// One theme: a preview drawn in its own colors and shapes, its name, its sentence.
private struct ThemeCard: View {
    let theme: TreelabTheme
    let preview: HUDPalette
    let isChosen: Bool
    let isInstalled: Bool
    let action: () -> Void
    @Environment(\.accountScreenSize) private var size
    private var palette: HUDPalette { .current }
    private let text = ThemeText()
    private let account = AccountText()

    var body: some View {
        let name = theme.names.text(for: ThemeText.language)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ThemePreview(palette: preview)
                    .frame(height: size.isLarge ? 104 : 84)
                    .accessibilityLabel(text.preview(name))
                HStack(spacing: 4) {
                    Text(verbatim: name).font(preview.titleFont(size: size.body, weight: .semibold)).foregroundStyle(palette.text)
                    if isChosen {
                        Text(account.appearanceSelected).font(.system(size: size.body)).foregroundStyle(palette.accent)
                    } else if isInstalled {
                        Text(text.installedMark).font(.system(size: size.body)).foregroundStyle(palette.textSecondary)
                    }
                }
                if let detail = theme.descriptions?.text(for: ThemeText.language) {
                    Text(verbatim: detail).font(.system(size: size.small)).foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isChosen ? palette.cardRaised : palette.card, in: RoundedRectangle(cornerRadius: palette.radius(6)))
            .overlay(RoundedRectangle(cornerRadius: palette.radius(6)).stroke(isChosen ? palette.accent : palette.line, lineWidth: isChosen ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }
}

/// A tiny Treelab window in a theme: the bar with a project, a card with two lines, a waiting
/// mark and the main button.
private struct ThemePreview: View {
    let palette: HUDPalette

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: palette.radius(2)).fill(palette.text).frame(width: 26, height: 5)
                HStack(spacing: 4) {
                    Circle().fill(palette.waiting).frame(width: 6, height: 6)
                    RoundedRectangle(cornerRadius: palette.radius(2)).fill(palette.textSecondary).frame(width: 22, height: 4)
                }
                HStack(spacing: 4) {
                    Circle().fill(palette.working).frame(width: 6, height: 6)
                    RoundedRectangle(cornerRadius: palette.radius(2)).fill(palette.textSecondary).frame(width: 18, height: 4)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(width: 52)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(palette.bar)
            Rectangle().fill(palette.line).frame(width: 1)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: palette.radius(2)).fill(palette.text).frame(width: 58, height: 5)
                    RoundedRectangle(cornerRadius: palette.radius(2)).fill(palette.textSecondary).frame(width: 80, height: 4)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.card, in: RoundedRectangle(cornerRadius: palette.radius(4)))
                .overlay(RoundedRectangle(cornerRadius: palette.radius(4)).stroke(palette.line))
                Spacer(minLength: 0)
                HStack {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: min(palette.controlRadius, 9))
                        .fill(palette.shape.primary == .filled ? palette.accent : palette.buttonFill)
                        .overlay(RoundedRectangle(cornerRadius: min(palette.controlRadius, 9)).stroke(palette.accent))
                        .frame(width: 44, height: 16)
                }
            }
            .padding(8)
            .background(palette.background)
        }
        .clipShape(RoundedRectangle(cornerRadius: palette.radius(5)))
        .overlay(RoundedRectangle(cornerRadius: palette.radius(5)).stroke(palette.lineBright.opacity(0.6)))
        .accessibilityElement(children: .ignore)
    }
}

/// One accent: a round swatch and its name; a ring marks the chosen one.
private struct AccentSwatch: View {
    let name: String
    let color: Color
    let isChosen: Bool
    let action: () -> Void
    @Environment(\.accountScreenSize) private var size
    private var palette: HUDPalette { .current }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Circle().fill(color).frame(width: 26, height: 26)
                    .padding(3)
                    .overlay(Circle().stroke(isChosen ? palette.text : palette.line, lineWidth: isChosen ? 2 : 1))
                Text(verbatim: name).font(.system(size: size.small, weight: isChosen ? .semibold : .regular))
                    .foregroundStyle(isChosen ? palette.text : palette.textSecondary)
                    .lineLimit(2).multilineTextAlignment(.center)
            }
            .frame(width: size.isLarge ? 96 : 84)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isChosen ? [.isSelected] : [])
    }
}

/// Appearance only: install a theme file, remove an installed theme, what was refused and why.
struct ThemeInstallCard: View {
    var center: TreelabThemeCenter = .shared
    /// Opens the file picker; the demo and the tests give a file without a panel.
    var pickFile: (@MainActor (@escaping @MainActor (URL) -> Void) -> Void) = ThemeInstallCard.openPanel
    @State private var message: String?
    @State private var refused = false
    @Environment(\.accountScreenSize) private var size
    private var palette: HUDPalette { .current }
    private let text = ThemeText()

    var body: some View {
        HUDCard(title: text.installTitle) {
            HUDNote(text: text.installDetail)
            if center.resolved?.fellBack == true {
                HUDNote(text: text.fellBack, color: palette.waiting)
            }
            HStack(spacing: 10) {
                Button(text.installButton) { pickFile(install) }
                    .buttonStyle(HUDPrimaryButtonStyle())
                    .disabled(center.themesFolder == nil)
                ForEach(center.themes.filter(center.isInstalled)) { theme in
                    Button(text.removeButton(theme.names.text(for: ThemeText.language))) {
                        try? center.remove(id: theme.id)
                        message = nil
                    }
                    .buttonStyle(HUDSecondaryButtonStyle(danger: true))
                }
            }
            if let message {
                HUDNote(text: message, color: refused ? palette.error : palette.text)
            }
            ForEach(center.refusedFiles, id: \.fileName) { file in
                HUDNote(text: text.notInstalled(file.fileName, text.reason(file.refusal)), color: palette.error)
            }
        }
    }

    private func install(_ url: URL) {
        do {
            let theme = try center.install(from: url)
            refused = false
            message = text.installed(theme.names.text(for: ThemeText.language))
        } catch let refusal as ThemeRefusal {
            refused = true
            message = text.notInstalled(url.lastPathComponent, text.reason(refusal))
        } catch {
            refused = true
            message = text.notInstalled(url.lastPathComponent, text.reason(.unreadable))
        }
    }

    @MainActor
    static func openPanel(_ chosen: @escaping @MainActor (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: TreelabTheme.fileExtension), .json].compactMap { $0 }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in chosen(url) }
        }
    }
}
