import Foundation
@testable import TreelabTheme

/// A valid theme file of format 1 (dark and light, two accents), as a dictionary the tests change.
func sampleTheme(id: String = "exemple.nuit") -> [String: Any] {
    let dark: [String: String] = [
        "background": "#000000", "bar": "#0A0A0A", "card": "#141414", "cardRaised": "#1E1E1E",
        "buttonFill": "#202020", "line": "#2A2A2A", "lineBright": "#8A8A8A", "text": "#F2F2F2",
        "textSecondary": "#BDBDBD", "accent": "#A8FF3E", "onAccent": "#000000", "working": "#C8C8C8",
        "waiting": "#A8FF3E", "stopped": "#9A9A9A", "error": "#FF8080",
    ]
    let light: [String: String] = [
        "background": "#F4EBDD", "bar": "#EFE4D3", "card": "#FAF4EA", "cardRaised": "#EADFCC",
        "buttonFill": "#E6DAC6", "line": "#D8CBB5", "lineBright": "#7A6A55", "text": "#2A2118",
        "textSecondary": "#5A4C3C", "accent": "#3D6B0F", "onAccent": "#FFFFFF", "working": "#5A4C3C",
        "waiting": "#3D6B0F", "stopped": "#6E6252", "error": "#A12A2A",
    ]
    return [
        "format": 1,
        "id": id,
        "name": ["en": "Night", "fr": "Nuit"],
        "description": ["en": "A sample theme.", "fr": "Un thème d'exemple."],
        "principalMode": "dark",
        "shape": [
            "cardCorner": 6, "controlCorner": 5, "controls": "rounded", "primary": "outline",
            "titles": "capitals", "titleDesign": "standard",
        ],
        "modes": ["dark": dark, "light": light],
        "accents": [
            ["id": "vert", "name": ["en": "Green", "fr": "Vert"],
             "dark": ["accent": "#A8FF3E", "onAccent": "#000000"],
             "light": ["accent": "#3D6B0F", "onAccent": "#FFFFFF"]],
            ["id": "rose", "name": ["en": "Pink", "fr": "Rose"],
             "dark": ["accent": "#FF6AD5", "onAccent": "#000000"],
             "light": ["accent": "#A0145F", "onAccent": "#FFFFFF"]],
        ],
        "defaultAccent": "vert",
    ]
}

/// The JSON bytes of a theme dictionary.
func data(_ theme: [String: Any]) -> Data {
    // The tests only build dictionaries of JSON types.
    // swiftlint:disable:next force_try
    try! JSONSerialization.data(withJSONObject: theme, options: [.sortedKeys])
}

/// Sets `value` at a dotted `path` of a theme dictionary (`nil` removes the key).
func changed(_ theme: [String: Any], _ path: String, _ value: Any?) -> [String: Any] {
    let keys = path.split(separator: ".").map(String.init)
    func set(_ node: [String: Any], _ rest: ArraySlice<String>) -> [String: Any] {
        var node = node
        guard let key = rest.first else { return node }
        if rest.count == 1 {
            node[key] = value
        } else {
            node[key] = set(node[key] as? [String: Any] ?? [:], rest.dropFirst())
        }
        return node
    }
    return set(theme, keys[...])
}

/// A new empty folder, removed by the caller.
func temporaryFolder() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("treelab-theme-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
