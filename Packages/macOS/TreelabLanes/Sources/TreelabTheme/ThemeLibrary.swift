public import Foundation

/// A file of the themes folder that was not loaded, and why.
public struct RefusedThemeFile: Equatable, Sendable {
    /// The file's name in the themes folder.
    public let fileName: String
    /// Why it was refused.
    public let refusal: ThemeRefusal
}

/// The themes a person has installed, and the files of their folder that were refused.
public struct InstalledThemes: Equatable, Sendable {
    /// The themes read, by file name.
    public let themes: [TreelabTheme]
    /// The theme files refused.
    public let refused: [RefusedThemeFile]
}

/// The built-in themes (files of the package, read by the same reader) and the themes folder
/// where installing copies a checked file, named by its id.
public struct ThemeLibrary: Sendable {
    /// The built-in themes, in their order.
    public let builtIns: [TreelabTheme]
    /// The folder of installed themes (`Application Support/<app>/Themes`), `nil` when installing is off.
    public let installedFolder: URL?

    private static let builtInOrder = ["hud-bleu", "hud-noir-blanc", "douce", "doree"]

    /// Creates a library.
    public init(builtIns: [TreelabTheme], installedFolder: URL?) {
        self.builtIns = builtIns
        self.installedFolder = installedFolder
    }

    /// The built-in themes, read from the package's files.
    public static func builtInThemes() -> [TreelabTheme] {
        builtInResults().compactMap { try? $0.get() }
    }

    /// The built-in files the reader refused (none, unless a file of the package is broken).
    public static func builtInRefusals() -> [ThemeRefusal] {
        builtInResults().compactMap { result in
            if case let .failure(refusal) = result { refusal } else { nil }
        }
    }

    /// Built-in themes, then installed ones.
    public var all: [TreelabTheme] {
        builtIns + installed().themes
    }

    /// Reads the themes folder: each `.treelabtheme` file, in name order; a theme with a built-in
    /// or already-read id is refused.
    public func installed() -> InstalledThemes {
        guard let installedFolder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: installedFolder.path) else {
            return InstalledThemes(themes: [], refused: [])
        }
        var themes: [TreelabTheme] = []
        var refused: [RefusedThemeFile] = []
        for name in names.sorted() where name.hasSuffix(".\(TreelabTheme.fileExtension)") {
            do {
                let theme = try Self.readFile(installedFolder.appendingPathComponent(name))
                if builtIns.contains(where: { $0.id == theme.id }) || themes.contains(where: { $0.id == theme.id }) {
                    throw ThemeRefusal.sameIDAsBuiltIn(theme.id)
                }
                themes.append(theme)
            } catch let refusal as ThemeRefusal {
                refused.append(RefusedThemeFile(fileName: name, refusal: refusal))
            } catch {
                refused.append(RefusedThemeFile(fileName: name, refusal: .unreadable))
            }
        }
        return InstalledThemes(themes: themes, refused: refused)
    }

    /// Checks the file at `source` and writes the checked bytes into the themes folder as
    /// `<id>.treelabtheme` (replacing an installed theme of the same id).
    /// - Returns: the theme installed.
    /// - Throws: ``ThemeRefusal``; nothing is written then.
    public func install(from source: URL) throws -> TreelabTheme {
        guard let installedFolder else { throw ThemeRefusal.unreadable }
        let data = try Self.readBytes(source)
        let theme = try ThemeReader.read(data)
        guard !builtIns.contains(where: { $0.id == theme.id }) else { throw ThemeRefusal.sameIDAsBuiltIn(theme.id) }
        do {
            try FileManager.default.createDirectory(at: installedFolder, withIntermediateDirectories: true)
            try data.write(to: installedFolder.appendingPathComponent("\(theme.id).\(TreelabTheme.fileExtension)"), options: .atomic)
        } catch {
            throw ThemeRefusal.unreadable
        }
        return theme
    }

    /// Removes the installed theme `id` (its file in the themes folder).
    /// - Throws: ``ThemeRefusal/notInstalled(_:)`` for a built-in or unknown id.
    public func remove(id: String) throws {
        guard let installedFolder, !builtIns.contains(where: { $0.id == id }) else { throw ThemeRefusal.notInstalled(id) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: installedFolder.path)) ?? []
        let files = names.filter { name in
            name.hasSuffix(".\(TreelabTheme.fileExtension)")
                && (try? Self.readFile(installedFolder.appendingPathComponent(name)))?.id == id
        }
        guard !files.isEmpty else { throw ThemeRefusal.notInstalled(id) }
        for name in files {
            try? FileManager.default.removeItem(at: installedFolder.appendingPathComponent(name))
        }
    }

    // MARK: Files

    static func readFile(_ url: URL) throws -> TreelabTheme {
        try ThemeReader.read(readBytes(url))
    }

    /// The bytes of a regular file, its size checked before it is read.
    static func readBytes(_ url: URL) throws -> Data {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else { throw ThemeRefusal.unreadable }
        if let size = values.fileSize, size > ThemeReader.maximumBytes { throw ThemeRefusal.tooLarge(bytes: size) }
        guard let data = try? Data(contentsOf: url) else { throw ThemeRefusal.unreadable }
        return data
    }

    private static func builtInResults() -> [Result<TreelabTheme, ThemeRefusal>] {
        builtInOrder.map { name in
            guard let url = Bundle.module.url(forResource: name, withExtension: TreelabTheme.fileExtension, subdirectory: "Themes") else {
                return .failure(.unreadable)
            }
            do {
                return .success(try readFile(url))
            } catch let refusal as ThemeRefusal {
                return .failure(refusal)
            } catch {
                return .failure(.unreadable)
            }
        }
    }
}
