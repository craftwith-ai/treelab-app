import Foundation

/// An opaque sRGB color of the palette.
public struct ThemeColor: Hashable, Sendable {
    /// Red, 0…255.
    public let red: UInt8
    /// Green, 0…255.
    public let green: UInt8
    /// Blue, 0…255.
    public let blue: UInt8

    /// Creates a color from its three channels.
    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Creates a color written `0xRRGGBB`.
    init(_ rgb: UInt32) {
        self.init(red: UInt8(rgb >> 16 & 0xFF), green: UInt8(rgb >> 8 & 0xFF), blue: UInt8(rgb & 0xFF))
    }

    /// `#RRGGBB`.
    public var hex: String {
        String(format: "#%02X%02X%02X", red, green, blue)
    }

    /// The WCAG relative luminance, 0 (black) … 1 (white).
    public var luminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.039_28 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The WCAG contrast ratio of two colors, 1 … 21.
    public static func contrast(_ first: ThemeColor, _ second: ThemeColor) -> Double {
        let (light, dark) = first.luminance >= second.luminance ? (first.luminance, second.luminance) : (second.luminance, first.luminance)
        return (light + 0.05) / (dark + 0.05)
    }
}
