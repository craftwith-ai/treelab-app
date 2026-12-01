import AppKit
import Foundation
import SwiftUI
import Testing
@testable import TreelabLanesUI

/// Lot 01 of retrait-ecrans: the engine has no theme left; its screens and the lanes' pills draw
/// Dorée, light or dark like the Mac. Compared with `Fixtures/doree-reference.json`, a byte-for-byte
/// copy of the Dorée theme file taken before the theme files left the engine (same git blob).
@MainActor
@Suite struct DoreePaletteTests {
    struct Reference: Decodable {
        struct Shape: Decodable {
            let cardCorner: Int
            let controlCorner: Int
            let controls: String
            let primary: String
            let titles: String
            let titleDesign: String
        }

        let shape: Shape
        let modes: [String: [String: String]]
    }

    static func reference() throws -> Reference {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/doree-reference.json")
        return try JSONDecoder().decode(Reference.self, from: Data(contentsOf: url))
    }

    private func center(systemIsDark: Bool) -> TreelabPaletteCenter {
        TreelabPaletteCenter(systemIsDark: systemIsDark)
    }

    @Test("every color drawn is Dorée's, dark and light", arguments: [true, false])
    func colors(systemIsDark: Bool) throws {
        let expected = try #require(try Self.reference().modes[systemIsDark ? "dark" : "light"])
        let palette = center(systemIsDark: systemIsDark).palette
        #expect(expected.count == ThemeRole.allCases.count, "the reference names every role")
        for role in ThemeRole.allCases {
            #expect(Self.hex(palette.color(role)) == expected[role.rawValue], "\(systemIsDark ? "dark" : "light") \(role)")
        }
        #expect(palette.isDark == systemIsDark)
    }

    @Test("corners, buttons and titles are Dorée's")
    func shape() throws {
        let expected = try Self.reference().shape
        let shape = center(systemIsDark: true).palette.shape
        #expect(shape.cardCorner == expected.cardCorner)
        #expect(shape.controlCorner == expected.controlCorner)
        #expect(shape.controls.rawValue == expected.controls)
        #expect(shape.primary.rawValue == expected.primary)
        #expect(shape.titles.rawValue == expected.titles)
        #expect(shape.titleDesign.rawValue == expected.titleDesign)
    }

    @Test("the palette follows the Mac between dark and light")
    func followsMac() throws {
        let reference = try Self.reference()
        let center = center(systemIsDark: true)
        #expect(Self.hex(center.palette.background) == reference.modes["dark"]?["background"])
        let darkKey = center.palette.key
        center.systemAppearanceChanged(isDark: false)
        #expect(!center.palette.isDark)
        // Ginkgo's heart and voice line are rebuilt on `.id(palette.key)`: the key must change with the mode.
        #expect(center.palette.key != darkKey)
        #expect(Self.hex(center.palette.background) == reference.modes["light"]?["background"])
        center.systemAppearanceChanged(isDark: true)
        #expect(center.palette.isDark)
        #expect(Self.hex(center.palette.background) == reference.modes["dark"]?["background"])
    }

    /// cmux's own Light/Dark setting (⌘, › Appearance) forces the whole app's appearance; the palette
    /// must still follow the Mac, not that setting (review of 2026-11-29).
    @Test("the palette reads the Mac's appearance, even when the app forces its own")
    func macAppearanceIgnoresTheAppSetting() {
        #expect(!TreelabPaletteCenter.macIsDark(appForcesAppearance: true, appIsDark: true, macInterfaceStyle: nil))
        #expect(TreelabPaletteCenter.macIsDark(appForcesAppearance: true, appIsDark: false, macInterfaceStyle: "Dark"))
        #expect(TreelabPaletteCenter.macIsDark(appForcesAppearance: false, appIsDark: true, macInterfaceStyle: nil))
        #expect(!TreelabPaletteCenter.macIsDark(appForcesAppearance: false, appIsDark: false, macInterfaceStyle: "Dark"))
    }

    /// `#RRGGBB` of a drawn color, read back in sRGB.
    static func hex(_ color: Color) -> String? {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((value * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(rgb.redComponent), byte(rgb.greenComponent), byte(rgb.blueComponent))
    }
}
